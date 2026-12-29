import AppKit
import KomaCore
import KomaRender
import SwiftUI

@main struct KomaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    // 編集内容は自動保存しているので、異常終了のあとに「窓を開き直しますか」と聞かせない
    init() { UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true, "NSQuitAlwaysKeepsWindows": false]) }
    var body: some Scene {
        Window("Koma", id: "main") {
            RootView().environment(delegate.editor).frame(minWidth: 1080, minHeight: 680).preferredColorScheme(.dark).tint(Ink.mark)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .commands { KomaCommands(editor: delegate.editor) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var editor = Editor()
    private var keys: Any?
    private var opening: [URL] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular); NSApp.appearance = NSAppearance(named: .darkAqua); NSApp.activate()
        NSWindow.allowsAutomaticWindowTabbing = false
        // シェーダーの準備は裏で済ませ、最初の操作を待たせない
        DispatchQueue.global(qos: .userInitiated).async { FrameRenderer.warmUp() }
        MainActor.assumeIsolated {
            #if DEBUG
            TestDriver.start(editor)
            #endif
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in MainActor.assumeIsolated { self?.key(e) ?? false } ? nil : e }
        }
    }
    func application(_ application: NSApplication, open urls: [URL]) { MainActor.assumeIsolated { if let u = urls.first(where: { $0.pathExtension == "koma" }) { editor.open(file: u) } else if editor.isOpen { editor.importMedia(urls) } else { WizardDraft.shared.load(urls); editor.sheet = .wizard(nil) } } }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { editor.saveNow() } }

    /// 文字を打っているとき以外に効く、1キーの操作
    @MainActor private func key(_ e: NSEvent) -> Bool {
        guard editor.isOpen, editor.sheet == nil, NSApp.keyWindow?.attachedSheet == nil, NSApp.keyWindow === NSApp.mainWindow, !(NSApp.keyWindow?.firstResponder is NSText) else { return false }
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if editor.narrator.isBusy {
            // 録音中は、終えるかやめるかだけを受け付ける
            guard flags.isEmpty else { return false }
            if e.keyCode == 53 { editor.narrator.cancel(editor) } else if e.keyCode == 49, editor.narrator.phase == .recording { Task { await editor.narrator.stop(editor) } }
            return true
        }
        if editor.source == nil, flags.subtracting(.shift) == .option, e.keyCode == 123 || e.keyCode == 124, let c = editor.single {
            let d = (e.keyCode == 123 ? -1.0 : 1) * (flags.contains(.shift) ? 10 : 1) / Double(editor.project.fps)
            editor.edit("使う場面", merging: true) { $0.slip(c.id, by: d) }; return true
        }
        guard flags.isDisjoint(with: [.command, .control, .option]) else { return false }
        if editor.source != nil, editor.sourceKey(e, shift: flags.contains(.shift)) { return true }
        let shift = flags.contains(.shift), play = editor.playback, step = shift ? 10 : 1
        switch e.keyCode {
        case 49: play.toggle()                                                  // スペース
        case 51, 117: editor.deleteSelection(ripple: shift)                      // Delete
        case 123: play.pause(); play.seek(play.frame - step)                    // ←
        case 124: play.pause(); play.seek(play.frame + step)                    // →
        case 125: editor.jumpCut(1)                                             // ↓
        case 126: editor.jumpCut(-1)                                            // ↑
        case 115: play.seek(0)                                                  // Home
        case 119: play.seek(max(0, editor.project.duration - 1))                // End
        case 53: // Esc
            if editor.isPickingColor { editor.isPickingColor = false } else { editor.selection = []; editor.pickedTransition = nil }
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "b": editor.split(all: shift)
            case "q": editor.trimToPlayhead(.leading)
            case "w": editor.trimToPlayhead(.trailing)
            case "m": editor.toggleMarker()
            case "n": editor.isSnapping.toggle()
            case "k": play.pause()
            case "l": play.play()
            case "j": play.pause(); play.seek(play.frame - editor.project.fps)
            case ",": editor.nudge(-step)
            case ".": editor.nudge(step)
            case "z" where shift: NotificationCenter.default.post(name: .fitTimeline, object: nil)
            default: return false
            }
        }
        return true
    }
}

struct RootView: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        @Bindable var editor = editor
        ZStack {
            Group { if editor.isOpen { EditorView() } else { HomeView() } }.ignoresSafeArea(.container, edges: .top)
            if let b = editor.busy {
                Color.black.opacity(0.35)
                VStack(alignment: .leading, spacing: 10) {
                    Text(b.text).font(.system(size: 13)).monospacedDigit()
                    if let v = b.progress { ProgressView(value: v).tint(Ink.mark) } else { ProgressView().progressViewStyle(.linear).tint(Ink.mark) }
                }.padding(18).frame(width: 320).background(Ink.raised, in: RoundedRectangle(cornerRadius: 8)).foregroundStyle(Ink.text)
            }
            if !editor.isOpen, let t = editor.toast { VStack { Spacer(); ToastView(text: t).padding(.bottom, 28) } }
        }
        .sheet(item: $editor.sheet) { s in
            Group {
                switch s {
                case .export: ExportView()
                case .wizard(let id): WizardView(start: id, editor: editor)
                case .missing: MissingView()
                case .versions: VersionsView()
                }
            }.environment(editor).preferredColorScheme(.dark).tint(Ink.mark)
        }
        .navigationTitle(editor.isOpen ? editor.project.name : "Koma")
    }
}

