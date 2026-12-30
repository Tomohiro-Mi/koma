import SwiftUI
import KomaCore

struct NotesFromDialogue:View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var lane:UUID?
    @State private var spacing = 60
    @State private var book:ChapterNotes?
    @State private var error = ""
    private var tracks:[Track] { editor.project.captionTracks }
    private func generate() {
        let p = editor.project
        let id = lane ?? tracks.first?.id
        book = ChapterNotes(p.captions(on:id,includeHidden:true),fps:p.fps,spacing:spacing)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:11) {
            Text("字幕から章と概要欄を作る").font(.headline)
            if tracks.isEmpty { ToolHint("先に字幕トラックを用意してください。") }
            else {
                Picker("字幕",selection:$lane) {
                    ForEach(tracks) { t in Text(t.name).tag(Optional(t.id)) }
                }
                Stepper("章の長さの目安　\(spacing) 秒",value:$spacing,in:10...1800,step:10)
                ToolHint("発言の間隔と話者の変化で区切り、冒頭の言葉を章名に使います。タイトルはここで調整できます。")
                if let value = Binding($book) {
                    ScrollView {
                        LazyVStack(spacing:6) {
                            ForEach(value.sections) { $section in
                                HStack {
                                    Text(Timecode.smpte(section.frame,fps:editor.project.fps)).monospacedDigit()
                                    TextField("章名",text:$section.title)
                                }
                            }
                        }
                    }.frame(height:210)
                }
                HStack {
                    Button("概要欄…") { save(false) }
                    Button("発言録…") { save(true) }
                    Spacer()
                    Button("章を追加") {
                        guard let rows = book?.markers else { return }
                        editor.edit("字幕から章を追加") { p in
                            let used = Set(p.markers.filter { $0.kind == .chapter }.map(\.frame))
                            p.markers += rows.filter { !used.contains($0.frame) }
                            p.markers.sort { $0.frame<$1.frame }
                        }
                        dismiss()
                    }.buttonStyle(MarkButton())
                }.disabled(book?.sections.isEmpty != false)
                ToolHint("同じ位置に既存の章がある場合はそちらを残します。")
                if !error.isEmpty { ToolHint(error,warning:true) }
            }
        }.padding(18).frame(width:485)
            .onAppear { lane = tracks.first(where:{ !$0.isHidden })?.id ?? tracks.first?.id;generate() }
            .onChange(of:lane) { generate() }.onChange(of:spacing) { generate() }
    }
    private func save(_ full:Bool) {
        do { if let book { _ = try ToolFile.save(Data(book.notes(full:full).utf8),editor.project.name+(full ? " 発言録":" 概要欄"),"txt") } }
        catch { self.error = error.localizedDescription }
    }
}
