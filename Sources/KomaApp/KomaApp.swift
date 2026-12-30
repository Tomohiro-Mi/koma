import AppKit
import KomaCore
import KomaRender
import SwiftUI

@main struct KomaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var menuState: CommandState?
    // 編集内容は自動保存しているので、異常終了のあとに「窓を開き直しますか」と聞かせない
    init() { UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true, "NSQuitAlwaysKeepsWindows": false]) }
    var body: some Scene {
        Window("Koma", id: "main") {
            RootView(menuState: $menuState).environment(delegate.editor).frame(minWidth: 1080, minHeight: 680).preferredColorScheme(.dark).tint(Ink.mark)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .commands { KomaCommands(editor: delegate.editor, state: menuState) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var editor = Editor()
    private var keys: Any?
    private var opening: [URL] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular); NSApp.appearance = NSAppearance(named: .darkAqua); NSApp.activate()
        NSWindow.allowsAutomaticWindowTabbing = false
        CameraRaw.registerExtensions()
        // シェーダーの準備は裏で済ませ、最初の操作を待たせない
        DispatchQueue.global(qos: .userInitiated).async { FrameRenderer.warmUp() }
        MainActor.assumeIsolated {
            #if DEBUG
            TestDriver.start(editor)
            #endif
            editor.remote.restore(editor)
            editor.agent.restore(editor)
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in MainActor.assumeIsolated { self?.key(e) ?? false } ? nil : e }
        }
    }
    func application(_ application: NSApplication, open urls: [URL]) { MainActor.assumeIsolated { if let u = urls.first(where: { $0.pathExtension == "koma" }) { editor.open(file: u) } else if editor.isOpen { editor.importMedia(urls) } else { editor.sheet = .create(urls) } } }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            if editor.capture.busy {
                let prompt = NSAlert()
                prompt.messageText = "録画を保存してから終了してください"
                prompt.informativeText = "停止を押すと録画ファイルを確定します。完了後に終了できます。"
                prompt.addButton(withTitle:"収録に戻る"); prompt.addButton(withTitle:"録画を停止")
                if prompt.runModal() == .alertSecondButtonReturn { editor.capture.stop() }
                return .terminateCancel
            }
            if editor.renders.active {
                guard editor.saveNow() else {
                    editor.toast="未保存の変更があります。先に保存先を確認してください。"
                    return .terminateCancel
                }
                let prompt=NSAlert()
                prompt.messageText="書き出しキューを停止して終了しますか？"
                prompt.informativeText="作成中のジョブは保留になります。次回、納品とキューから作り直せます。"
                prompt.addButton(withTitle:"処理を続ける")
                prompt.addButton(withTitle:"停止して終了")
                guard prompt.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
                Task { @MainActor in
                    await editor.renders.finish()
                    sender.reply(toApplicationShouldTerminate:editor.saveNow())
                }
                return .terminateLater
            }
            guard !editor.saveNow() else { return .terminateNow }
            let alert = NSAlert()
            alert.messageText = "変更を保存できませんでした"
            alert.informativeText = "別の保存先を選んでから終了できます。"
            alert.addButton(withTitle: "保存先を選ぶ…")
            alert.addButton(withTitle: "キャンセル")
            alert.addButton(withTitle: "保存せずに終了")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                editor.chooseSaveDestination()
                return editor.hasUnsaved ? .terminateCancel : .terminateNow
            case .alertThirdButtonReturn: return .terminateNow
            default: return .terminateCancel
            }
        }
    }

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
        guard flags.isDisjoint(with:[.command,.control]) else { return false }
        if editor.source != nil {
            if !flags.contains(.option),editor.sourceKey(e,shift:flags.contains(.shift)) { return true }
            return false
        }
        if e.keyCode == 53 {
            if editor.isPickingColor { editor.isPickingColor = false }
            else if editor.cutRange != nil { editor.clearRange() }
            else { editor.selection = [];editor.pickedTransition = nil }
            return true
        }
        return editor.executeTimelineKey(e)
    }
}

