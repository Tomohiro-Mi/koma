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
    var punch = false
    var replace = true
    var saving = false
    private var region:Range<Int>?
    private var redo:UUID?
    var isBusy: Bool { if saving { return true }; return switch phase { case .counting, .recording: true; default: false } }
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
        editor.closePreview(); last = nil; punch = false; region = nil; redo = nil; phase = .ready
    }
    func close(_ editor: Editor) { cancel(editor); phase = .closed; last = nil }

    static func folder() throws -> URL {
        let u = Editor.folder.appendingPathComponent("録音", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func start(_ editor: Editor, retake: UUID? = nil) {
        guard phase == .ready, task == nil, !saving else { return }
        region = retake.flatMap { editor.project.clip($0)?.range } ?? (punch ? editor.cutRange : nil)
        if punch && region == nil { editor.toast = "先に I と O で区間を指定してください"; return }
        redo = retake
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
            guard !Task.isCancelled,phase == .ready else { return }
            editor.playback.pause()
            if let region { editor.playback.seek(region.lowerBound) }
            if countsDown { for n in [3, 2, 1] { phase = .counting(n); try? await Task.sleep(for: .seconds(1)); if Task.isCancelled { return } } }
            record(editor)
        }
    }

    private func record(_ editor: Editor) {
        let play = editor.playback, at = editor.playhead, follows = editor.project.duration > 0 && at < editor.project.duration - 1
        let f = DateFormatter(); f.locale = Locale(identifier: "ja_JP_POSIX"); f.dateFormat = "yyyy-MM-dd HHmmss"
        do {
            let url = try Self.folder().appendingPathComponent("ナレーション \(f.string(from: Date()))-\(UUID().uuidString.prefix(6)).wav")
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
                let reached = region.map { span in
                    (follows && play.player.currentTime().seconds >= editor.project.seconds(span.upperBound) &&
                       mic.time > editor.project.seconds(span.count)*0.8) ||
                    (!follows && mic.time >= editor.project.seconds(span.count)) ||
                    mic.time > editor.project.seconds(span.count)+2
                } ?? false
                if reached || !mic.isAlive || (follows && !play.isPlaying) { await stop(editor); break }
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
        let original = editor.project.id, target = region, previous = redo
        saving = true
        let media = await MediaImporter.item(t.url)
        saving = false
        guard original == editor.project.id else { return }
        guard let m = media, m.duration > (target == nil ? 0.2 : 0.02) else { editor.toast = "声を録れませんでした。マイクを確かめてください"; return }
        let lag = min(max(0, offsets.sorted().dropFirst(offsets.count / 2).first ?? 0),max(0,m.duration-0.04))
        let count = max(1,Int((m.duration-lag)*Double(editor.project.fps)))
        let end = t.follows ? min(editor.project.duration,t.start+count) : t.start+count
        let span = target ?? t.start..<max(t.start+1,end)
        do {
            var id:UUID?
            try editor.apply(target == nil ? "ナレーション" : "区間を録音") {
                id = try $0.punchIn(m,range:span,lag:lag,replacing:previous,replaceVoice:target != nil && replace)
            }
            if let id, let c = editor.project.clip(id) {
                last = (c.id,c.start)
                editor.selection = [c.id]; editor.playback.seek(c.start)
                editor.toast = c.duration < span.count ? "録れた部分だけに声を入れました。" : "声を入れました。鳴っている間は BGM が小さくなります"
            }
        } catch {
            editor.edit("録音を素材に追加") { $0.media.append(m) }
            editor.toast = error.localizedDescription + " 録音は素材に残しました。"
        }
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
        editor.playback.pause(); editor.playback.seek(l.start)
        start(editor,retake:editor.project.clip(l.clip) == nil ? nil : l.clip)
    }
    func listen(_ editor: Editor) { if let l = last,let span = editor.project.clip(l.clip)?.range { editor.playback.audition(span) } }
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
                DialogueCue()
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
                        Button { n.start(editor) } label: { Label(n.punch ? "区間を録る" : "ここから録る", systemImage: "mic.fill") }.buttonStyle(MarkButton())
                        Text(n.punch ? "区間の終わりで自動停止します" : "再生位置の映像を流しながら録ります").font(.system(size: 11)).foregroundStyle(Ink.dim)
                    }
                }.lineLimit(1).disabled(n.saving)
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

private struct DialogueCue:View {
    @Environment(Editor.self) private var editor
    private var p:Project { editor.project }
    private var cues:[Clip] {
        p.captionTracks.filter { !$0.isHidden }.flatMap { p.captionClips($0.id) }.sorted { $0.start < $1.start }
    }
    var body:some View {
        @Bindable var n = editor.narrator
        let at = editor.cutRange?.lowerBound ?? editor.playhead
        let cue = cues.first(where:{ $0.range.contains(at) }) ?? cues.first { $0.start >= at }
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                Toggle("I / O 内で録る",isOn:$n.punch).disabled(editor.cutRange == nil)
                if n.punch {
                    Toggle("重なる声を差し替え",isOn:$n.replace)
                        .help("ロックされていない等速の音声トラックで「声・ナレーション」の区間を差し替えます")
                    if let r = editor.cutRange { Text(Timecode.string(frame:r.count,fps:p.fps)).monospacedDigit().foregroundStyle(Ink.mark) }
                }
            }.toggleStyle(.checkbox)
            if let c = cue {
                HStack {
                    Button { if let before = cues.last(where:{ $0.start < c.start }) { pick(before) } } label:{ Image(systemName:"chevron.left") }.help("前の字幕")
                    Button("字幕を区間に") { pick(c) }
                    Button { if let after = cues.first(where:{ $0.start > c.start }) { pick(after) } } label:{ Image(systemName:"chevron.right") }.help("次の字幕")
                    Text(c.title?.texts.first ?? c.name).lineLimit(2).help(c.title?.texts.first ?? c.name)
                }.buttonStyle(QuietButton())
            }
            if let l = n.last,let take = p.clip(l.clip), let prior = take.takes,!prior.isEmpty {
                Menu("過去のテイクを聴く（\(prior.count)）") {
                    ForEach(prior) { source in
                        Button(p.media(source.id)?.name ?? "以前の録音") {
                            do {
                                try editor.apply("ナレーションのテイクを切り替え") { try $0.audition(l.clip,media:source.id) }
                                n.listen(editor)
                            } catch { editor.toast = error.localizedDescription }
                        }
                    }
                }.fixedSize()
            }
        }.font(.system(size:12)).onChange(of:editor.cutRange) { _,r in if r == nil { n.punch = false } }
    }
    private func pick(_ c:Clip) {
        editor.playback.pause()
        editor.markedTime.set(c.range)
        editor.playback.seek(c.start)
        editor.narrator.punch = true
    }
}
