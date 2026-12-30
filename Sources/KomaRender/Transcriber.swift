import AVFoundation
import Foundation
import KomaCore
import Speech

/// 端末の中だけで話し声を文字にする
public enum Transcriber {
    public enum Failure: LocalizedError {
        case unsupported, noAudio
        public var errorDescription: String? { switch self { case .unsupported: "この言語の音声認識は、この Mac では使えません"; case .noAudio: "音声を読み取れませんでした" } }
    }

    /// 言語データが入っているか（入っていなければ初回にダウンロードが要る）
    public static func isReady(_ locale: Locale) async -> Bool {
        guard let l = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return false }
        let id = l.identifier(.bcp47)
        return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == id }
    }

    /// 戻り値の時刻は素材の先頭からの秒数
    public static func transcribe(_ item: MediaItem, locale: Locale = Locale(identifier: "ja-JP"), wordTimes: Bool = false, status: @escaping @Sendable (String) -> Void) async throws -> [SubtitleCue] {
        guard SpeechTranscriber.isAvailable, let l = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw Failure.unsupported }
        let transcriber = SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            status("音声認識の言語データを取得しています")
            try await request.downloadAndInstall()
        }
        status("音声を読み取っています")
        guard let s = await AudioReader.samples(item, rate: 16000), !s.isEmpty else { throw Failure.noAudio }
        let file = CacheFolder.folder("speech").appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: file) }
        try write(s, file)
        status("聞き取っています")
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let words = Task { () -> [(String, Double, Double)] in
            var out: [(String, Double, Double)] = []
            for try await r in transcriber.results {
                for run in r.text.runs {
                    let t = String(r.text[run.range].characters)
                    let span = run.audioTimeRange ?? r.range
                    out.append((t, span.start.seconds, span.end.seconds))
                }
            }
            return out
        }
        if let end = try await analyzer.analyzeSequence(from: try AVAudioFile(forReading: file)) { try await analyzer.finalizeAndFinish(through: end) } else { await analyzer.cancelAndFinishNow() }
        let found = try await words.value
        if wordTimes {
            var list = [SubtitleCue]()
            for (w,a,b) in found {
                guard b > a, a >= 0, !w.isEmpty else { continue }
                if let last = list.last, abs(a-last.start) < 1e-6,abs(b-last.end) < 1e-6 {
                    list[list.count-1].text += w
                } else { list.append(SubtitleCue(start:a,end:b,text:w)) }
            }
            return list
        }
        return tighten(cues(found), to: await Analyzer.voicedRanges(item) ?? [])
    }

    private static func write(_ s: [Float], _ url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let f = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(s.count)) else { throw Failure.noAudio }
        b.frameLength = b.frameCapacity
        s.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
        try f.write(from: b)
    }

    /// 前後の無音を含んだ時刻を、実際に声が出ている所へ寄せる
    static func tighten(_ cues: [SubtitleCue], to voiced: [ClosedRange<Double>]) -> [SubtitleCue] {
        cues.map { q in
            let inside = voiced.filter { $0.upperBound > q.start + 0.05 && $0.lowerBound < q.end - 0.05 }
            guard let first = inside.first, let last = inside.last else { return q }
            var r = q
            r.start = max(q.start, first.lowerBound - 0.05); r.end = max(r.start + 0.6, min(q.end, last.upperBound + 0.3))
            return r
        }
    }

    /// 言葉の並びを、句点・間・長さで読みやすく区切る
    static func cues(_ words: [(String, Double, Double)], limit: Int = 26) -> [SubtitleCue] {
        var out: [SubtitleCue] = []
        var text = "", start = 0.0, end = 0.0
        func flush() {
            var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            while let c = t.last, "、。".contains(c) { t.removeLast() }
            if !t.isEmpty { out.append(SubtitleCue(start: start, end: max(end, start + 0.6), text: t)) }
            text = ""
        }
        for (w, a, b) in words {
            if !text.isEmpty, a - end > 0.7 || text.count + w.count > limit { flush() }
            if text.isEmpty { start = a }
            text += w; end = b
            if let c = w.trimmingCharacters(in: .whitespaces).last, "。！？!?".contains(c) || (c == "、" && text.count > 14) { flush() }
        }
        flush()
        // 次の字幕と重ならないようにする
        for i in out.indices.dropLast() where out[i].end > out[i + 1].start { out[i].end = out[i + 1].start }
        return out.filter { $0.end > $0.start }
    }
}