private struct RootView: View {
    @Binding var menuState: CommandState?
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
                    if let task = editor.audioJob { Button("中止") { task.cancel() }.buttonStyle(QuietButton()) }
                }.padding(18).frame(width: 320).background(Ink.raised, in: RoundedRectangle(cornerRadius: 8)).foregroundStyle(Ink.text)
            }
            if !editor.isOpen, let t = editor.toast { VStack { Spacer(); ToastView(text: t).padding(.bottom, 28) } }
        }
        .sheet(item: $editor.sheet) { s in
            Group {
                switch s {
                case .create(let files): NewProjectView(files: files)
                case .tools(let tool): ToolsWindow(tool)
                case .collect: CollectionView(project: editor.project)
                case .variants(let table): VariantView(table, at: editor.playhead)
                case .beat(let id): BeatEditor(editor: editor, id: id)
                case .multicam(let session): MulticamView(editor: editor, session: session)
                case .proxies(let items): PreviewSetup(items: items)
                case .export: ExportView()
                case .delivery: DeliveryView()
                case .wizard(let id): WizardView(start: id, editor: editor)
                case .missing: MissingView()
                case .versions: VersionsView()
                }
            }.environment(editor).preferredColorScheme(.dark).tint(Ink.mark)
        }
        .alert("選んだ範囲を詰めますか？", isPresented: Binding(get: { editor.pendingCut != nil }, set: { if !$0 { editor.pendingCut = nil } }), presenting: editor.pendingCut) { r in
            Button("全トラックを詰める", role: .destructive) { editor.removeTime(r, ripple: true) }
            Button("キャンセル", role: .cancel) {}
        } message: { r in
            Text("映像・音声・字幕とマーカーの \(Timecode.string(frame: r.count, fps: editor.project.fps)) 分を取り除きます。元のファイルは変わりません。⌘Z で戻せます。")
        }
        .navigationTitle(editor.isOpen ? editor.project.name : "Koma")
        .onChange(of: CommandState(editor), initial: true) { _, value in menuState = value }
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

/// ウインドウの編集状態をメニューに渡す。再生フレームだけの変更ではメニューを再構成しない。
private struct CommandState: Equatable {
    let open: Bool, hasContent: Bool, busy: Bool, recording: Bool, source: Bool
    let undo: String?, redo: String?, range: Range<Int>?
    @MainActor init(_ e: Editor) {
        open = e.isOpen; hasContent = e.project.tracks.contains { !$0.clips.isEmpty }
        busy = e.busy != nil || e.sheet != nil; recording = e.narrator.isBusy || e.capture.busy
        source = e.source != nil; undo = e.undoName; redo = e.redoName; range = e.cutRange
    }
}

