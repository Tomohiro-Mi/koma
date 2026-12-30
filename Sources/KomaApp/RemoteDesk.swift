import AVFoundation
import CoreImage.CIFilterBuiltins
import ImageIO
import KomaCore
import KomaLink
import KomaRender
import Network
import SwiftUI
import UniformTypeIdentifiers

/// iPad のコントローラを受け付ける。合言葉を渡した端末だけがつながり、使うと決めるまでは何も待ち受けない。
@MainActor @Observable final class RemoteDesk {
    @MainActor final class Guest: Identifiable {
        let id = UUID(), channel: RemoteChannel, since = Date()
        var name = "", isReady = false, wantsPicture = false, heard = Date()
        var status: RemoteStatus?, timeline: RemoteTimeline?, transport: RemoteTransport?, toast: String?, picture = 0
        init(_ c: RemoteChannel) { channel = c }
    }
    private(set) var isOn = false
    private(set) var problem = ""
    private(set) var pairing: RemotePairing?
    private(set) var names: [String] = []
    @ObservationIgnored private var guests: [Guest] = []
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private weak var editor: Editor?
    private static let maximum = 4

    // MARK: 合言葉

    private static var file: URL {
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["KOMA_DRIVE"] { return URL(fileURLWithPath: p).appendingPathComponent("remote.json") }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Koma/remote.json")
    }
    static var computerName: String {
        #if DEBUG
        if let n = ProcessInfo.processInfo.environment["KOMA_DRIVE_NAME"] { return n }
        #endif
        return Host.current().localizedName ?? "Mac"
    }
    private func load(renew: Bool) throws -> RemotePairing {
        if !renew, let d = try? Data(contentsOf: Self.file), var p = try? JSONDecoder().decode(RemotePairing.self, from: d), p.secret.count == RemotePairing.secretBytes { p.name = Self.computerName; return p }
        let p = RemotePairing.make(name: Self.computerName), folder = Self.file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // ほかの利用者が読めない状態で作ってから置き換える
        let part = folder.appendingPathComponent(".remote-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: part.path, contents: try JSONEncoder().encode(p), attributes: [.posixPermissions: 0o600]) else { throw StudioError("ペアリングの情報を保存できませんでした。") }
        guard rename(part.path, Self.file.path) == 0 else { try? FileManager.default.removeItem(at: part); throw StudioError("ペアリングの情報を保存できませんでした。") }
        return p
    }

    // MARK: 入り切り

    func restore(_ editor: Editor) {
        guard ProcessInfo.processInfo.environment["KOMA_DRIVE"] == nil, UserDefaults.standard.bool(forKey: "remote.on") else { return }
        start(editor)
    }
    func start(_ editor: Editor, renew: Bool = false) {
        stop(remember: false); self.editor = editor; problem = ""
        do {
            let p = try load(renew: renew), l = try NWListener(using: p.parameters(), on: .any)
            l.service = .init(name: p.name, type: RemoteLink.service, txtRecord: NWTXTRecord(["id": p.id.uuidString, "v": "\(RemoteLink.version)"]))
            l.stateUpdateHandler = { [weak self, weak l] s in MainActor.assumeIsolated {
                guard let self, self.listener === l else { return }
                switch s {
                case .ready: self.problem = ""
                case .waiting(let e): self.problem = "ネットワークを待っています。\(e.localizedDescription)"
                case .failed(let e): self.stop(remember: false); self.problem = "受け付けを始められませんでした。\(e.localizedDescription)"
                default: break
                }
            } }
            l.newConnectionHandler = { [weak self] c in MainActor.assumeIsolated { self?.welcome(c) } }
            listener = l; pairing = p; isOn = true
            l.start(queue: .main)
            if ProcessInfo.processInfo.environment["KOMA_DRIVE"] == nil { UserDefaults.standard.set(true, forKey: "remote.on") }
        } catch { problem = error.localizedDescription }
    }
    func stop(remember: Bool = true) {
        listener?.cancel(); listener = nil; work?.cancel(); work = nil
        for g in guests { g.channel.close() }
        guests = []; pairing = nil; isOn = false; refreshNames()
        if remember, ProcessInfo.processInfo.environment["KOMA_DRIVE"] == nil { UserDefaults.standard.set(false, forKey: "remote.on") }
    }

    // MARK: 接続

    private func welcome(_ c: NWConnection) {
        guard isOn, guests.count < Self.maximum else { c.cancel(); return }
        let g = Guest(RemoteChannel(c, limit: 1 << 16))
        guests.append(g)
        g.channel.start(state: { [weak self, weak g] s in
            guard let self, let g else { return }
            switch s {
            case .closed: self.remove(g)
            default: break
            }
        }, receive: { [weak self, weak g] p in if let self, let g, case .message(let d) = p { self.receive(d, g) } })
        if work == nil { work = Task { [weak self] in await self?.run() } }
    }
    private func remove(_ g: Guest) { guests.removeAll { $0 === g }; g.channel.close(); refreshNames() }
    private func refreshNames() {
        names = guests.filter(\.isReady).map(\.name)
        if names.isEmpty { if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil } }
        else if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "iPad のコントローラ") }
    }

    private func receive(_ d: Data, _ g: Guest) {
        g.heard = Date()
        guard let m = try? JSONDecoder().decode(RemoteRequest.self, from: d) else { return }
        if case .hello(let version, let name) = m {
            guard version == RemoteLink.version else {
                g.channel.send(RemoteUpdate.notice("Koma と iPad アプリの版が合いません。両方を新しくしてください。")); return
            }
            g.name = String(name.prefix(60)); g.isReady = true; refreshNames()
            g.channel.send(RemoteUpdate.hello(version: RemoteLink.version, name: Self.computerName, commands: TimelineCommand.all.map { .init(id: $0.id, label: $0.label, section: $0.section) }))
            return
        }
        guard g.isReady, let editor else { return }
        switch m {
        case .hello: break
        case .ping: g.channel.send(RemoteUpdate.pong)
        case .preview(let on): g.wantsPicture = on; g.picture = 0
        default:
            if let why = Self.blocked(editor) { g.channel.send(RemoteUpdate.notice(why)); return }
            perform(m, editor, g)
        }
    }

    /// Mac のキー操作と同じ条件で受け付ける
    static func blocked(_ e: Editor) -> String? {
        if !e.isOpen { return "Mac の Koma で作品を開いてください" }
        if e.narrator.isBusy { return "録音中は操作できません" }
        if e.sheet != nil { return "Mac で開いている画面を閉じると操作できます" }
        if NSApp.modalWindow != nil || NSApp.windows.contains(where: { $0.isVisible && $0.attachedSheet != nil }) { return "Mac の確認画面に答えると操作できます" }
        if e.source != nil { return "Mac で素材を下見しています" }
        return nil
    }

    private func perform(_ m: RemoteRequest, _ e: Editor, _ g: Guest) {
        let last = max(0, e.project.duration - 1)
        switch m {
        case .command(let id):
            if id.hasPrefix("tool.") {
                if let t = EditTool(rawValue: String(id.dropFirst(5))) { e.tools(t) }
            } else if TimelineCommand.builtIn.contains(where: { $0.id == id }) { e.execute(id) }
        case .seek(let f): e.playback.pause(); e.playback.seek(f.clamped(to: 0...last))
        case .jog(let n): e.playback.pause(); e.playback.seek((e.playhead + n.clamped(to: -100_000...100_000)).clamped(to: 0...last))
        case .undo: e.undo()
        case .redo: e.redo()
        case .master(let v): if v.isFinite { e.edit("全体の音量", merging: true) { $0.masterVolume = v.clamped(to: 0...2) } }
        case .strip(let role, let field, let v):
            guard v.isFinite, let role = AudioRole(rawValue: role) else { return }
            let x = v.clamped(to: field.range)
            switch field {
            case .decibels: e.edit(role.label + "・音量", merging: true) { $0.mix[role].decibels = x }
            case .balance: e.edit(role.label + "・左右", merging: true) { $0.mix[role].balance = x }
            case .mute: e.edit(role.label + "・消音") { $0.mix[role].mute = x > 0.5 }
            case .solo: e.edit(role.label + "・ソロ") { $0.mix[role].solo = x > 0.5 }
            }
        case .select(let id, let adding):
            guard e.project.clip(id) != nil else { return }
            let ids = e.project.expandingGroups([id])
            if adding { if ids.isSubset(of: e.selection) { e.selection.subtract(ids) } else { e.selection.formUnion(ids) } } else { e.selection = ids }
        case .color(let values):
            guard Self.colored(e) != nil else { g.channel.send(RemoteUpdate.notice("色を変えるクリップを選んでください")); return }
            var pairs: [(WritableKeyPath<ColorAdjust, Double>, Double)] = []
            for (k, v) in values { if v.isFinite, let path = Self.paths[k], let r = RemoteDial.ranges[k] { pairs.append((path, v.clamped(to: r))) } }
            guard !pairs.isEmpty else { return }
            let label = pairs.count > 4 ? "色を戻す" : RemoteWheel.all.first { w in values.keys.contains { w.keys.contains($0) } }.map { $0.label + "の色" } ?? "色の調整"
            e.change(label) { c in for (p, v) in pairs { c.color[keyPath: p] = v } }
        case .hello, .ping, .preview: break
        }
    }
    static let paths: [String: WritableKeyPath<ColorAdjust, Double>] = [
        "exposure": \.exposure, "contrast": \.contrast, "saturation": \.saturation, "vibrance": \.vibrance, "temperature": \.temperature, "tint": \.tint,
        "highlights": \.highlights, "shadows": \.shadows, "fade": \.fade, "hue": \.hue, "sharpen": \.sharpen, "vignette": \.vignette, "grain": \.grain, "bloom": \.bloom,
        "liftR": \.liftR, "liftG": \.liftG, "liftB": \.liftB, "gammaR": \.gammaR, "gammaG": \.gammaG, "gammaB": \.gammaB, "gainR": \.gainR, "gainG": \.gainG, "gainB": \.gainB,
    ]
    private static func colored(_ e: Editor) -> ColorAdjust? { e.isAudioSelected ? nil : e.selectedClips.first?.color }

    // MARK: 知らせる

    private func run() async {
        var statusKey: Int?, status = RemoteStatus(), line = RemoteTimeline(), lineKey: Int?, lineAt = Date.distantPast, shown = 0
        let camera = RemoteCamera()
        defer { camera.detach() }
        while !Task.isCancelled, !guests.isEmpty, let editor {
            for g in guests where Date().timeIntervalSince(g.isReady ? g.heard : g.since) > 10 { remove(g) }
            let blocked = Self.blocked(editor), p = editor.project
            var h = Hasher()
            h.combine(editor.revision); h.combine(editor.selection); h.combine(blocked); h.combine(p.id); h.combine(editor.cutRange); h.combine(editor.playback.isLooping); h.combine(editor.isSnapping)
            let key = h.finalize()
            if key != statusKey { statusKey = key; status = Self.status(editor, blocked) }
            // 長い作品でスライダーを動かしても、並びの作り直しは毎秒 5 回まで
            let next = editor.revision &* 31 &+ p.id.hashValue
            if next != lineKey, Date().timeIntervalSince(lineAt) > 0.2 { lineKey = next; lineAt = Date(); line = editor.isOpen ? Self.timeline(p) : RemoteTimeline() }
            var t = RemoteTransport()
            if editor.isOpen { t.frame = editor.playhead; t.code = Timecode.smpte(t.frame, fps: p.fps); t.isPlaying = editor.playback.isPlaying; t.shuttle = Double(editor.playback.shuttle) }
            let wants = editor.isOpen && guests.contains { $0.isReady && $0.wantsPicture }
            if wants, let d = await camera.shoot(editor.playback) { shown += 1; camera.last = d } else if !wants { camera.detach() }
            for g in guests where g.isReady {
                if g.timeline != line { g.timeline = line; g.channel.send(RemoteUpdate.timeline(line)) }
                if g.status != status { g.status = status; g.channel.send(RemoteUpdate.status(status)) }
                if g.transport != t { g.transport = t; g.channel.send(RemoteUpdate.transport(t)) }
                if g.toast != editor.toast { g.toast = editor.toast; if let s = editor.toast { g.channel.send(RemoteUpdate.notice(s)) } }
                if g.wantsPicture, g.picture != shown, let d = camera.last { g.picture = shown; g.channel.send(picture: d) }
            }
            try? await Task.sleep(for: .milliseconds(33))
        }
        if !Task.isCancelled { work = nil }
    }
    private static func status(_ e: Editor, _ blocked: String?) -> RemoteStatus {
        var s = RemoteStatus()
        s.isOpen = e.isOpen; s.blocked = blocked
        guard e.isOpen else { return s }
        let p = e.project, mix = p.mix, chosen = e.selectedClips
        s.name = p.name; s.undo = e.undoName; s.redo = e.redoName
        s.selection = chosen.map(\.id); s.target = chosen.count > 1 ? "\(chosen.count) 個のクリップ" : chosen.first?.name ?? ""
        s.color = colored(e).map { c in paths.mapValues { c[keyPath: $0] } }
        s.strips = [AudioRole.original, .voice, .music, .effect].map { r in
            var x = RemoteStrip(role: r.rawValue, label: r.label); let m = mix[r]
            x.decibels = m.decibels; x.balance = m.balance; x.mute = m.mute; x.solo = m.solo; return x
        }
        s.master = p.masterVolume; s.range = e.cutRange; s.isLooping = e.playback.isLooping; s.isSnapping = e.isSnapping
        return s
    }
    private static func timeline(_ p: Project) -> RemoteTimeline {
        var t = RemoteTimeline()
        t.duration = p.duration; t.base = p.fps.base; t.markers = p.markers.map(\.frame)
        let video = p.tracks.filter { $0.kind != .audio }.reversed(), audio = p.tracks.filter { $0.kind == .audio }
        t.tracks = (Array(video) + audio).map { k in
            .init(id: k.id, name: k.name, isSound: k.kind == .audio, isLocked: k.isLocked, clips: k.clips.map { c in
                let tint: RemoteTimeline.Tint = switch c.content {
                case _ where k.kind == .audio: .sound
                case .media, .sequence, .placeholder: .media
                case .title: .title
                case .graphic, .scene: .shape
                case .background, .overlay, .adjustment: .other
                }
                return .init(id: c.id, start: c.start, count: c.duration, name: String(c.name.prefix(40)), tint: tint)
            })
        }
        return t
    }

    #if DEBUG
    var report: String { "remote \(isOn) guests \(names) \(problem)" }
    #endif
}

