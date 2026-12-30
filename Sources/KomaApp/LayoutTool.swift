import KomaCore
import SwiftUI

struct LayoutTool: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var layout = WallLayout.grid
    @State private var gap = 0.005
    @State private var keep = false
    @State private var ids:[UUID] = []
    @State private var name = "マルチ画面"
    @State private var failure = ""

    private var available:[Clip] {
        editor.project.videoTracks.flatMap(\.clips).filter { c in
            editor.project.mediaItem(for:c).map { $0.kind != .audio } == true
        }
    }
    var body: some View {
        Picker("レイアウト",selection:$layout) {
            ForEach(WallLayout.allCases,id:\.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
        HStack(alignment:.top,spacing:14) {
            VStack(alignment:.leading,spacing:14) {
                preview
                HStack {
                    Text("余白")
                    Slider(value:$gap,in:0...0.04,step:0.001)
                    Text(gap,format:.percent.precision(.fractionLength(1))).monospacedDigit()
                }
                TextField("シーケンス名",text:$name)
                Toggle("すべての映像の音を残す",isOn:$keep)
                ToolHint("選んだ順に、先頭をそろえたコピーを新しいシーケンスに置きます。音声は通常 1 番の素材だけ残します。")
            }.frame(maxWidth:.infinity)
            ToolBlock("クリップを選ぶ　\(ids.count) / 25") {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:5) {
                        ForEach(available) { c in
                            let position = ids.firstIndex(of:c.id)
                            Button {
                                if let position { ids.remove(at:position) }
                                else if ids.count < 25 { ids.append(c.id) }
                            } label:{
                                HStack {
                                    Text(position.map { String($0+1) } ?? "＋").frame(width:24,height:23)
                                        .background(position != nil ? Ink.mark : Ink.canvas,in:RoundedRectangle(cornerRadius:5))
                                        .foregroundStyle(position != nil ? Ink.onMark : Ink.dim)
                                    VStack(alignment:.leading,spacing:2) {
                                        Text(c.name.isEmpty ? "映像" : c.name).lineLimit(1)
                                        Text(Timecode.smpte(c.start,fps:editor.project.fps)).font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
                                    }
                                    Spacer(minLength:4)
                                }.padding(.vertical,4).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Button("選択を解除") { ids.removeAll() }.buttonStyle(QuietButton())
            }.frame(width:238)
        }
        HStack {
            ToolHint(failure,warning:true)
            Spacer()
            Button("シーケンスを作る") {
                do {
                    try editor.apply("マルチ画面") { try $0.buildLayout(ids,layout:layout,gap:gap,name:name,retainAudio:keep) }
                    editor.selection = []; editor.playback.seek(0); dismiss()
                } catch { failure = error.localizedDescription }
            }.buttonStyle(MarkButton()).disabled(ids.count < 2 || name.isEmpty)
        }
        .onAppear {
            ids = Array(available.map(\.id).filter { editor.selection.contains($0) }.prefix(25))
        }
    }
    private var preview: some View {
        GeometryReader { bounds in
            let size = bounds.size
            ZStack(alignment:.topLeading) {
                Color.black
                let cells = layout.cells(count:ids.count,gap:gap)
                ForEach(Array(ids.enumerated()),id:\.element) { i,key in
                    if let c = editor.project.clip(key),let m = editor.project.mediaItem(for:c),cells.indices.contains(i) {
                        let r = cells[i]
                        MediaThumb(item:m,time:c.sourceStart)
                            .frame(width:r.w*size.width,height:r.h*size.height).clipped()
                            .overlay(alignment:.topLeading) {
                                Text("\(i+1)").font(.caption.bold()).padding(5).background(.black.opacity(0.7)).foregroundStyle(.white)
                            }.offset(x:r.x*size.width,y:r.y*size.height)
                    }
                }
                if ids.isEmpty { Text("右の一覧から素材を選びます").foregroundStyle(Ink.dim).frame(maxWidth:.infinity,maxHeight:.infinity) }
            }
        }.aspectRatio(editor.project.settings.aspect,contentMode:.fit).frame(maxWidth:.infinity,maxHeight:285).clipShape(RoundedRectangle(cornerRadius:6))
    }
}
