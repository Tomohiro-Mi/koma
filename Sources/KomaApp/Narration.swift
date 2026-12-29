import AVFoundation
import AppKit
import KomaCore
import KomaRender
import Observation
import SwiftUI

/// 音を録るもの。確認のときは、マイクの代わりに作った音を使える。
@MainActor protocol Mic {
    var name: String { get }
    /// 録り始めてからの秒数
    var time: Double { get }
    /// いまの大きさ（0…1）
    var level: Double { get }
    var isAlive: Bool { get }
    func start(_ url: URL) throws
    func stop()
}

@MainActor final class SystemMic: Mic {
    private var recorder: AVAudioRecorder?
    var name: String { AVCaptureDevice.default(for: .audio)?.localizedName ?? "" }
    var time: Double { recorder?.currentTime ?? 0 }
    var level: Double { guard let r = recorder else { return 0 }; r.updateMeters(); return ((Double(r.peakPower(forChannel: 0)) + 50) / 50).clamped(to: 0...1) }
    var isAlive: Bool { recorder?.isRecording ?? false }
    func start(_ url: URL) throws {
        // 途中で落ちても録れた分が残るよう、圧縮しない形で書く
        let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
        r.isMeteringEnabled = true
        guard r.record() else { throw CocoaError(.featureUnsupported) }
        recorder = r
    }
    func stop() { recorder?.stop(); recorder = nil }
}

/// 映像を見ながら声を吹き込む
@MainActor @Observable final class Narrator {
    enum Phase: Equatable { case closed, ready, counting(Int), recording }
    private(set) var phase = Phase.closed
    private(set) var level = 0.0
    private(set) var elapsed = 0.0
    private(set) var isDenied = false
    /// 直前に録ったもの。録り直すと入れ替える。
    private(set) var last: (clip: UUID, start: Int)?
    var mutes = UserDefaults.standard.object(forKey: "narrationMutes") as? Bool ?? true { didSet { UserDefaults.standard.set(mutes, forKey: "narrationMutes") } }
    var countsDown = UserDefaults.standard.object(forKey: "narrationCounts") as? Bool ?? true { didSet { UserDefaults.standard.set(countsDown, forKey: "narrationCounts") } }
    var isBusy: Bool { switch phase { case .counting, .recording: true; default: false } }
    var micName: String { mic.name }

    @ObservationIgnored private var mic: any Mic = SystemMic()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var take: (url: URL, start: Int, follows: Bool, wasMuted: Bool)?
    /// 録音の時刻と映像の時刻の差。再生が始まるまでのずれを、あとで差し引く。
    @ObservationIgnored private var offsets: [Double] = []

    func open(_ editor: Editor) {
        guard phase == .closed else { return }
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["KOMA_FAKE_MIC"] { mic = FakeMic(URL(fileURLWithPath: p)) }
        #endif
        editor.closePreview(); last = nil; phase = .ready
    }
    func close(_ editor: Editor) { cancel(editor); phase = .closed; last = nil }

