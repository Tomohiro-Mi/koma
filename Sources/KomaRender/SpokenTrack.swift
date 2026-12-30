import AVFoundation
import Foundation
import KomaCore

/// Produces independent PCM takes. Original microphones, captions and timing are kept.
public enum SpokenTrack {
    public struct Voice: Identifiable, Hashable, Sendable {
        public let id:String, name:String, locale:String
    }
    public struct Take: Sendable {
        public let item: MediaItem, row: Dialogue
    }
    public static var voices:[Voice] {
        AVSpeechSynthesisVoice.speechVoices().filter {
            !$0.voiceTraits.contains(.isPersonalVoice)
        }.map { Voice(id:$0.identifier,name:$0.name,locale:$0.language) }
         .sorted { ($0.locale,$0.name) < ($1.locale,$1.name) }
    }
    public static func defaultVoice(for locale:String) -> String? {
        let available = voices
        if let v = AVSpeechSynthesisVoice(language:locale), available.contains(where:{$0.id == v.identifier}) { return v.identifier }
        return available.first { $0.locale.lowercased().hasPrefix(locale.prefix(2).lowercased()) }?.id
    }

    @MainActor public static func render(_ lines:[Dialogue], voice:String, overrides:[String:String] = [:], speed:Double = 1,
                                         to directory:URL, progress:@escaping @Sendable (Double)->Void = {_ in}) async throws -> [Take] {
        let utterances = lines.filter { $0.kind != .pause && !$0.range.isEmpty && !$0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
        guard !utterances.isEmpty, speed.isFinite, (0.4...2).contains(speed) else { throw StudioError("読み上げる字幕と声を指定してください。") }
        let fm = FileManager.default
        let folder = directory.appendingPathComponent("吹き替え " + UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        var results = [Take]()
        var complete = false
        defer { if !complete { try? fm.removeItem(at:folder) } }
        for (i,line) in utterances.enumerated() {
            try Task.checkCancellation()
            guard let selected = AVSpeechSynthesisVoice(identifier:overrides[line.speaker] ?? voice),
                  !selected.voiceTraits.contains(.isPersonalVoice) else { throw StudioError("この声は使用できません。Mac に入っている別の声を選んでください。") }
            let url = folder.appendingPathComponent(String(format:"Voice-%04d.wav",i+1))
            let phrase = AVSpeechUtterance(string:line.text)
            phrase.voice = selected
            phrase.rate = min(AVSpeechUtteranceMaximumSpeechRate,max(AVSpeechUtteranceMinimumSpeechRate,AVSpeechUtteranceDefaultSpeechRate*Float(speed)))
            let synth = AVSpeechSynthesizer()
            let stream = VoiceStream(url:url)
            synth.write(phrase,toBufferCallback:stream.accept)
            let deadline = ContinuousClock.now.advanced(by:.seconds(max(25,Double(line.text.count)/2)))
            do {
                while !stream.finished {
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline else { throw StudioError("音声の生成が応答しません。別の声を試してください。") }
                    try await Task.sleep(for:.milliseconds(25))
                }
                try stream.check()
                guard var m = await MediaImporter.item(url),m.duration > 0.01,m.hasAudio else { throw StudioError("読み上げを音声ファイルに保存できませんでした。") }
                m.name = String((line.speaker.isEmpty ? "" : line.speaker+"　") + line.text.prefix(38))
                m.bin = "吹き替え"
                results.append(Take(item:m,row:line))
            } catch {
                stream.stop()
                synth.stopSpeaking(at:.immediate)
                throw error
            }
            progress(Double(i+1)/Double(utterances.count))
        }
        try Task.checkCancellation()
        complete = true
        return results
    }
    /// Shorter lines wait for the next cue. A line more than 2.5 times its slot
    /// keeps its natural ending on another lane instead of being cut mid-word.
    public static func place(_ takes:[Take], in project:inout Project, fit:Bool = true) -> Int {
        var lanes = [Int](), overflow = 0
        for take in takes {
            let r = take.row.range, m = take.item
            let natural = max(1,project.frames(m.duration))
            let wanted = fit ? min(natural,r.count) : natural
            let rate = m.duration / max(0.0001,project.seconds(wanted))
            let stretch = fit && rate <= 2.5 && natural > wanted
            var c = Clip(content:.media(m.id),start:r.lowerBound,duration:stretch ? wanted : natural,name:m.name)
            c.speaker = take.row.speaker.isEmpty ? nil : take.row.speaker
            c.audio.role = .voice; c.audio.ducksMusic = true
            c.speed = stretch ? rate : 1
            if c.duration > r.count { overflow += 1 }
            if project.media(m.id) == nil { project.media.append(m) }
            if let n = lanes.first(where:{ project.tracks[$0].isFree(c.range) }) { project.tracks[n].clips.append(c) }
            else {
                let n = project.addTrack(.audio,name:"吹き替え \(lanes.count+1)")
                lanes.append(n); project.tracks[n].clips = [c]
            }
        }
        project.sortClips()
        return overflow
    }
}

/// AVSpeechSynthesizer uses its own serial callback queue. The file and the terminal
/// event share a lock so cancellation cannot leave a half-written WAV in the library.
private final class VoiceStream: @unchecked Sendable {
    private let lock = NSLock()
    private let url:URL
    private var file: AVAudioFile?
    private var failure: Error?
    private var closed = false
    private var wrote = false

    init(url:URL) { self.url = url }
    var finished:Bool { lock.withLock { closed } }
    func stop() { lock.withLock { closed = true; file = nil } }
    func check() throws {
        try lock.withLock {
            if let failure { throw failure }
            if !wrote { throw StudioError("音声が空でした。システム設定の読み上げ音声を確認してください。") }
        }
    }
    func accept(_ buffer: AVAudioBuffer) {
        lock.withLock {
            guard !closed else { return }
            // The compact macOS voices end the stream with an empty or single-frame buffer.
            guard let pcm = buffer as? AVAudioPCMBuffer,pcm.frameLength > 1 else { closed = true; file = nil; return }
            do {
                if file == nil {
                    let settings: [String:Any] = [AVFormatIDKey:kAudioFormatLinearPCM, AVSampleRateKey:pcm.format.sampleRate,
                        AVNumberOfChannelsKey:Int(pcm.format.channelCount),AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false,AVLinearPCMIsBigEndianKey:false]
                    file = try AVAudioFile(forWriting:url,settings:settings,commonFormat:pcm.format.commonFormat,interleaved:pcm.format.isInterleaved)
                }
                try file?.write(from:pcm)
                wrote = true
            } catch { failure = error; closed = true; file = nil }
        }
    }
}
