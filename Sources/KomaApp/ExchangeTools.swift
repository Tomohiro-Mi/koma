import KomaCore
import KomaRender
import SwiftUI
import AppKit

struct HandoffTool: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var format: EditDocument.Format = .fcpxml
    @State private var candidate: EditDocument?
    @State private var fps: FrameRate = 30
    @State private var folder: URL?
    @State private var busy = false
    @State private var top = ""
    @State private var failure = ""
    @State private var task: Task<Void,Never>?
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                if editor.isOpen {
                    let doc = EditDocument(editor.project,format:format)
                    ToolBlock("他の編集ソフトへ渡す") {
                        HStack {
                            Picker("形式",selection:$format) { ForEach(EditDocument.Format.allCases) { f in Text(f.label).tag(f) } }
                                .labelsHidden().pickerStyle(.segmented)
                            Button("保存…") { save(doc) }.buttonStyle(MarkButton()).disabled(doc.events.isEmpty)
                        }
                        Text("\(doc.events.count) カット   /   素材 \(doc.paths.count) 件   /   \(doc.fps) fps").monospacedDigit()
                        ToolHint(doc.notices.joined(separator:"\n"))
                        ToolHint("交換ファイルには元の素材の場所が入ります。持ち出すときは「素材ごとコピー…」した作品から作成してください。")
                        if !top.isEmpty { Text(top).foregroundStyle(Ink.mark).font(.caption) }
                    }
                }
                ToolBlock("読み込んで別の作品にする") {
                    HStack {
                        Button("編集データを選ぶ…") { pick() }.buttonStyle(QuietButton())
                        Spacer()
                        Picker("EDL の fps", selection:$fps) {
                            ForEach(FrameRate.choices,id:\.self) { Text($0.description).tag($0) }
                        }.frame(width:148).onChange(of:fps) { candidate = nil }
                    }
                    if let d = candidate {
                        Text("「\(d.title)」  \(d.events.count) カット・\(d.fps) fps・\(d.paths.count) 素材").lineLimit(2)
                        ToolHint(d.notices.joined(separator:"\n"))
                        HStack {
                            Button("素材の場所を指定…") { if let u = editor.askForFolder(startingAt:editor.newFolder) { folder = u } }.buttonStyle(QuietButton())
                            Text(folder?.lastPathComponent ?? "ファイル内の参照を使用").foregroundStyle(Ink.dim).lineLimit(1)
                            if folder != nil { Button("解除") { folder = nil }.buttonStyle(.plain) }
                        }
                        ToolHint("信頼できるファイルを選び、参照先を確認してください。")
                        DisclosureGroup("素材の参照先") {
                            ForEach(d.paths.prefix(100),id:\.self) { path in Text(path).font(.caption).textSelection(.enabled) }
                            if d.paths.count > 100 { ToolHint("先頭の 100 件を表示") }
                        }
                        Button("新しい作品を作る…") { open(d) }.buttonStyle(MarkButton())
                    } else { ToolHint("FCPXML、OTIO、EDL に記録された素材の参照とカット位置を読み込みます。EDL の場合は先に fps を選んでください。") }
                }
            }.disabled(busy)
        }
        if busy { HStack { ProgressView().controlSize(.small); Text("素材を確認中…"); Button("中止") { task?.cancel() }.buttonStyle(QuietButton()) } }
        ToolHint(failure,warning:true)
            .onDisappear { task?.cancel() }
    }
    private func save(_ doc:EditDocument) {
        failure = ""; top = ""
        do { top = try ToolFile.save(doc.encoded(format),doc.title,format.rawValue) ?? "" }
        catch { failure = error.localizedDescription }
    }
    private func pick() {
        guard let url = ToolFile.choose(["fcpxml","fcpxmld","otio","edl"]) else { return }
        candidate = nil; folder = nil; failure = ""
        do { candidate = try ExchangeFiles.load(url,fps:fps) } catch { failure = error.localizedDescription }
    }
    private func open(_ doc:EditDocument) {
        guard let dest = editor.askForFolder(startingAt:editor.newFolder) else { return }
        busy = true; failure = ""
        task = Task {
            defer { busy = false; task = nil }
            do {
                let p = try await ExchangeFiles.conform(doc,relink:folder)
                try Task.checkCancellation()
                guard editor.saveNow() else { failure = "現在の作品を保存できません。保存先を確認してください。"; return }
                dismiss()
                Task { @MainActor in
                    await Task.yield()
                    editor.open(p,destination:dest)
                }
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
    }
}

struct MarkerTool: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var tc = ""
    @State private var name = ""
    @State private var status = ""
    @State private var failure = ""
    @State private var chapter = true
    @State private var extract = false
    private var at: Int? { Timecode.parse(tc,fps:editor.project.fps) }
    var body: some View {
        ToolBlock("指定した位置へ移動・追加") {
            HStack {
                TextField("00:00:00:00",text:$tc).monospacedDigit().frame(width:116)
                Button("移動") { if let at { go(at) } }.buttonStyle(QuietButton()).disabled(at == nil || (at ?? 0) >= editor.project.duration)
                TextField("名前",text:$name)
                Toggle("章",isOn:$chapter)
                Button("追加") {
                    guard let at else { return }
                    editor.edit("マーカーを追加") {
                        $0.markers.append(Marker(frame:at,kind:chapter ? .chapter : .note,name:name)); $0.markers.sort { $0.frame < $1.frame }
                    }
                    name = ""
                }.buttonStyle(MarkButton()).disabled(at == nil || (at ?? 0) >= editor.project.duration)
            }
            ToolHint("時・分・秒・フレーム、またはフレーム番号を入力します。30 / 60 fps では末尾をセミコロンで区切るとドロップフレームの番号として読みます。")
        }
        HStack {
            Text("マーカー \(editor.project.markers.count) 件").fontWeight(.medium)
            Spacer()
            Button("字幕から章を作る…") { extract = true }.buttonStyle(QuietButton())
                .popover(isPresented:$extract) { NotesFromDialogue().environment(editor) }
            Button("CSV・章を読み込む…") { run { try load() } }.buttonStyle(QuietButton())
            Button("CSV を保存…") { run { try save(false) } }.buttonStyle(QuietButton()).disabled(editor.project.markers.isEmpty)
            Button("章を保存…") { run { try save(true) } }.buttonStyle(QuietButton()).disabled(!editor.project.markers.contains { $0.kind == .chapter })
        }
        ScrollView {
            LazyVStack(spacing:0) {
                ForEach(editor.project.markers) { m in
                    HStack {
                        Button(Timecode.smpte(m.frame,fps:editor.project.fps)) { go(m.frame) }.buttonStyle(QuietButton()).monospacedDigit()
                        Text(m.kind == .chapter ? "章" : m.kind == .beat ? "拍" : "メモ").foregroundStyle(Ink.dim).frame(width:45)
                        Text(m.name).lineLimit(1)
                        Spacer()
                        IconButton(symbol:"pencil",name:"この位置と名前を使う") { tc = Timecode.smpte(m.frame,fps:editor.project.fps); name = m.name; chapter = m.kind == .chapter }
                        IconButton(symbol:"minus.circle",name:"マーカーを外す") { editor.edit("マーカーを外す") { $0.markers.removeAll { $0.id == m.id } } }
                    }.frame(height:34)
                    Divider()
                }
            }
        }
        ToolHint(status)
        ToolHint(failure,warning:true)
            .onAppear { tc = Timecode.smpte(editor.playhead,fps:editor.project.fps) }
    }
    func go(_ v:Int) { editor.playback.seek(v); dismiss() }
    func run(_ block:() throws -> Void) {
        status = ""; failure = ""
        do { try block() } catch { failure = error.localizedDescription }
    }
    func load() throws {
        guard let url = ToolFile.choose(["csv","txt"]) else { return }
        let rows = try MarkerList.parse(String(contentsOf:url,encoding:.utf8),fps:editor.project.fps)
        editor.edit("マーカーを読み込む") { $0.markers += rows; $0.markers.sort { $0.frame < $1.frame } }
        status = "\(rows.count) 件を追加しました。"
    }
    func save(_ chapters:Bool) throws {
        status = try ToolFile.save(Data(MarkerList.text(editor.project,chapters:chapters).utf8),editor.project.name + (chapters ? " 章" : " マーカー"),chapters ? "txt" : "csv") ?? ""
    }
}
