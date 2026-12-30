import SwiftUI
import KomaCore

struct KeyboardTool:View {
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var map = TimelineKeymap.standard
    @State private var key = "a"
    @State private var modifier = ""
    @State private var query = ""
    @State private var section = ""
    @State private var loaded = false
    @State private var job = ToolTask()
    private var token:String { modifier+key }
    private let commands = TimelineCommand.all
    private var assigned:TimelineCommand? { commands.first { $0.id == map.assignments[token] } }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:9) {
                Menu("配列の例") {
                    ForEach(TimelineKeymap.Preset.allCases,id:\.self) { preset in
                        Button(preset.rawValue) { map = preset.map }
                    }
                }.fixedSize()
                Button("開く…") { load() }.buttonStyle(QuietButton())
                Button("保存…") { save() }.buttonStyle(QuietButton())
                Spacer()
                Button("編集を戻す") { map = editor.keymap }.buttonStyle(QuietButton()).disabled(map == editor.keymap)
                Button("この Mac で使う") { commit() }.buttonStyle(MarkButton()).disabled(map == editor.keymap)
            }
            HStack {
                Picker("修飾キー",selection:$modifier) {
                    ForEach(TimelineKeymap.modifiers,id:\.self) { s in Text(s.isEmpty ? "なし":s).tag(s) }
                }.pickerStyle(.segmented).frame(width:280)
                Spacer()
                Text(TimelineKeymap.pretty(token)).foregroundStyle(Ink.mark).fontWeight(.bold)
                Text(assigned?.label ?? "未設定").lineLimit(1)
                Button("外す") { map.assignments[token] = nil }.buttonStyle(QuietButton()).disabled(assigned == nil)
            }
            VStack(spacing:5) {
                ForEach(TimelineKeymap.rows.indices,id:\.self) { i in
                    HStack(spacing:5) {
                        ForEach(TimelineKeymap.rows[i],id:\.self) { k in keyCap(k) }
                    }.padding(.horizontal,CGFloat(i < 2 ? 0:i == 2 ? 22:43))
                }
            }
            HStack {
                TextField("キーに割り当てる操作を検索",text:$query)
                Picker("絞り込み",selection:$section) {
                    Text("全ての操作").tag("")
                    ForEach(TimelineCommand.sections,id:\.self) { s in Text(s).tag(s) }
                }.labelsHidden().frame(width:153)
            }
            let rows = commands.filter { a in
                (section.isEmpty || section == a.section) && (query.isEmpty || (a.label+a.section+a.id).localizedCaseInsensitiveContains(query))
            }
            ScrollView {
                LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:4) {
                    ForEach(rows) { action in assign(action) }
                }
            }.frame(minHeight:48)
            ToolHint("上でキーを選び、下で操作をクリックします。タイムラインの操作に使います。文字入力中、素材の下見、録音中は専用の操作を優先します。⌘ と Control、Esc はシステムとメニュー用に残します。")
            ToolStatus(job)
        }
        .onAppear { if !loaded { map = editor.keymap;loaded = true } }
        .onChange(of:map) { draft.label = "キー割り当て";draft.dirty = map != editor.keymap }
    }
    private func keyCap(_ k:String) -> some View {
        let id = modifier+k
        let command = commands.first { $0.id == map.assignments[id] }
        return Button { key = k } label:{
            VStack(spacing:2) {
                Text(TimelineKeymap.pretty(k)).font(.system(size:12,weight:.bold)).foregroundStyle(key == k ? Ink.onMark:Ink.text)
                Text(command?.label ?? " ").font(.system(size:9)).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(key == k ? Ink.onMark:Ink.dim)
            }.padding(.horizontal,3).frame(maxWidth:.infinity).frame(height:36)
                .background(key == k ? Ink.mark:command == nil ? Ink.panel:Ink.raised,in:RoundedRectangle(cornerRadius:5))
        }.buttonStyle(.plain).help(TimelineKeymap.pretty(id)+" "+(command?.label ?? "未設定"))
    }
    private func assign(_ command:TimelineCommand) -> some View {
        let shortcuts = map.assignments.filter { $0.value == command.id }.keys.sorted().map(TimelineKeymap.pretty)
        return Button { map.assignments[token] = command.id } label:{
            HStack(spacing:7) {
                Text(command.section).font(.caption).foregroundStyle(Ink.dim)
                Text(command.label).font(.system(size:12))
                Spacer(minLength:3)
                Text(shortcuts.joined(separator:"  ")).font(.caption.monospacedDigit()).foregroundStyle(Ink.mark)
            }.lineLimit(1).padding(.horizontal,9).frame(height:28).background(assigned == command ? Ink.mark.opacity(0.15):Ink.panel,in:RoundedRectangle(cornerRadius:5))
        }.buttonStyle(.plain).help(TimelineKeymap.pretty(token)+" に「"+command.label+"」を割り当てる")
    }
    private func commit() {
        job.perform {
            let data = try map.encoded()
            if ProcessInfo.processInfo.environment["KOMA_DRIVE"] == nil { UserDefaults.standard.set(data,forKey:"timeline.keys.v1") }
            editor.keymap = map;draft.dirty = false
            return "編集画面で使えるようになりました。"
        }
    }
    private func save() {
        job.perform { try ToolFile.save(map.encoded(),"Koma キー配列","komakeys") ?? "" }
    }
    private func load() {
        job.perform {
            guard let u = ToolFile.choose(["komakeys"]) else { return "" }
            guard (try u.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) < 100000 else { throw StudioError("ファイルが大きすぎます。") }
            map = try TimelineKeymap.parse(Data(contentsOf:u))
            return "配列を確認して「この Mac で使う」を押してください。"
        }
    }
}
