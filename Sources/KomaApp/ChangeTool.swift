import SwiftUI
import KomaCore
import KomaRender

/// 音響や VFX に渡したあとの直しを、前の版と比べて一覧にする
struct ChangeTool:View {
    @Environment(Editor.self) private var editor
    @State private var entries:[VersionStore.Entry] = []
    @State private var before:(name:String,project:Project)?
    @State private var list:ChangeList?
    @State private var feet = false
    @State private var all = false
    @State private var job = ToolTask()
    private var p:Project { editor.project }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            ToolBlock("比べる相手") {
                HStack {
                    Menu(before?.name ?? "前の版を選ぶ") {
                        if p.sequences.count > 1 {
                            Section("この作品のシーケンス") {
                                ForEach(p.sequences.filter { $0.id != p.activeSequence.id }) { s in
                                    Button(s.name) { job.perform { var q = p;try q.switchSequence(s.id);return try compare(s.name,q) } }
                                }
                            }
                        }
                        Section("自動で残した前の状態") {
                            ForEach(entries.prefix(30)) { e in
                                Button(e.date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier:"ja_JP")))) {
                                    job.perform { try compare(e.date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier:"ja_JP"))),Editor.versions.load(e,from:editor.url)) }
                                }
                            }
                        }
                    }.fixedSize()
                    Button("別の Koma ファイル…") {
                        guard let url = ToolFile.choose(["koma"],message:"渡した時点の作品を選んでください") else { return }
                        job.perform { try compare(url.deletingPathExtension().lastPathComponent,ProjectFile.load(url)) }
                    }.buttonStyle(QuietButton())
                    Spacer()
                    if before != nil { Button("比べ直す") { job.perform { try compare(before!.name,before!.project) } }.buttonStyle(QuietButton()) }
                }
                ToolHint("メインの映像トラックを、素材とその使用区間で突き合わせます。色や音量だけの直しは入りません。")
            }
            if let list {
                HStack {
                    Text("変更 \(list.changed.count)　長さ \(Timecode.smpte(list.oldDuration,fps:list.fps)) → \(Timecode.smpte(list.newDuration,fps:list.fps))").monospacedDigit().fontWeight(.medium)
                    Spacer()
                    Toggle("動かない部分も表示",isOn:$all).toggleStyle(.checkbox)
                    Toggle("フィート表示",isOn:$feet).toggleStyle(.checkbox).help("35 mm・4 パーフォレーション、1 フィート 16 コマ")
                }
                Table(all ? list.events : list.changed) {
                    TableColumn("内容") { e in Text(e.kind.rawValue).foregroundStyle(e.kind == .delete ? Ink.warn : e.kind == .insert ? Ink.mark : Ink.text) }.width(64)
                    TableColumn("前の位置") { e in Text(place(e.old,list,true)).monospacedDigit() }.width(min:96)
                    TableColumn("今の位置") { e in Text(place(e.new,list,false)).monospacedDigit() }.width(min:96)
                    TableColumn("長さ") { e in Text(feet ? ChangeList.feet(e.count) : "\(e.count) コマ").monospacedDigit() }.width(76)
                    TableColumn("ずれ") { e in Text(e.shift == 0 ? "" : (e.shift > 0 ? "+" : "")+(feet ? ChangeList.feet(e.shift) : "\(e.shift)")).monospacedDigit() }.width(64)
                    TableColumn("素材") { e in Text(e.name).lineLimit(1) }
                }.scrollContentBackground(.hidden)
                HStack {
                    ToolHint(list.changed.isEmpty ? "映像の並びは変わっていません。" : "音響の人は、この EDL で前の版のセッションを今の版に並べ替えられます。")
                    Spacer()
                    Button("CSV に保存…") { job.perform { try ToolFile.save(Data(list.csv.utf8),p.name+" 変更リスト","csv") ?? "" } }.buttonStyle(QuietButton())
                    Button("EDL に保存…") { job.perform { try ToolFile.save(Data(list.edl(title:p.name).utf8),p.name+" 変更","edl") ?? "" } }.buttonStyle(MarkButton())
                }
            } else { Spacer() }
            ToolStatus(job)
        }.onAppear { entries = Editor.versions.list(p.id) }
    }
    private func place(_ r:Range<Int>?,_ l:ChangeList,_ old:Bool) -> String { r.map { feet ? ChangeList.feet($0.lowerBound) : l.code($0.lowerBound,old:old) } ?? "" }
    private func compare(_ name:String,_ old:Project) throws -> String { list = try ChangeList.compare(old,p);before = (name,old);return "" }
}
