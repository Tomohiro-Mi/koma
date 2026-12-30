import KomaCore
import KomaRender
import SwiftUI

struct PrecisionTool: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var delta = 5
    @State private var selected:UUID?
    @State private var track:UUID?
    @State private var mode = SourceEdit.overwrite
    @State private var failure = ""
    @State private var message = ""
    @State private var label = ""
    private var p:Project { editor.project }
    private var available:[MediaItem] { p.media.filter { !BuiltInAudio.isBuiltIn($0.path) } }
    private var item:MediaItem? { available.first { $0.id == selected } ?? available.first }
    private var rows:[Track] { p.tracks.filter { t in
        !t.isLocked && !t.isHidden && (t.kind == .video ? item?.kind != .audio : item?.kind == .audio || item?.hasAudio == true)
    } }
    private var lane:UUID? { rows.first(where:{ $0.id == track })?.id ?? rows.first?.id }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                if let c = editor.single {
                    ToolBlock("選択したクリップ　" + (c.name.isEmpty ? "名称未設定" : c.name)) {
                        HStack {
                            Stepper("移動量 \(delta) フレーム",value:$delta,in:1...600)
                            ForEach([1,5,10,p.fps.base],id:\.self) { n in
                                Button("\(n)") { delta = n }.buttonStyle(QuietButton(isOn:delta == n))
                            }
                            Spacer()
                            if c.mediaID != nil {
                                Button("元のコマを見る") { editor.matchFrame(); dismiss() }.buttonStyle(QuietButton())
                            }
                        }
                        nudge("スライド","周囲を調整してこのカットを移動") { d in try adjust(c,d,slide:true) }
                        nudge("ロール","直前のカットとの境界を移動") { d in try adjust(c,d,slide:false) }
                        if c.mediaID != nil {
                            nudge("音の切れ目","前の映像とのつなぎで音の境界のみ移動",a:"J カット",b:"L カット") { d in try split(c,d) }
                        }
                        Text(Timecode.smpte(c.start,fps:p.fps) + "  〜  " + Timecode.smpte(c.end,fps:p.fps) + "    /    " + String(format:"素材内 %.3f 秒",c.sourceStart))
                            .monospacedDigit().font(.caption).foregroundStyle(Ink.dim)
                    }
                } else { ToolHint("タイムライン上で 1 つ選ぶと、スライドやロール、音をずらす編集ができます。") }
                if let m = item {
                    ToolBlock("素材の範囲を使う") {
                        HStack {
                            Picker("素材",selection:Binding(get:{ Optional(m.id) },set:{ selected = $0 })) {
                                ForEach(available) { opt in Text(opt.name).tag(Optional(opt.id)) }
                            }
                            Button("下見で I / O を指定") { editor.preview(m); dismiss() }.buttonStyle(QuietButton())
                        }
                        if m.kind != .photo {
                            HStack {
                                Text(String(format:"%.2f 〜 %.2f 秒",m.useRange.lowerBound,m.useRange.upperBound)).monospacedDigit()
                                TextField("サブクリップ名",text:$label)
                                Button("この範囲を棚に残す") { run {
                                    try editor.apply("サブクリップを作成") { selected = try $0.makeSubclip(m.id,name:label) }
                                    message = "元のファイルを共有するサブクリップを作成しました。"
                                } }.buttonStyle(QuietButton()).disabled(!m.hasUseRange)
                            }
                        }
                        HStack {
                            Picker("配置先",selection:Binding(get:{ lane },set:{ track = $0 })) {
                                if rows.isEmpty { Text("配置先なし").tag(UUID?.none) }
                                ForEach(rows) { r in Text(r.name).tag(Optional(r.id)) }
                            }.frame(maxWidth:200)
                            Picker("操作",selection:$mode) {
                                ForEach(SourceEdit.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented).labelsHidden()
                            Button("実行") { place(m) }.buttonStyle(MarkButton()).disabled(lane == nil || (mode == .fit && editor.cutRange == nil))
                        }
                        ToolHint(mode == .insert ? "映像側の始点で全トラックを分割し、同期を保って素材を入れます。" : mode == .fit ? "素材の範囲を、映像側の I / O に合わせて速度調整します。" : "映像側の始点から、選んだトラックの中身だけを置き換えます。元のファイルは変わりません。")
                    }
                    if let c = editor.single,c.mediaID != nil {
                        ToolBlock("別テイクを試す") {
                            HStack {
                                Text(m.name).lineLimit(1)
                                Spacer()
                                Button("長さを保って切り替え") { alternative(c,m.id) }.buttonStyle(QuietButton()).disabled(c.mediaID == m.id)
                            }
                            ForEach(c.takes ?? []) { take in
                                if let other = p.media(take.media) {
                                    Button("戻す　" + other.name) { alternative(c,other.id) }.buttonStyle(QuietButton())
                                }
                            }
                        }
                    }
                } else { ToolHint("素材を追加すると、別テイク、上書き、区間に合わせる編集が使えます。") }
            }
        }.onAppear { selected = editor.sourceItem?.id ?? editor.single?.mediaID }
        ToolHint(failure,warning:true)
        ToolHint(message)
    }
    private func nudge(_ title:String,_ subtitle:String,a:String = "前へ",b:String = "後へ",move:@escaping (Int) throws -> Void) -> some View {
        HStack {
            Text(title).frame(width:90,alignment:.leading)
            Text(subtitle).foregroundStyle(Ink.dim).font(.caption)
            Spacer()
            Button("‹ \(a)") { run { try move(-delta) } }
            Button("\(b) ›") { run { try move(delta) } }
        }.buttonStyle(QuietButton())
    }
    private func run(_ apply:() throws -> Void) {
        failure = ""; message = ""
        do { try apply() } catch { failure = error.localizedDescription }
    }
    private func adjust(_ c:Clip,_ d:Int,slide:Bool) throws {
        var done = 0
        try editor.apply(slide ? "スライド" : "ロール") { p in
            done = slide ? try p.slide(c.id,by:d) : p.roll(c.id,by:d)
        }
        message = done != 0 ? "\(done) フレーム移動しました。" : "前後に使える素材がありません。"
    }
    private func split(_ c:Clip,_ d:Int) throws {
        var done = 0
        try editor.apply(d < 0 ? "J カット" : "L カット") { done = try $0.splitAudioEdit(c.id,delta:d) }
        message = "音を独立したトラックに置き、境界を \(done) フレーム動かしました。"
    }
    private func place(_ m:MediaItem) {
        guard let lane else { return }
        run {
            var id:UUID?
            try editor.apply(mode.rawValue) { id = try $0.placeSource(m.id,on:lane,at:editor.playhead,range:editor.cutRange,mode:mode) }
            if let id { editor.selection = [id]; editor.closePreview(); editor.clearRange(); editor.playback.seek(p.clip(id)?.start ?? 0) }
            dismiss()
        }
    }
    private func alternative(_ c:Clip,_ id:UUID) {
        run { try editor.apply("テイクを切り替え") { try $0.audition(c.id,media:id) }; message = "テイクを切り替えました。" }
    }
}
