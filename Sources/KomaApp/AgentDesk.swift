import KomaCore
import KomaRender
import SwiftUI

/// 開いている作品への、AI エージェントからの操作を受け付ける。入れるまでは何も待ち受けない。
@MainActor @Observable final class AgentDesk {
    struct Entry: Identifiable {
        let id = UUID(), at = Date()
        let text: String, isFailure: Bool
    }
    private(set) var isOn = false
    private(set) var problem = ""
    private(set) var history: [Entry] = []
    @ObservationIgnored private var server: AgentServer?
    @ObservationIgnored private weak var editor: Editor?
    /// 取り消しの一覧で、本人の編集と見分ける印
    static let mark = "AI："

    private static var isTest: Bool { ProcessInfo.processInfo.environment["KOMA_DRIVE"] != nil }
    func restore(_ editor: Editor) {
        guard !Self.isTest, UserDefaults.standard.bool(forKey: "agent.on") else { return }
        start(editor)
    }
    func start(_ editor: Editor) {
        stop(remember: false); self.editor = editor; problem = ""
        do {
            server = try AgentServer { [weak self] r in await self?.answer(r) ?? .init(AgentFailure("not_running", "Koma が終了しています。")) }
            isOn = true
            if !Self.isTest { UserDefaults.standard.set(true, forKey: "agent.on") }
        } catch { problem = error.localizedDescription }
    }
    func stop(remember: Bool = true) {
        server?.stop(); server = nil; isOn = false
        if remember, !Self.isTest { UserDefaults.standard.set(false, forKey: "agent.on") }
    }

    // MARK: 応答

    private func answer(_ r: AgentLink.Request) -> AgentLink.Reply {
        do {
            guard isOn, let editor else { throw AgentFailure("not_running", "受け付けが切れています。") }
            return .init(try JSONSerialization.data(withJSONObject: try perform(r, editor)))
        } catch let e as AgentFailure { note("できませんでした。\(e.message)", failed: true); return .init(e) }
        catch { note("できませんでした。\(error.localizedDescription)", failed: true); return .init(AgentFailure("rejected", error.localizedDescription)) }
    }
    private func note(_ text: String, failed: Bool = false) {
        history.insert(Entry(text: text, isFailure: failed), at: 0)
        if history.count > 50 { history.removeLast() }
    }
    /// 本人が画面で作業している間は割り込まない
    private func ready(_ e: Editor) throws {
        if let why = RemoteDesk.blocked(e) { throw AgentFailure("blocked", why, hint: "本人の操作が終わるまで待つか、画面を閉じてもらってください。読むだけの操作はいつでも使えます。") }
        if e.busy != nil { throw AgentFailure("busy", "Koma が処理中です。\(e.busy?.text ?? "")", hint: "少し待ってから、もう一度試してください。") }
    }
    private func open(_ e: Editor) throws { if !e.isOpen { throw AgentFailure("nothing_open", "Koma で作品が開かれていません。", hint: "koma-cli agent open 作品.koma で開けます。") } }

