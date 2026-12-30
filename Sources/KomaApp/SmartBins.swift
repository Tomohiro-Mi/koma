import SwiftUI
import KomaCore

extension LogLabel {
    var swatch: Color {
        switch self {
        case .none: .clear
        case .red: Ink.warn
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .gray: .gray
        }
    }
}
struct SmartBins: View {
    @Binding var query: MediaQuery
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var issue = ""
    private var bins: [String] { Set(editor.project.media.compactMap(\.bin)).sorted() }
    private var saved: [MediaQuery] { editor.project.smartBins ?? [] }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("検索条件").font(.headline)
                Spacer()
                Button("リセット") { query = MediaQuery() }.buttonStyle(QuietButton())
                Button("完了") { dismiss() }.buttonStyle(MarkButton())
            }
            HStack {
                TextField("名前・メモ・キーワード・区間名",text:$query.query)
                Picker("語句",selection:$query.anyWord) {
                    Text("すべて").tag(false); Text("いずれか").tag(true)
                }.frame(width:132)
            }
            HStack {
                Picker("種類",selection:$query.kind) {
                    Text("すべて").tag(nil as MediaKind?)
                    Text("動画").tag(MediaKind.video); Text("写真").tag(MediaKind.photo); Text("音声").tag(MediaKind.audio)
                }
                Picker("分類",selection:$query.bin) {
                    Text("全分類").tag("")
                    ForEach(bins,id:\.self) { Text($0) }
                }
            }
            HStack {
                Picker("採否",selection:$query.status) {
                    Text("すべて").tag(nil as TakeRating?)
                    ForEach(TakeRating.allCases) { Text($0.title).tag($0) }
                }
                Picker("色",selection:$query.color) {
                    Text("すべて").tag(nil as LogLabel?)
                    ForEach(LogLabel.allCases) { Text($0.title).tag($0) }
                }
            }
            HStack {
                Picker("評価",selection:$query.minStars) {
                    Text("すべて").tag(0)
                    ForEach(1...5,id:\.self) { Text("★ \($0) 以上").tag($0) }
                }
                Picker("使用",selection:$query.used) {
                    Text("すべて").tag(nil as Bool?)
                    Text("使用済み").tag(true); Text("未使用").tag(false)
                }
            }
            HStack {
                Text("カメラ"); TextField("すべて",text:$query.camera)
                Text("幅"); TextField("幅",value:$query.minWidth,format:.number).frame(width:54)
                Text("px 以上")
                TextField("秒",value:$query.minDuration,format:.number).frame(width:48); Text("秒以上")
            }
            HStack {
                date("開始日",$query.from,end:false); Spacer(); date("終了日",$query.through,end:true)
            }
            HStack {
                Toggle("お気に入り",isOn:$query.favoriteOnly)
                Toggle("縦長",isOn:$query.vertical)
                Toggle("区間メモあり",isOn:$query.hasRanges)
            }
            Divider()
            HStack {
                TextField("スマート分類の名前",text:$query.name)
                let old = saved.first { $0.name.localizedCaseInsensitiveCompare(query.name.trimmingCharacters(in:.whitespacesAndNewlines)) == .orderedSame }
                if let old {
                    Button("分類を削除") {
                        editor.edit("スマート分類の削除") { $0.smartBins?.removeAll { $0.id == old.id } }
                        query = MediaQuery(); dismiss()
                    }.buttonStyle(QuietButton())
                }
                Button(old == nil ? "条件を保存" : "条件を更新") {
                    do {
                        try editor.apply("スマート分類") { try $0.remember(query) }
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(QuietButton()).disabled(query.name.isEmpty)
            }
            ToolHint(issue.isEmpty ? "保存すると、素材棚の「分類」からも開けます。" : issue,warning:!issue.isEmpty)
        }.frame(width:414).padding(16).foregroundStyle(Ink.text).background(Ink.panel)
    }
    private func date(_ title: String, _ value: Binding<Date?>, end: Bool) -> some View {
        let d = Binding<Date>(get:{ value.wrappedValue ?? Date() },set:{ v in
            let day = Calendar.current.startOfDay(for:v)
            value.wrappedValue = end ? (Calendar.current.date(byAdding:.day,value:1,to:day) ?? v).addingTimeInterval(-0.001) : day
        })
        return HStack {
            Toggle(title,isOn:Binding(get:{ value.wrappedValue != nil },set:{ if $0 { d.wrappedValue = Date() } else { value.wrappedValue = nil } }))
            DatePicker(title,selection:d,displayedComponents:.date).labelsHidden().disabled(value.wrappedValue == nil)
        }
    }
}
