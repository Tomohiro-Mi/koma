#if DEBUG
import AppKit
import KomaCore

/// 開発中の確認用。KOMA_DRIVE で渡したフォルダーの cmd を読み、本物と同じマウス・キー操作をアプリの中だけに流す。
/// 製品版には入らない。
@MainActor final class TestDriver {
    static var shared: TestDriver?
    /// 次に開くファイルのパネルが返す場所
    static var answers: [URL] = []
    private let folder: URL, editor: Editor
    private var lines: [String] = [], out: [String] = [], running = false

    static func start(_ editor: Editor) { if let p = ProcessInfo.processInfo.environment["KOMA_DRIVE"] { shared = TestDriver(URL(fileURLWithPath: p), editor) } }
    init(_ folder: URL, _ editor: Editor) {
        self.folder = folder; self.editor = editor
        editor.playback.player.isMuted = true
        Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
    }
    private func poll() {
        let file = folder.appendingPathComponent("cmd")
        guard !running, let s = try? String(contentsOf: file, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: file)
        lines = s.split(separator: "\n").map(String.init); out = []; running = true
        Task { for l in lines { await run(l) }; try? out.joined(separator: "\n").write(to: folder.appendingPathComponent("done"), atomically: true, encoding: .utf8); running = false }
    }
    private var window: NSWindow? {
        let w = NSApp.windows.filter { $0.isVisible && $0.frame.width > 500 }.max { $0.frame.width < $1.frame.width }
        return w?.attachedSheet ?? w
    }
    private func mods(_ a: [String]) -> NSEvent.ModifierFlags {
        var m: NSEvent.ModifierFlags = []
        if a.contains("cmd") { m.insert(.command) }; if a.contains("shift") { m.insert(.shift) }; if a.contains("opt") { m.insert(.option) }; if a.contains("ctrl") { m.insert(.control) }
        return m
    }
    private func mouse(_ t: NSEvent.EventType, _ p: CGPoint, _ m: NSEvent.ModifierFlags, _ clicks: Int = 1) {
        guard let w = window else { return }
        let q = CGPoint(x: p.x, y: w.frame.height - p.y)
        if let e = NSEvent.mouseEvent(with: t, location: q, modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: t == .leftMouseUp ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
    }
    private func rest(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private func run(_ line: String) async {
        let a = line.split(separator: " ").map(String.init); guard let name = a.first else { return }
        let n = a.dropFirst().compactMap(Double.init), m = mods(a)
        switch name {
        case "front": NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil); await rest(150)
        case "size": if let w = window, n.count > 1 { w.setFrame(CGRect(x: w.frame.minX, y: w.frame.maxY - n[1], width: n[0], height: n[1]), display: true) }
        case "click", "double", "right":
            let p = CGPoint(x: n[0], y: n[1]), (d, u): (NSEvent.EventType, NSEvent.EventType) = name == "right" ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
            mouse(.mouseMoved, p, m); await rest(20); mouse(d, p, m); await rest(25); mouse(u, p, m); await rest(30)
            if name == "double" { mouse(d, p, m, 2); await rest(20); mouse(u, p, m, 2); await rest(30) }
        case "drag":
            let p = CGPoint(x: n[0], y: n[1]), q = CGPoint(x: n[2], y: n[3])
            mouse(.leftMouseDown, p, m); await rest(30)
            for i in 1...14 { let k = Double(i) / 14; mouse(.leftMouseDragged, CGPoint(x: p.x + (q.x - p.x) * k, y: p.y + (q.y - p.y) * k), m); await rest(16) }
            if a.contains("hold") { return }
            mouse(.leftMouseUp, q, m); await rest(60)
        case "move": mouse(.mouseMoved, CGPoint(x: n[0], y: n[1]), m); await rest(30)
        case "key":
            let code = UInt16(n[0]), chars = a.count > 2 ? a[2] : ""
            for t in [NSEvent.EventType.keyDown, .keyUp] { if let w = window, let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: chars == "-" ? "" : chars, charactersIgnoringModifiers: chars == "-" ? "" : chars, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }; await rest(15) }
        case "type": (window?.firstResponder as? NSText)?.insertText(line.dropFirst(5)); await rest(30)
        case "answer": Self.answers.append(URL(fileURLWithPath: String(line.dropFirst(7))))
        case "part": if let p = Part(token: a[1]) { editor.add(p, at: n.first.map { Int($0) }, track: n.count > 1 ? Int(n[1]) : nil) } else { out.append("部品なし \(a[1])") }
        case "time": // 直前の操作から、画面に映し終わるまでの時間
            let t = Date(); await rest(5); while !editor.playback.isSettled { await rest(4) }; out.append("\(line.dropFirst(5)): \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        case "wait": await rest(Int(n[0]))
        case "open": editor.open(file: URL(fileURLWithPath: String(line.dropFirst(5))))
        case "import": editor.importMedia([URL(fileURLWithPath: String(line.dropFirst(7)))])
        case "drop": WizardDraft.shared.load([URL(fileURLWithPath: String(line.dropFirst(5)))]); editor.sheet = .wizard(nil)
        case "seek": editor.playback.seek(Int(n[0]))
        case "state":
            let p = editor.project
            out.append("rev \(editor.revision) play \(editor.playback.isPlaying) at \(editor.playhead)/\(p.duration) sel \(editor.selection.count) trans \(editor.pickedTransition != nil) undo \(editor.undoName ?? "-") toast \(editor.toast ?? "-") key \(NSApp.keyWindow != nil) resp \(type(of: window?.firstResponder))")
            for (i, t) in p.tracks.enumerated() where a.contains("tracks") { out.append("  \(i) \(t.kind) \(t.clips.prefix(9).map { "\($0.start)+\($0.duration)\(editor.selection.contains($0.id) ? "*" : "") \($0.name.prefix(8))" }.joined(separator: " | ")) … \(t.clips.count)") }
        default: out.append("? \(line)")
        }
    }
}
#endif