    private func perform(_ r: AgentLink.Request, _ e: Editor) throws -> [String: Any] {
        switch r.action {
        case .status: return status(e)
        case .project:
            try open(e)
            return ["project": try ProjectFile.encode(e.project).base64EncodedString(), "file": e.url?.path ?? ""]
        case .open:
            guard let path = r.path else { throw AgentFailure("missing_argument", "開くファイルを指定してください。") }
            if e.isOpen { try ready(e) } else if e.busy != nil || e.sheet != nil { throw AgentFailure("blocked", "Koma で開いている画面を閉じると操作できます。") }
            let url = URL(fileURLWithPath: path)
            // 開く前に中身を確かめ、読めないファイルで本人の作品を閉じない
            _ = try ProjectFile.load(url)
            if e.url?.standardizedFileURL != url.standardizedFileURL || !e.isOpen { e.open(file: url) }
            guard e.isOpen, e.url?.standardizedFileURL == url.standardizedFileURL else { throw AgentFailure("rejected", e.toast ?? "開けませんでした。") }
            note("「\(e.project.name)」を開きました")
        case .apply:
            try open(e); if r.isTrial != true { try ready(e) }
            guard let batch = r.batch else { throw AgentFailure("missing_argument", "操作がありません。") }
            let now = e.project.workStamp
            if let want = r.expect, want != now { throw AgentFailure("revision_conflict", "読んだあとに作品が変わっています。", hint: "inspect --live で読み直してから、操作を作り直してください。いまの revision は \(now) です。") }
            let done = try AgentEdit.apply(batch, to: e.project), steps = try JSONSerialization.jsonObject(with: done.steps)
            var out: [String: Any] = ["steps": steps, "changed": done.project != e.project, "duration": done.project.seconds(done.project.duration), "revision": done.project.workStamp]
            if r.isTrial == true { out["dry_run"] = true; return out }
            if done.project != e.project {
                let label = r.label.map { String($0.prefix(40)) } ?? "編集", known = Set(e.project.media.map(\.id)), before = e.revision
                e.edit(Self.mark + label) { $0 = done.project }
                guard e.revision != before else { throw AgentFailure("rejected", e.toast ?? "編集を反映できませんでした。") }
                e.analyzeNew(e.project.media.filter { !known.contains($0.id) })
                note(label); e.toast = "AI エージェントが編集しました（\(label)）。⌘Z で戻せます"
            }
            out["undo"] = e.undoName ?? ""
            return out
        case .undo, .redo:
            try open(e); try ready(e)
            let name = r.action == .undo ? e.undoName : e.redoName
            // 本人の編集を、エージェントが巻き戻さないようにする
            guard let name, name.hasPrefix(Self.mark) else { throw AgentFailure("not_agent_edit", name.map { "直前の操作「\($0)」は、エージェントの編集ではありません。" } ?? "取り消せる編集がありません。") }
            if r.action == .undo { e.undo(); note("取り消し　\(name)") } else { e.redo(); note("やり直し　\(name)") }
        case .seek:
            try open(e); try ready(e)
            e.playback.pause(); e.playback.seek(e.project.frames(r.seconds ?? 0).clamped(to: 0...max(0, e.project.duration - 1)))
        case .play: try open(e); try ready(e); e.playback.play()
        case .pause: try open(e); try ready(e); e.playback.pause()
        case .select:
            try open(e); try ready(e)
            e.selection = Set(try (r.clips ?? []).map { try AgentReport.find($0, in: e.project).id })
        case .save:
            try open(e)
            guard e.saveNow() else { throw AgentFailure("save_failed", e.toast ?? "保存できませんでした。") }
        }
        return status(e)
    }

    private func status(_ e: Editor) -> [String: Any] {
        var out: [String: Any] = ["open": e.isOpen, "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"]
        guard e.isOpen else { return out }
        let p = e.project
        out["name"] = p.name; out["file"] = e.url?.path ?? ""; out["saved"] = !e.hasUnsaved; out["revision"] = p.workStamp
        out["playhead"] = p.seconds(e.playhead); out["playing"] = e.playback.isPlaying; out["duration"] = p.seconds(p.duration)
        out["selection"] = e.selectedClips.map(\.id.uuidString)
        if let r = e.cutRange { out["in_out"] = [p.seconds(r.lowerBound), p.seconds(r.upperBound)] }
        if let why = RemoteDesk.blocked(e) { out["blocked"] = why }
        if let b = e.busy { out["busy"] = b.text }
        if let n = e.undoName { out["undo"] = n }
        return out
    }
}

struct AgentTool: View {
    @Environment(Editor.self) private var editor
    private var desk: AgentDesk { editor.agent }
    private static var command: String {
        let inside = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/koma-cli")
        return FileManager.default.isExecutableFile(atPath: inside.path) ? inside.path : "koma-cli"
    }
    private var prompt: String { "Koma（動画編集アプリ）は次のコマンドで操作できます。最初に使い方を読んでください。\n\"\(Self.command)\" agent guide" }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ToolBlock("AI エージェントから操作する") {
                    HStack {
                        Toggle("開いている作品への操作を受け付ける", isOn: Binding(get: { desk.isOn }, set: { $0 ? desk.start(editor) : desk.stop() })).toggleStyle(.switch).tint(Ink.mark)
                        Spacer()
                        if desk.isOn { Text("受け付けています").foregroundStyle(Ink.mark) }
                    }
                    ToolHint("Claude Code や Codex などが、いま開いている作品を読み、編集できるようになります。編集は 1 回ずつ ⌘Z で戻せます。次に Koma を開いたときも、この設定を使います。")
                    ToolHint(desk.problem, warning: true)
                }
                ToolBlock("エージェントに渡す文") {
                    Text(prompt).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Button("コピー") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(prompt, forType: .string) }.buttonStyle(QuietButton())
                    ToolHint("つながるのは、この Mac で同じ利用者が動かすプログラムだけです。制作ツールの画面を閉じると編集を始められます。")
                }
                if !desk.history.isEmpty {
                    ToolBlock("最近の操作") {
                        ForEach(desk.history.prefix(12)) { h in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(h.at, format: .dateTime.hour().minute().second()).monospacedDigit().foregroundStyle(Ink.dim)
                                Text(h.text).foregroundStyle(h.isFailure ? Ink.warn : Ink.text)
                            }.font(.system(size: 12))
                        }
                    }
                }
            }.padding(18)
        }
    }
}