private struct KomaCommands: Commands {
    let editor: Editor
    let state: CommandState?
    private var canEdit: Bool { state?.open == true && state?.busy == false && state?.recording == false }
    /// 文字を打っている間は、文字のほうの操作にする
    private func text(_ selector: Selector, else action: () -> Void) { if NSApp.keyWindow?.firstResponder is NSText { NSApp.sendAction(selector, to: nil, from: nil) } else if canEdit { action() } }
    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Koma ユーザーガイド") { GuideWindow.shared.show() }.keyboardShortcut("/", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .newItem) {
            Button("新しい動画") { editor.closeProject() }.keyboardShortcut("n").disabled(state?.busy == true || state?.recording == true)
            Button("開く…") { let p = NSOpenPanel(); p.allowedContentTypes = [.init(filenameExtension: "koma") ?? .data]; p.directoryURL = Editor.folder; if let u = p.ask() { editor.open(file: u) } }.keyboardShortcut("o").disabled(state?.busy == true || state?.recording == true)
            Button("他のソフトの編集データを読み込む…") { editor.tools(.handoff) }.disabled(state?.busy == true || state?.recording == true)
            Button("素材を読み込む…") { editor.pickFiles { editor.importMedia($0) } }.keyboardShortcut("i").disabled(!canEdit)
        }
        CommandGroup(replacing: .saveItem) {
            Button("保存") { if editor.saveNow() { editor.keepVersion(force: true); editor.toast = "保存しました" } }.keyboardShortcut("s").disabled(!canEdit)
            Button("自動保存先を変更…") {
                if editor.isOpen { editor.chooseSaveDestination() } else { editor.chooseNewFolder() }
            }.disabled(state?.busy == true || state?.recording == true)
            Button("別のファイルに保存…") { editor.saveCopy() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!canEdit)
            Button("素材ごとコピー…") {
                editor.playback.pause()
                editor.sheet = .collect
            }.disabled(!canEdit)
            Button("前の状態に戻す…") { if editor.isOpen, !editor.narrator.isBusy { editor.saveNow(); editor.sheet = .versions } }.disabled(!canEdit)
            Button("書き出す…") { editor.playback.pause(); editor.sheet = .export }.keyboardShortcut("e").disabled(!canEdit || state?.hasContent != true)
            Button("納品とキュー…") { editor.renders.chooseList=true;editor.tools(.queue) }.keyboardShortcut("e",modifiers:[.command,.option])
            Button("まとめて書き出す…") { editor.playback.pause(); editor.sheet = .delivery }.keyboardShortcut("e", modifiers: [.command, .shift]).disabled(!canEdit || state?.hasContent != true)
            Button("表から差し替え版を作る…") {
                editor.playback.pause()
                editor.sheet = .variants(VariantTable(editor.project, highlighted: editor.selection))
            }.disabled(!canEdit || state?.hasContent != true)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(state?.undo.map { "「\($0)」を取り消す" } ?? "取り消す") { text(Selector(("undo:"))) { editor.undo() } }.keyboardShortcut("z")
            Button(state?.redo.map { "「\($0)」をやり直す" } ?? "やり直す") { text(Selector(("redo:"))) { editor.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .pasteboard) {
            Button("切り取り") { text(#selector(NSText.cut(_:))) { editor.cut() } }.keyboardShortcut("x")
            Button("コピー") { text(#selector(NSText.copy(_:))) { editor.copy() } }.keyboardShortcut("c")
            Button("貼り付け") { text(#selector(NSText.paste(_:))) { editor.paste() } }.keyboardShortcut("v")
            Button("属性を選んで貼り付け…") { editor.tools(.attributes) }.keyboardShortcut("v",modifiers:[.command,.option]).disabled(!canEdit)
            Button("見た目を貼り付け") { editor.pasteStyle() }.keyboardShortcut("v", modifiers: [.command, .shift]).disabled(!canEdit)
            Button("すべて選ぶ") { text(#selector(NSText.selectAll(_:))) { editor.selectAll() } }.keyboardShortcut("a")
            Button("複製") { editor.duplicate() }.keyboardShortcut("d").disabled(!canEdit)
        }
        CommandMenu("制作ツール") {
            Button("機能を検索…") { editor.tools() }.keyboardShortcut("k").disabled(!canEdit)
            Divider()
            ForEach(EditTool.Area.allCases,id:\.self) { category in
                if EditTool.allCases.contains(where:{ $0.info.area == category }) {
                    Menu(category.rawValue) {
                        ForEach(EditTool.allCases.filter { $0.info.area == category }) { tool in
                            Button(tool.info.title + "…") { editor.tools(tool) }
                        }
                    }.disabled(!canEdit)
                }
            }
        }
        CommandMenu("タイムライン") {
            Button("シーケンスと複合クリップ…") { editor.tools(.sequence) }.keyboardShortcut("g",modifiers:[.command,.option]).disabled(!canEdit)
            Button("元のフレームを表示") { editor.matchFrame() }.keyboardShortcut("f",modifiers:[.command,.option]).disabled(!canEdit)
            Button("キー割り当て…") { editor.tools(.keyboard) }.disabled(!canEdit)
            Button("複数点トリム…") { editor.tools(.trim) }.keyboardShortcut("t",modifiers:[.command,.option]).disabled(!canEdit)
            Button("カットとテイク…") { editor.tools(.precision) }.disabled(!canEdit)
            Button("台本・一覧を検索") { editor.showIndex() }.keyboardShortcut("f").disabled(!canEdit)
            Divider()
            CutCommands(editor: editor).disabled(!canEdit || state?.source == true || state?.hasContent != true)
        }
        CommandMenu("再生") {
            Button("カラースコープを表示") { editor.openScopes() }.disabled(!canEdit || state?.hasContent != true || state?.source == true)
            Divider()
            Button("軽量ファイルを作る…") { editor.offerProxies(editor.project.media) }.disabled(!canEdit)
            Button("軽量ファイルの場所を開く") {
                NSWorkspace.shared.open(CacheFolder.folder("previews-v1"))
            }
        }
        CommandMenu("音声") {
            Button("ビートを作る…") { editor.openBeat() }.keyboardShortcut("b", modifiers: [.command, .option]).disabled(!canEdit)
            Button("ミキサーを開く") { editor.openMixer() }.keyboardShortcut("m", modifiers: [.command, .shift]).disabled(!canEdit)
            Button("音量を測定") { editor.openMixer(); editor.runAudio() }.disabled(!canEdit)
            Button("役割別に WAV を書き出す…") { editor.chooseStems() }.disabled(!canEdit)
        }
        CommandMenu("クリップ") {
            Group {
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
            }.disabled(!canEdit)
        }
        CommandGroup(after: .toolbar) {
            Button("タイムラインを拡大") { NotificationCenter.default.post(name: .zoomTimeline, object: 1.4) }.keyboardShortcut("+")
            Button("タイムラインを縮小") { NotificationCenter.default.post(name: .zoomTimeline, object: 1 / 1.4) }.keyboardShortcut("-")
            Button("全体を表示") { NotificationCenter.default.post(name: .fitTimeline, object: nil) }
        }
    }
}
