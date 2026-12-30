import SwiftUI
import KomaCore
import KomaRender

/// 音を部屋の中に置き、動かして、ADM BWF に書き出す
struct SpatialTool:View {
    @Environment(Editor.self) private var editor
    @State private var picked:UUID?
    @State private var frame = 0
    @State private var job = ToolTask()
    @State private var saved:URL?
    private var p:Project { editor.project }
    private var mix:SpatialMix { p.spatial ?? SpatialMix() }
    private var object:SpatialObject? { mix.objects.first { $0.id == picked } ?? mix.objects.first }
    private var here:SpatialPoint { object?.position(at:Double(frame)) ?? .init(frame:frame) }
    private var sounds:[Clip] { p.tracks.flatMap(\.clips).filter { c in p.mediaItem(for:c)?.hasAudio == true && !mix.objects.contains { $0.clip == c.id } } }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                HStack(alignment:.top,spacing:14) {
                    VStack(alignment:.leading,spacing:8) {
                        HStack {
                            Text("動かす音").fontWeight(.semibold)
                            Spacer()
                            Menu("足す") {
                                Section("役割ごと") { ForEach(p.renderTimeline.soundingRoles.filter { r in !mix.objects.contains { $0.role == r } },id:\.self) { r in Button(r.label) { add(.init(r.label,role:r)) } } }
                                Section("クリップ") { ForEach(sounds.prefix(60)) { c in Button("\(c.name)　\(Timecode.smpte(c.start,fps:p.fps))") { add(.init(c.name,clip:c.id)) } } }
                            }.fixedSize().disabled(mix.objects.count >= SpatialMix.limit)
                        }
                        ForEach(mix.objects) { o in
                            HStack {
                                Button { picked = o.id } label:{ Text(o.name).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle()) }.buttonStyle(.plain)
                                IconButton(symbol:"xmark",name:"ベッドに戻す",size:10) { editor.edit("立体音響から外す") { $0.spatial?.objects.removeAll { $0.id == o.id } } }
                            }.padding(.horizontal,8).padding(.vertical,4).background(object?.id == o.id ? Ink.raised : Ink.panel,in:RoundedRectangle(cornerRadius:6))
                        }
                        ToolHint(mix.objects.isEmpty ? "ヘリや雨など、動かしたい音や天井から鳴らしたい音を足します。足さない音は 7.1.2 のベッドに入ります。" : "ほかの音はベッドに入ります。ベッドの前後や側面の量は「WAV・サラウンド」で決めます。")
                    }.frame(width:188)
                    VStack(spacing:8) {
                        pad.frame(width:240,height:240)
                        if object != nil {
                            StudioSlider("高さ",Binding(get:{ here.z },set:{ v in move { $0.z = v } }),0...1,percent:true).frame(width:240)
                        }
                    }
                    if let o = object {
                        VStack(alignment:.leading,spacing:9) {
                            StudioSlider("左右の開き",bind(\.width),0...1,percent:true)
                            StudioSlider("音の広がり",bind(\.size),0...1,percent:true)
                            Divider()
                            Text("動きのキー　\(o.points.count)").fontWeight(.medium)
                            HStack {
                                Slider(value:Binding(get:{ Double(frame) },set:{ frame = Int($0) }),in:0...Double(max(1,p.duration-1)),step:1).controlSize(.small)
                                Text(Timecode.smpte(frame,fps:p.fps)).font(.caption.monospacedDigit())
                            }
                            HStack {
                                Button("前") { if let k = o.points.last(where:{ $0.frame < frame }) { frame = k.frame } }.buttonStyle(QuietButton()).fixedSize()
                                Button("次") { if let k = o.points.first(where:{ $0.frame > frame }) { frame = k.frame } }.buttonStyle(QuietButton()).fixedSize()
                                Button("ここにキー") { move { _ in } }.buttonStyle(QuietButton()).fixedSize()
                                Button("消す") { change("キーの削除") { x in if x.points.count > 1 { x.points.removeAll { $0.frame == frame } } } }.buttonStyle(QuietButton()).fixedSize().disabled(o.points.count < 2 || !o.points.contains { $0.frame == frame })
                            }
                            ToolHint("時刻を変えて丸を動かすと、その間を滑らかに移動します。")
                        }
                    }
                }
                RoomListener(format:.room)
                ToolBlock("Atmos 用の受け渡し") {
                    HStack {
                        Text("ADM BWF　48 kHz・24 bit　7.1.2 ベッド ＋ オブジェクト \(mix.objects.count*2)").monospacedDigit()
                        Spacer()
                        if let saved { Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }.buttonStyle(QuietButton()) }
                        Button("ADM BWF に保存…") { write() }.buttonStyle(MarkButton()).disabled(job.working || p.renderTimeline.soundingRoles.isEmpty)
                    }
                    ToolHint("Pro Tools、DaVinci Resolve、Logic Pro などの Atmos 対応の環境に渡すための形式です。ドルビー独自の補助情報（dbmd）は入らないため、最終のマスターは Dolby Atmos Renderer で確かめて作ってください。")
                    ToolStatus(job)
                }
            }.padding(18)
        }.onAppear { frame = min(editor.playhead,max(0,p.duration-1)) }
    }
    private var pad:some View {
        GeometryReader { g in
            let s = g.size.width-28
            ZStack(alignment:.topLeading) {
                RoundedRectangle(cornerRadius:9).fill(Ink.panel)
                RoundedRectangle(cornerRadius:4).strokeBorder(Ink.line).frame(width:s,height:s).offset(x:14,y:14)
                Text("スクリーン").font(.system(size:10)).foregroundStyle(Ink.dim).frame(width:g.size.width).offset(y:1)
                if let o = object,o.points.count > 1 {
                    Path { path in path.addLines(o.points.map { CGPoint(x:14+($0.x+1)/2*s,y:14+(1-$0.y)/2*s) }) }.stroke(Ink.mark.opacity(0.4),style:.init(lineWidth:1.5,dash:[4,3]))
                }
                Image(systemName:"person.fill").foregroundStyle(Ink.dim).position(x:14+s/2,y:14+s/2)
                ForEach(mix.objects) { o in
                    let q = o.position(at:Double(frame)),on = o.id == object?.id,d = 15+q.z*12
                    ZStack { Circle().fill(on ? Ink.mark : Ink.dim.opacity(0.6));if q.z > 0.02 { Image(systemName:"arrow.up").font(.system(size:9,weight:.bold)).foregroundStyle(Ink.onMark) } }
                        .frame(width:d,height:d).position(x:14+(q.x+1)/2*s,y:14+(1-q.y)/2*s).help(o.name)
                }
            }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { v in
                move { $0.x = ((v.location.x-14)/s*2-1).clamped(to:-1...1);$0.y = (1-(v.location.y-14)/s*2).clamped(to:-1...1) }
            })
        }.accessibilityLabel("部屋を上から見た図").accessibilityValue(object == nil ? "" : String(format:"左右 %.0f 前後 %.0f 高さ %.0f",here.x*100,here.y*100,here.z*100))
    }
    private func add(_ o:SpatialObject) {
        editor.edit("立体音響に足す") { p in var m = p.spatial ?? SpatialMix();m.objects.append(o);p.spatial = m };picked = o.id
        if let c = o.clip.flatMap({ p.clip($0) }) { frame = c.start }
    }
    private func change(_ label:String,_ run:(inout SpatialObject)->Void) {
        guard let id = object?.id else { return }
        editor.edit(label,merging:true) { p in if let i = p.spatial?.objects.firstIndex(where:{ $0.id == id }) { run(&p.spatial!.objects[i]) } }
    }
    private func bind(_ key:WritableKeyPath<SpatialObject,Double>) -> Binding<Double> {
        Binding(get:{ object?[keyPath:key] ?? 0 },set:{ v in change("立体音響") { $0[keyPath:key] = v } })
    }
    /// キーが 1 つだけなら全体の位置を、2 つ以上なら今の時刻のキーを動かす
    private func move(_ run:(inout SpatialPoint)->Void) {
        var q = here;let still = object?.points.count == 1
        run(&q)
        let same = q == here
        q.frame = still && !same ? object!.points[0].frame : frame
        change("音の位置") { $0.set(q) }
    }
    private func write() {
        guard let url = ToolFile.destination(p.name+" ADM","wav") else { return }
        let snapshot = p;saved = nil
        job.run("ADM BWF を作っています") { progress in
            let r = try await SpatialMaster.write(snapshot,to:url,replace:true,progress:progress)
            saved = url
            return "\(r.channels) チャンネルで保存しました。"+(r.clipped > 0 ? "\(r.clipped) サンプルが上限を超えています。音量を下げて作り直してください。" : "")
        }
    }
}