/// 主画面が映しているコマを小さな JPEG にする。描き直しはしない。
@MainActor private final class RemoteCamera {
    private let tap = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    private weak var item: AVPlayerItem?
    private var shot = Date.distantPast
    private var isFresh = true
    var last: Data?
    func detach() { item?.remove(tap); item = nil; last = nil }
    func shoot(_ play: Playback) async -> Data? {
        guard let now = play.player.currentItem else { detach(); return nil }
        if now !== item {
            item?.remove(tap); item = now; now.add(tap); isFresh = true
            if !play.isPlaying { play.seek(play.frame) }
        }
        guard now.status == .readyToPlay, Date().timeIntervalSince(shot) > (play.isPlaying ? 0.095 : 0.045) else { return nil }
        let time = now.currentTime()
        guard time.isNumeric, isFresh || tap.hasNewPixelBuffer(forItemTime: time), let b = tap.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
        shot = Date(); isFresh = false
        return await Task.detached(priority: .userInitiated) { () -> Data? in
            let image = CIImage(cvPixelBuffer: b), k = min(1, 720 / max(1, max(image.extent.width, image.extent.height)))
            let small = image.transformed(by: .init(scaleX: k, y: k)), size = CGSize(width: small.extent.width.rounded(.down), height: small.extent.height.rounded(.down))
            guard let cg = FrameRenderer.shared.cgImage(small, size: size) else { return nil }
            let out = NSMutableData()
            guard let d = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 0.62] as CFDictionary)
            return CGImageDestinationFinalize(d) ? out as Data : nil
        }.value
    }
}

