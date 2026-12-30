import SwiftUI
import KomaCore
import KomaRender

/// 作品の画面の大きさとコマ数、アナモルフィックレンズの伸ばし方
struct FrameTool:View {
    @Environment(Editor.self) private var editor
    @AppStorage("frameGuide") private var guide = 0.0
    @State private var width = 1920
    @State private var height = 1080
    private var p:Project { editor.project }
    private static let sizes:[(String,Int,Int)] = [("HD",1920,1080),("UHD 4K",3840,2160),("DCI 2K フラット 1.85",1998,1080),("DCI 2K スコープ 2.39",2048,858),("DCI 2K フル",2048,1080),
        ("DCI 4K フラット 1.85",3996,2160),("DCI 4K スコープ 2.39",4096,1716),("DCI 4K フル",4096,2160)]
    private var videos:[MediaItem] { p.media.filter { $0.kind == .video } }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                ToolBlock("画面の大きさ") {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:172),spacing:8)],spacing:8) {
                        ForEach(Self.sizes,id:\.0) { s in
                            let on = p.settings.width == s.1 && p.settings.height == s.2
                            Button { set(s.1,s.2) } label:{
                                VStack(alignment:.leading,spacing:3) { Text(s.0).fontWeight(.medium);Text("\(s.1) × \(s.2)".replacingOccurrences(of:",",with:"")).font(.caption.monospacedDigit()).foregroundStyle(on ? Ink.onMark : Ink.dim) }
                                    .frame(maxWidth:.infinity,alignment:.leading).padding(9).foregroundStyle(on ? Ink.onMark : Ink.text).background(on ? Ink.mark : Ink.canvas,in:RoundedRectangle(cornerRadius:6))
                            }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    HStack {
                        Text("自由に指定")
                        TextField("幅",value:$width,format:.number.grouping(.never)).frame(width:74)
                        Text("×")
                        TextField("高さ",value:$height,format:.number.grouping(.never)).frame(width:74)
                        Button("変更") { set(width,height) }.buttonStyle(QuietButton()).disabled(!valid)
                        Spacer()
                        Picker("コマ数",selection:Binding(get:{ p.fps },set:{ v in editor.edit("コマ数") { $0.setFPS(v) } })) {
                            ForEach(FrameRate.choices+(FrameRate.choices.contains(p.fps) ? [] : [p.fps]),id:\.self) { Text("毎秒 \($0.description)").tag($0) }
                        }.frame(width:186)
                    }
                    ToolHint("素材が 23.976 コマなら、作品も 23.976 にすると、コマが重複せず音もずれません。DCP には自動で 24 コマに合わせて入れます。")
                }
                ToolBlock("上映の枠の目安") {
                    Picker("枠",selection:$guide) {
                        Text("なし").tag(0.0);Text("2.39").tag(2.39);Text("1.85").tag(1.85);Text("1.66").tag(1.66);Text("4:3").tag(1.3333);Text("9:16").tag(0.5625)
                    }.pickerStyle(.segmented).labelsHidden().onChange(of:guide) { editor.toast = guide > 0 ? "「目安の線」を出すと、枠の外が暗くなります。書き出しには入りません" : nil }
                    ToolHint("画面の下の「目安の線」と一緒に表示します。書き出す映像には入りません。")
                }
                ToolBlock("アナモルフィックレンズ") {
                    ToolHint("横を縮めて撮った素材を、元の比率に戻します。ファイルに記録があれば自動で選びます。")
                    if videos.isEmpty { ToolHint("動画の素材がありません。") }
                    else {
                        if videos.count > 1 { row("すべての動画",nil) { v in editor.edit("アナモルフィックの倍率") { p in for i in p.media.indices where p.media[i].kind == .video { p.media[i].squeeze = v } } } }
                        ForEach(videos) { m in
                            row(m.name,m) { v in editor.edit("アナモルフィックの倍率") { p in if let i = p.media.firstIndex(where:{ $0.id == m.id }) { p.media[i].squeeze = v } } }
                        }
                    }
                }
            }.padding(18)
        }.onAppear { width = p.settings.width;height = p.settings.height }
    }
    private var valid:Bool { (16...16384).contains(width) && (16...16384).contains(height) && width.isMultiple(of:2) && height.isMultiple(of:2) }
    private func set(_ w:Int,_ h:Int) { width = w;height = h;editor.edit("画面の大きさ") { $0.settings.width = w;$0.settings.height = h } }
    private func row(_ name:String,_ m:MediaItem?,_ set:@escaping (Double?)->Void) -> some View {
        HStack {
            Text(name).lineLimit(1).truncationMode(.middle).fontWeight(m == nil ? .semibold : .regular)
            Spacer()
            if let m { Text(String(format:"%.2f : 1",m.aspect)).font(.caption.monospacedDigit()).foregroundStyle(Ink.dim) }
            Menu(m.map { $0.squeeze.map { String(format:"%g 倍",$0) } ?? "そのまま" } ?? "まとめて選ぶ") {
                Button("そのまま") { set(nil) }
                ForEach(MediaItem.squeezes,id:\.self) { v in Button(String(format:"%g 倍",v)) { set(v) } }
            }.frame(width:128)
        }
    }
}