struct ToastView: View {
    let text: String
    @Environment(Editor.self) private var editor
    var body: some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(Ink.text).padding(.horizontal, 14).padding(.vertical, 9).background(Ink.raised, in: RoundedRectangle(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Ink.line))
            .frame(maxWidth: 520).onTapGesture { editor.toast = nil }.accessibilityAddTraits(.isStaticText)
            .task(id: text) { try? await Task.sleep(for: .seconds(max(3, Double(text.count) * 0.12))); if !Task.isCancelled, editor.toast == text { editor.toast = nil } }
    }
}

struct KomaCommands: Commands {
    let editor: Editor
    /// 文字を打っている間は、文字のほうの操作にする
    private func text(_ selector: Selector, else action: () -> Void) { if NSApp.keyWindow?.firstResponder is NSText { NSApp.sendAction(selector, to: nil, from: nil) } else if editor.isOpen { action() } }
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新しい動画") { editor.closeProject() }.keyboardShortcut("n")
            Button("開く…") { let p = NSOpenPanel(); p.allowedContentTypes = [.init(filenameExtension: "koma") ?? .data]; p.directoryURL = Editor.folder; if let u = p.ask() { editor.open(file: u) } }.keyboardShortcut("o")
            Button("素材を読み込む…") { editor.pickFiles { editor.importMedia($0) } }.keyboardShortcut("i").disabled(!editor.isOpen)
        }
        CommandGroup(replacing: .saveItem) {
            Button("保存") { editor.saveNow(); editor.keepVersion(force: true); editor.toast = "保存しました" }.keyboardShortcut("s").disabled(!editor.isOpen)
            Button("別のファイルに保存…") { editor.saveCopy() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!editor.isOpen)
            Button("前の状態に戻す…") { if editor.isOpen, !editor.narrator.isBusy { editor.saveNow(); editor.sheet = .versions } }
            Button("書き出す…") { editor.playback.pause(); editor.sheet = .export }.keyboardShortcut("e").disabled(!editor.isOpen || editor.project.duration == 0)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(editor.undoName.map { "「\($0)」を取り消す" } ?? "取り消す") { text(Selector(("undo:"))) { editor.undo() } }.keyboardShortcut("z")
            Button(editor.redoName.map { "「\($0)」をやり直す" } ?? "やり直す") { text(Selector(("redo:"))) { editor.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .pasteboard) {
            Button("切り取り") { text(#selector(NSText.cut(_:))) { editor.cut() } }.keyboardShortcut("x")
            Button("コピー") { text(#selector(NSText.copy(_:))) { editor.copy() } }.keyboardShortcut("c")
            Button("貼り付け") { text(#selector(NSText.paste(_:))) { editor.paste() } }.keyboardShortcut("v")
            Button("見た目を貼り付け") { editor.pasteStyle() }.keyboardShortcut("v", modifiers: [.command, .shift]).disabled(!editor.isOpen)
            Button("すべて選ぶ") { text(#selector(NSText.selectAll(_:))) { editor.selectAll() } }.keyboardShortcut("a")
            Button("複製") { editor.duplicate() }.keyboardShortcut("d").disabled(!editor.isOpen)
        }
        CommandMenu("クリップ") {
            Button("再生位置で分割") { editor.split() }.keyboardShortcut("b")
            Button("全トラックを分割") { editor.split(all: true) }.keyboardShortcut("b", modifiers: [.command, .shift])
            Button("再生位置のコマで止める") { if editor.isOpen { editor.freeze() } }.keyboardShortcut("f", modifiers: [.command, .shift])
            Button("グループにする") { editor.group(true) }.keyboardShortcut("g")
            Button("グループを解く") { editor.group(false) }.keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("音を切り離す") { editor.detachAudio() }
            Button("音量差をそろえる") { if editor.isOpen { editor.matchLevels(editor.selection) } }
            Button("無音を詰める") { editor.cutSilence() }
            Button("話し声を字幕にする") { editor.transcribe() }
            Button("ナレーションを録る") { if editor.isOpen { editor.narrator.open(editor) } }.keyboardShortcut("r", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            Button("タイムラインを拡大") { NotificationCenter.default.post(name: .zoomTimeline, object: 1.4) }.keyboardShortcut("+")
            Button("タイムラインを縮小") { NotificationCenter.default.post(name: .zoomTimeline, object: 1 / 1.4) }.keyboardShortcut("-")
            Button("全体を表示") { NotificationCenter.default.post(name: .fitTimeline, object: nil) }
        }
    }
}