struct RemoteTool: View {
    @Environment(Editor.self) private var editor
    @State private var asksRenewal = false
    private var desk: RemoteDesk { editor.remote }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ToolBlock("iPad から操作する") {
                    HStack {
                        Toggle("iPad の接続を受け付ける", isOn: Binding(get: { desk.isOn }, set: { $0 ? desk.start(editor) : desk.stop() })).toggleStyle(.switch).tint(Ink.mark)
                        Spacer()
                        if desk.isOn { Text(desk.names.isEmpty ? "接続を待っています" : desk.names.joined(separator: "、") + " とつながっています").foregroundStyle(desk.names.isEmpty ? Ink.dim : Ink.mark) }
                    }
                    ToolHint("次に Koma を開いたときも、この設定を使います。同じ Wi-Fi か、近くにある iPad とつながります。")
                    ToolHint(desk.problem, warning: true)
                }
                if let p = desk.pairing {
                    ToolBlock("ペアリング") {
                        HStack(alignment: .top, spacing: 18) {
                            if let q = Self.qr(p.url.absoluteString) {
                                Image(decorative: q, scale: 1).interpolation(.none).resizable().frame(width: 176, height: 176).padding(10).background(.white, in: RoundedRectangle(cornerRadius: 8)).accessibilityLabel("ペアリング用の QR コード")
                            }
                            VStack(alignment: .leading, spacing: 9) {
                                Text("1　iPad で Koma Control を開き、「QR を読み取る」を押します。")
                                Text("2　左の QR に iPad を向けます。")
                                Text("3　この画面を閉じると、iPad から操作できます。")
                                Text("カメラを使えないときは、この文字を入力します。").foregroundStyle(Ink.dim).padding(.top, 6)
                                Text(p.code).font(.system(size: 17, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                                Button("ペアリングをやり直す…") { asksRenewal = true }.buttonStyle(QuietButton()).padding(.top, 4)
                            }.font(.system(size: 12.5))
                        }
                        ToolHint("QR と文字は、この Mac の Koma を操作できる鍵です。ほかの人に見せないでください。iPad を手放したときは「ペアリングをやり直す…」で古い鍵を無効にします。")
                    }
                }
            }.padding(18)
        }
        .confirmationDialog("ペアリングをやり直しますか？", isPresented: $asksRenewal) {
            Button("新しい鍵にする") { desk.start(editor, renew: true) }
            Button("やめる", role: .cancel) {}
        } message: { Text("今までの iPad はつながらなくなります。新しい QR を読み取ると、また使えます。") }
    }
    private static func qr(_ s: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator(); f.message = Data(s.utf8); f.correctionLevel = "M"
        guard let o = f.outputImage else { return nil }
        return CIContext().createCGImage(o, from: o.extent)
    }
}
