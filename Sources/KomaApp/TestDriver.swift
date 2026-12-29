#if DEBUG
import AppKit
import KomaCore
import ObjectiveC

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
        // AppKit は途中の例外を黙って受け止めるので、投げられた場所を必ず残す
        objc_setExceptionPreprocessor { e in FileHandle.standardError.write(Data("例外: \(e)\n\(Thread.callStackSymbols.prefix(16).joined(separator: "\n"))\n".utf8)); return e }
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
    /// 次の操作を、開いている小窓（ポップオーバー）に送るか
    private var aimsPopover = false
    private var window: NSWindow? {
        if aimsPopover, let p = NSApp.windows.first(where: { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }) { return p }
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
        case "srtin": SubtitleFiles.load(editor)
        case "srtout": SubtitleFiles.save(editor)
        case "menu": // メニューバーの項目を名前で実行する
            func find(_ m: NSMenu) -> (NSMenu, Int)? { m.update(); for (i, x) in m.items.enumerated() { if x.title == a.dropFirst().joined(separator: " ") { return (m, i) }; if let s = x.submenu, let f = find(s) { return f } }; return nil }
            if let (m, i) = NSApp.mainMenu.flatMap(find) { if m.items[i].isEnabled { m.performActionForItem(at: i) } else { out.append("無効: \(m.items[i].title)") } } else { out.append("メニューなし \(line)") }
        case "dropon": // dropon x y 部品または/ファイル — 実際のドラッグと同じ受け口に渡す
            guard let w = window, let root = w.contentView else { return }
            let q = CGPoint(x: n[0], y: w.frame.height - n[1]), what = a.dropFirst(3).joined(separator: " ")
            var v = root.hitTest(root.superview?.convert(q, from: nil) ?? q)
            while let x = v, !(x is TimelineNSView || x is CanvasOverlay) { v = x.superview }
            guard let v else { out.append("受け口なし"); return }
            let d = FakeDrag(q, w, what)
            _ = v.draggingEntered(d); if v is TimelineNSView { _ = v.draggingUpdated(d) }; await rest(150)
            if a.contains("hold") { return }
            out.append("受け取り \(v.performDragOperation(d))")
        case "pop": aimsPopover = a.contains("on")
        case "wait": await rest(Int(n[0]))
        case "open": editor.open(file: URL(fileURLWithPath: String(line.dropFirst(5))))
        case "import": editor.importMedia([URL(fileURLWithPath: String(line.dropFirst(7)))])
        case "drop": WizardDraft.shared.load([URL(fileURLWithPath: String(line.dropFirst(5)))]); editor.sheet = .wizard(nil)
        case "preview": if let m = editor.project.media.first(where: { $0.name.hasPrefix(a[1]) }) { editor.preview(m) } else { out.append("素材なし") }
        case "seek": editor.playback.seek(Int(n[0]))
        case "state":
            let p = editor.project
            out.append("rev \(editor.revision) play \(editor.playback.isPlaying) at \(editor.playhead)/\(p.duration) sel \(editor.selection.count) trans \(editor.pickedTransition != nil) undo \(editor.undoName ?? "-") toast \(editor.toast ?? "-") key \(NSApp.keyWindow != nil) resp \(type(of: window?.firstResponder))")
            for (i, t) in p.tracks.enumerated() where a.contains("tracks") { out.append("  \(i) \(t.kind) \(t.clips.prefix(9).map { "\($0.start)+\($0.duration)\(editor.selection.contains($0.id) ? "*" : "") \($0.name.prefix(8))" }.joined(separator: " | ")) … \(t.clips.count)") }
        default: out.append("? \(line)")
        }
    }
}

private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: .init("koma-test-drag")), draggingLocation: CGPoint
    weak var draggingDestinationWindow: NSWindow?
    init(_ p: CGPoint, _ w: NSWindow, _ what: String) {
        draggingLocation = p; draggingDestinationWindow = w
        draggingPasteboard.clearContents()
        if what.hasPrefix("/") { draggingPasteboard.writeObjects([URL(fileURLWithPath: what) as NSURL]) } else { draggingPasteboard.setString(what, forType: .string) }
    }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: CGPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to: CGPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
#endif
