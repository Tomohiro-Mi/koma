import SwiftUI
import KomaCore
import KomaRender

/// 撮影時の色空間を素材ごとに決め、編集から納品まで 1 つの基準でつなぐ
struct FlowTool:View {
    @Environment(Editor.self) private var editor
    @State private var version = ColorFlow.Version.aces20
    @State private var sources = [UUID:String]()
    @State private var guesses = [UUID:String]()
    @State private var job = ToolTask()
    private var p:Project { editor.project }
    private var videos:[MediaItem] { p.media.filter { $0.kind != .audio } }
    private var current:ColorFlow { p.colorFlow ?? ColorFlow() }
    private var changed:Bool { sources != current.sources || version != current.version }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            ToolBlock("作品の基準") {
                HStack {
                    Picker("ACES",selection:$version) { ForEach(ColorFlow.Version.allCases,id:\.self) { Text($0.label).tag($0) } }.pickerStyle(.segmented).frame(width:210)
                    Spacer()
                    if p.colorFlow?.sources.isEmpty == false {
                        Toggle("使う",isOn:Binding(get:{ current.enabled },set:{ v in editor.edit("作品の色管理") { $0.colorFlow?.enabled = v } })).toggleStyle(.switch).controlSize(.small)
                    }
                    Button(changed || sources.isEmpty ? "この設定を使う" : "設定済み") { apply() }.buttonStyle(MarkButton()).disabled(!changed || job.working)
                }
                ToolHint("Log や RAW の素材に撮影時の色空間を選ぶと、ACEScct にそろえてから色を整えます。書き出すときは、同じ編集から SDR、P3、HDR をそれぞれ作れます。何も選ばない素材は、これまでと同じ色のままです。")
            }
            HStack {
                Text("素材").fontWeight(.semibold)
                Spacer()
                Button("記録から候補を探す") { find() }.buttonStyle(QuietButton())
                Menu("まとめて選ぶ") { choices { v in for m in videos { sources[m.id] = v } } }.fixedSize()
            }.disabled(job.working)
            ScrollView {
                LazyVStack(spacing:5) {
                    ForEach(videos) { m in
                        HStack(spacing:10) {
                            MediaThumb(item:m,time:m.duration*0.3).frame(width:72,height:40).clipShape(RoundedRectangle(cornerRadius:4))
                            VStack(alignment:.leading,spacing:2) {
                                Text(m.name).lineLimit(1).truncationMode(.middle)
                                if let g = guesses[m.id],sources[m.id] != g { Text("候補　\(g)").font(.caption).foregroundStyle(Ink.mark) }
                            }
                            Spacer()
                            Menu(sources[m.id] ?? "そのまま") { choices { sources[m.id] = $0 } }.fixedSize()
                        }.padding(7).background(Ink.panel,in:RoundedRectangle(cornerRadius:7))
                    }
                    if videos.isEmpty { ToolHint("映像の素材がありません。") }
                }
            }.disabled(job.working)
            ToolStatus(job)
        }.onAppear { version = current.version;sources = current.sources }
    }
    @ViewBuilder private func choices(_ set:@escaping (String?)->Void) -> some View {
        Button("そのまま（変換しない）") { set(nil) }
        Divider()
        ForEach(ColorFlow.cameras,id:\.self) { c in Button(c) { set(c) } }
    }
    private func find() {
        guesses = Dictionary(uniqueKeysWithValues:videos.compactMap { m in ColorFlow.guess(m).map { (m.id,$0) } })
        for (id,g) in guesses where sources[id] == nil { sources[id] = g }
        job.status = guesses.isEmpty ? "名前や撮影記録から分かる素材はありませんでした。カメラの設定を確かめて選んでください。" : "\(guesses.count) 本に候補を入れました。撮影の設定と合っているか確かめてください。"
    }
    private func apply() {
        var flow = current
        flow.version = version;flow.enabled = true;flow.sources = sources.filter { id,_ in p.media(id) != nil }
        if flow.sources.isEmpty { editor.edit("作品の色管理") { $0.colorFlow = nil };sources = [:];return }
        let state = job
        job.run("色の表を作っています") { _ in
            let made = try await flow.prepared { t in Task { @MainActor in if state.working { state.status = t } } }
            try Task.checkCancellation()
            editor.edit("作品の色管理") { $0.colorFlow = made }
            sources = made.sources
            return "\(made.sources.count) 本の素材を \(made.version.label) でつなぎました。"
        }
    }
}