    static func folder() throws -> URL {
        let u = Editor.folder.appendingPathComponent("録音", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func start(_ editor: Editor) {
        guard phase == .ready, task == nil else { return }
        task = Task {
            defer { task = nil }
            if mic is SystemMic {
                switch AVCaptureDevice.authorizationStatus(for: .audio) {
                case .authorized: break
                case .notDetermined: guard await AVCaptureDevice.requestAccess(for: .audio) else { isDenied = true; return }
                default: isDenied = true; return
                }
                guard AVCaptureDevice.default(for: .audio) != nil else { editor.toast = "マイクが見つかりません。つないでから、もう一度押してください"; return }
            }
            isDenied = false
            editor.playback.pause()
            if countsDown { for n in [3, 2, 1] { phase = .counting(n); try? await Task.sleep(for: .seconds(1)); if Task.isCancelled { return } } }
            record(editor)
        }
    }

    private func record(_ editor: Editor) {
        let play = editor.playback, at = editor.playhead, follows = editor.project.duration > 0 && at < editor.project.duration - 1
        let f = DateFormatter(); f.locale = Locale(identifier: "ja_JP_POSIX"); f.dateFormat = "yyyy-MM-dd HHmmss"
        do {
            let url = try Self.folder().appendingPathComponent("ナレーション \(f.string(from: Date())).wav")
            try mic.start(url)
            take = (url, at, follows, play.player.isMuted)
        } catch { phase = .ready; editor.toast = "録音を始められませんでした。\(error.localizedDescription)"; return }
        offsets = []; elapsed = 0; phase = .recording
        if follows { if mutes { play.player.isMuted = true }; play.play() }
        play.isLocked = true
        Task {
            while phase == .recording {
                level = max(mic.level, level * 0.8); elapsed = mic.time
                if follows, play.player.timeControlStatus == .playing {
                    let t = play.player.currentTime().seconds - editor.project.seconds(at)
                    if t > 0.02 { offsets.append(mic.time - t) }
                }
                if !mic.isAlive || (follows && !play.isPlaying) { await stop(editor); break }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    private func finish(_ editor: Editor) -> (url: URL, start: Int, follows: Bool, wasMuted: Bool)? {
        mic.stop(); editor.playback.isLocked = false; editor.playback.pause(); level = 0; phase = .ready
        guard let t = take else { return nil }
        editor.playback.player.isMuted = t.wasMuted; take = nil
        return t
    }

    func stop(_ editor: Editor) async {
        guard phase == .recording, let t = finish(editor) else { return }
        guard let m = await MediaImporter.item(t.url), m.duration > 0.2 else { editor.toast = "声を録れませんでした。マイクを確かめてください"; return }
        let lag = max(0, offsets.sorted().dropFirst(offsets.count / 2).first ?? 0)
        var c = Clip(content: .media(m.id), start: t.start, duration: 1, name: "ナレーション")
        c.sourceStart = min(lag, m.duration - 0.1)
        c.duration = max(1, Int((m.duration - c.sourceStart) * Double(editor.project.fps)))
        // 映像の終わりから先にはみ出して、黒い画面を足さない
        if t.follows { c.duration = max(1, min(c.duration, editor.project.duration - t.start)) }
        c.audio.role = .voice; c.audio.ducksMusic = true
        editor.edit("ナレーション") { p in p.media.append(m); p.place(c, onTrack: p.freeTrack(.audio, for: c.range)) }
        last = (c.id, t.start)
        editor.selection = [c.id]; editor.playback.seek(t.start)
        editor.toast = "声を入れました。鳴っている間は BGM が小さくなります"
    }
    /// 数えている間や録音中にやめる。録りかけは残さない。
    func cancel(_ editor: Editor) {
        task?.cancel()
        if case .counting = phase { phase = .ready }
        if phase == .recording, let t = finish(editor) { try? FileManager.default.removeItem(at: t.url); editor.playback.seek(t.start) }
    }
    /// 直前のものを外して、同じ所から録り直す。録ったファイルは素材に残る。
    func again(_ editor: Editor) {
        guard phase == .ready, let l = last else { return }
        if editor.project.clip(l.clip) != nil { editor.edit("ナレーションの録り直し") { $0.delete([l.clip]); $0.pruneEmptyTracks() } }
        last = nil; editor.playback.pause(); editor.playback.seek(l.start); start(editor)
    }
    func listen(_ editor: Editor) { if let l = last { editor.playback.seek(l.start); editor.playback.play() } }
}

struct NarrationBar: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        @Bindable var n = editor.narrator
        VStack(alignment: .leading, spacing: 10) {
            switch n.phase {
            case .counting(let c):
                HStack(spacing: 14) {
                    Text("\(c)").font(.system(size: 40, weight: .bold).monospacedDigit()).foregroundStyle(Ink.mark).frame(width: 40).contentTransition(.numericText(countsDown: true))
                    Text("まもなく始まります").font(.system(size: 13)); Spacer()
                    Button("やめる") { n.cancel(editor) }.buttonStyle(QuietButton())
                }
            case .recording:
                HStack(spacing: 10) {
                    Circle().fill(Ink.warn).frame(width: 10, height: 10)
                    Text("録音中 \(SourceView.clock(n.elapsed))").font(.system(size: 13, weight: .semibold).monospacedDigit()).lineLimit(1).fixedSize()
                    GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(Ink.canvas); Capsule().fill(n.level > 0.97 ? Ink.warn : Color(hex: 0x7CC08A)).frame(width: max(4, g.size.width * n.level)) } }.frame(height: 7).accessibilityLabel("声の大きさ")
                    Button("録り終える") { Task { await n.stop(editor) } }.buttonStyle(MarkButton()).help("スペース")
                    Button("やめる") { n.cancel(editor) }.buttonStyle(QuietButton()).help("録ったものを残さずにやめる（Esc）")
                }
            default:
                HStack {
                    Text("ナレーション").font(.system(size: 13, weight: .semibold))
                    if !n.micName.isEmpty { Text(n.micName).font(.system(size: 11)).foregroundStyle(Ink.faint).lineLimit(1) }
                    Spacer()
                    IconButton(symbol: "xmark", name: "閉じる", size: 11) { n.close(editor) }
                }
                if n.isDenied {
                    Text("マイクの使用が許可されていません。システム設定の「プライバシーとセキュリティ」→「マイク」で Koma を許可してください。").font(.system(size: 12)).foregroundStyle(Ink.warn).fixedSize(horizontal: false, vertical: true)
                    Button("設定を開く") { if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(u) } }.buttonStyle(QuietButton())
                }
                HStack(spacing: 14) {
                    Toggle("録音中は映像の音を消す", isOn: $n.mutes).help("スピーカーの音がマイクに入るのを防ぎます。ヘッドホンなら切っても構いません")
                    Toggle("3 つ数えてから", isOn: $n.countsDown)
                }.toggleStyle(.checkbox).font(.system(size: 12))
                HStack(spacing: 6) {
                    if n.last != nil {
                        Button("聞いてみる") { n.listen(editor) }.buttonStyle(MarkButton())
                        Button("録り直す") { n.again(editor) }.buttonStyle(QuietButton())
                        Button("続けて別の声を録る") { n.start(editor) }.buttonStyle(QuietButton())
                    } else {
                        Button { n.start(editor) } label: { Label("ここから録る", systemImage: "mic.fill") }.buttonStyle(MarkButton())
                        Text("再生位置の映像を流しながら録ります").font(.system(size: 11)).foregroundStyle(Ink.dim)
                    }
                }.lineLimit(1)
            }
        }.padding(14).frame(maxWidth: 460).background(Ink.raised, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.line)).shadow(color: .black.opacity(0.35), radius: 14, y: 4)
    }
}

#if DEBUG
/// 確認用。用意した音のファイルを、録った長さの分だけ書き写す。
@MainActor final class FakeMic: Mic {
    private let source: URL
    private var began: Date?, to: URL?
    init(_ u: URL) { source = u }
    let name = "確認用の音"
    var time: Double { began.map { Date().timeIntervalSince($0) } ?? 0 }
    var level: Double { 0.5 + 0.4 * sin(time * 9) }
    var isAlive: Bool { began != nil }
    func start(_ url: URL) throws { began = Date(); to = url }
    func stop() {
        defer { began = nil }
        guard let to, let f = try? AVAudioFile(forReading: source), let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(time * f.processingFormat.sampleRate)) else { return }
        try? f.read(into: b)
        if let o = try? AVAudioFile(forWriting: to, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: f.processingFormat.sampleRate, AVNumberOfChannelsKey: f.processingFormat.channelCount, AVLinearPCMBitDepthKey: 16]) { try? o.write(from: b) }
    }
}
#endif
