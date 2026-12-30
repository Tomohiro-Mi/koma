import SwiftUI
import KomaCore
import KomaRender

struct PaintTool:View {
    private typealias Stroke = PaintLayer.Stroke
    private enum Mode:String,CaseIterable { case draw = "描く", source = "採取", hidden = "元の映像",watch = "試写" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var job = ToolTask()
    @State private var layer = PaintLayer()
    @State private var initial = PaintLayer()
    @State private var active = InkDraft()
    @State private var brush = Stroke()
    @State private var mode = Mode.draw
    @State private var version = 0
    @State private var frame = 0
    @State private var selected:UUID?
    @State private var zoom = 1.0
    @State private var autoStep = false
    @State private var history = [PaintLayer]()
    @State private var future = [PaintLayer]()
    @State private var aligned:SIMD2<Double>?
    private var p:Project { editor.project }
    private var clip:Clip? { editor.visualTarget }
    private var time:Double { clip.map { $0.designTime(Double(frame-$0.start),fps:p.fps) } ?? 0 }
    private var index:Int? { layer.strokes.firstIndex { $0.id == selected } }
    private var settings:Binding<Stroke> {
        if let i = index {
            let old = layer.strokes[i]
            return Binding(get:{ layer.strokes.first(where:{ $0.id == old.id }) ?? old },set:{ v in
                if let j = layer.strokes.firstIndex(where:{ $0.id == old.id }) { layer.strokes[j] = v }
            })
        }
        return $brush
    }
    private var tool:Stroke { settings.wrappedValue }
    private var takingClone:Bool { tool.mode == .clone && mode == .source }
    private func pending(_ c:Clip) -> Project {
        var q = p
        q.update(c.id) { v in
            v.rig.paint = mode == .hidden || (takingClone && tool.sample != .current) ? nil:layer
            if mode != .watch { v.rig.pins = nil;v.rig.matte = nil;v.rig.portrait = nil }
        }
        return q
    }
    private func go(_ t:Double) {
        if let c = clip {
            let v = ((t-(c.designOffset ?? 0))*Double(p.fps)).rounded()
            frame = (c.start+Int(v)).clamped(to:c.start...(c.end-1))
        }
    }

    var body:some View {
        if let c = clip,let loc = p.locate(c.id),!p.tracks[loc.track].isLocked {
            VStack(alignment:.leading,spacing:8) {
                HStack(spacing:9) {
                    Picker("操作",selection:$mode) {
                        ForEach(Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width:228)
                    Button { undo(false) } label:{ Image(systemName:"arrow.uturn.backward") }
                        .buttonStyle(.plain).disabled(history.isEmpty).help("筆跡を戻す")
                    Button { undo(true) } label:{ Image(systemName:"arrow.uturn.forward") }
                        .buttonStyle(.plain).disabled(future.isEmpty).help("筆跡をやり直す")
                    Spacer(minLength:1)
                    Toggle("有効",isOn:$layer.enabled).toggleStyle(.checkbox)
                    Menu {
                        Button("筆跡を開く…") { read() }
                        Button("筆跡を保存…") { store() }.disabled(layer.strokes.isEmpty)
                        if layer.still != nil { Text("保存したコマもファイルに含まれます。") }
                        Divider()
                        Button("全ての筆跡を消す") { checkpoint();layer = PaintLayer();newBrush() }.disabled(layer.strokes.isEmpty)
                        Button("編集前に戻す") { load(c) }.disabled(!draft.dirty)
                    } label:{ Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                    Button("反映") { apply(c) }.buttonStyle(MarkButton()).disabled(!draft.dirty)
                }.disabled(job.working)
                HStack(alignment:.top,spacing:14) {
                    left(c)
                    ScrollView {
                        VStack(alignment:.leading,spacing:12) {
                            select(c)
                            PaintInspector(stroke:settings,isNew:index == nil,clip:c,project:p,time:time,
                                           frame:$frame,autoStep:$autoStep,go:go,capture:{ capture(c) },
                                           removePlate:{ checkpoint();layer.still = nil;layer.stillTime = nil },
                                           plate:layer.still != nil,choose:{ mode = .source })
                                .id(selected)
                            Divider()
                            Toggle("筆跡だけを表示・出力",isOn:$layer.transparent).toggleStyle(.checkbox)
                            ToolHint("透明な背景にペイントだけを出力します。ほかの映像や複製元を重ねたいときはオフにします。")
                        }.padding(.trailing,4)
                    }.frame(minWidth:279,idealWidth:310,maxWidth:365)
                }.disabled(job.working)
                if job.working || !job.failure.isEmpty || !job.status.isEmpty { ToolStatus(job) }
                else { ToolHint(hint) }
            }
            .onAppear { load(c) }
            .onChange(of:layer) { version += 1;draft.dirty = layer != initial }
            .onChange(of:mode) { version += 1 }
            .onChange(of:tool.sample) { aligned = nil;version += 1 }
            .onChange(of:tool.mode) { aligned = nil;version += 1 }
            .onChange(of:selected) { version += 1;aligned = nil }
        } else { ToolHint("ロックされていない映像クリップを選択してください。") }
    }
    private var hint:String {
        switch mode {
        case .draw:
            if index != nil { return "ドラッグで選択した筆跡を移動。新しく描くときは「新しい筆」に戻してください。" }
            if tool.mode == .clone { return "⌥ クリックか「採取」で複製元を決めてから、塗る場所をドラッグします。⌘ ドラッグで表示を移動。" }
            return "ドラッグで描画。⌘ ドラッグで表示を移動。「採取」で色を拾えます。右の一覧から筆ごとに調整できます。"
        case .source:return takingClone ? "複製元をクリックしてください。赤い十字が基準点です。":"画面をクリックして色を拾います。ドラッグするとその範囲の平均色を採取します。"
        case .hidden:return "ペイント前の状態です。試写でピン変形や顔の補正、トラックマットを含む最終結果を確認してください。"
        case .watch:return "ほかのレイヤーと音を合わせて試写します。"
        }
    }
    private func left(_ c:Clip) -> some View {
        GeometryReader { g in
            VStack(alignment:.leading,spacing:9) {
                Group {
                    if mode == .watch {
                        DraftPreview(project:pending(c),frame:frame,version:version,range:c.range)
                    } else if takingClone && tool.sample == .still,let still = layer.still {
                        LayerViewer(project:p,id:c.id,frame:frame,version:version,pick:pick,zoom:$zoom,
                                    overlay:{ _ in AnyView(PaintOverlay(live:active,selected:nil,source:tool.source,t:time,regions:[])) },
                                    panKey:.command,frozen:still)
                    } else {
                        let linked = takingClone && tool.sample == .other ? tool.layer:nil
                        let id = linked.flatMap { key in p.videoTracks.flatMap(\.clips).first { $0.layerKey == key && $0.range.contains(frame) }?.id }
                        LayerViewer(project:pending(c),id:id ?? c.id,frame:frame,version:version,pick:mode == .source ? pick:nil,
                                    zoom:$zoom,overlay:{ _ in
                            AnyView(PaintOverlay(live:active,selected:index == nil ? nil:tool,
                                                 source:tool.mode == .clone ? tool.source:nil,t:time,regions:c.rig.regions))
                        },drag:mode == .draw ? draw:nil,panKey:.command)
                    }
                }.frame(height:max(135,g.size.height-116))
                ClipScrubber(clip:c,fps:p.fps,frame:$frame)
                HStack(spacing:8) {
                    Picker("表示倍率",selection:$zoom) {
                        ForEach([1.0,2,4,8],id:\.self) { Text("\(Int($0))×").tag($0) }
                    }.labelsHidden().frame(width:64).disabled(mode == .watch)
                    Button("新しい筆") { newBrush() }.buttonStyle(QuietButton()).disabled(index == nil && mode == .draw)
                    Spacer(minLength:1)
                    Text("\(layer.strokes.count) 筆").monospacedDigit().foregroundStyle(Ink.dim)
                }
                HStack(spacing:7) {
                    if let i = index {
                        Button("先頭へ") { go(layer.strokes[i].time) }.buttonStyle(QuietButton())
                        Button("同じ筆で描く") { duplicateBrush() }.buttonStyle(QuietButton())
                        Button { checkpoint();layer.strokes.remove(at:i);newBrush() } label:{ Image(systemName:"trash") }.help("この筆跡を取り除く")
                    } else {
                        Text("太さ").foregroundStyle(Ink.dim)
                        Slider(value:$brush.diameter,in:0.001...max(0.25,brush.diameter),step:0.001).controlSize(.small)
                        let px = brush.diameter*min(p.settings.size.width,p.settings.size.height)
                        Text("\(Int(px.rounded())) px").font(.caption.monospacedDigit())
                    }
                }
            }
        }
    }
    @ViewBuilder private func select(_ c:Clip) -> some View {
        HStack {
            Picker("筆跡",selection:$selected) {
                Text("新しい筆").tag(Optional<UUID>.none)
                ForEach(Array(layer.strokes.enumerated().reversed()),id:\.element.id) { i,stroke in
                    let title = (stroke.enabled ? "":"○ ")+String(i+1)+"　"+stroke.name
                    Text(title).tag(Optional(stroke.id))
                }
            }.lineLimit(1)
            if let i = index {
                Toggle("表示",isOn:settings.enabled).toggleStyle(.checkbox)
                Button { reorder(i,1) } label:{ Image(systemName:"arrow.up") }.disabled(i == layer.strokes.count-1).help("手前へ")
                Button { reorder(i,-1) } label:{ Image(systemName:"arrow.down") }.disabled(i == 0).help("奥へ")
            }
        }.controlSize(.small)
        if index != nil {
            TextField("筆跡の名前",text:settings.title)
            if tool.range(at:time) == nil { ToolHint("このコマに筆跡は表示されません。「先頭へ」で確認できます。") }
        }
    }


    private func choose(_ pt:CGPoint) {
        if index != nil { checkpoint() }
        settings.source.wrappedValue = SIMD2(pt.x.clamped(to:0...1),pt.y.clamped(to:0...1))
        aligned = nil;mode = .draw
    }
    private func pick(_ image:CGImage,_ rect:CGRect) {
        if tool.mode == .clone { choose(CGPoint(x:rect.midX,y:rect.midY));return }
        if let c = ScreenSampling.swatches(image,in:rect,limit:1).first {
            if index != nil { checkpoint() }
            settings.color.wrappedValue = c;settings.mode.wrappedValue = .brush;mode = .draw
        }
    }
    private func capture(_ c:Clip) {
        let project = p,f = frame,t = time
        job.run("スタンプ用の画像を用意中…") { _ in
            let data = try await ScreenSampling.plate(project,for:c.id,at:f,beforePaint:true)
            try Task.checkCancellation();checkpoint()
            layer.still = data;layer.stillTime = t;settings.sample.wrappedValue = .still;mode = .source
            return Timecode.smpte(f,fps:project.fps)+" を保存しました。スタンプの複製元をクリックしてください。"
        }
    }
    private func draw(_ e:ViewerDrag) {
        guard let c = clip else { return }
        let anchor = SIMD2<Double>(e.start.x,e.start.y),v = SIMD2<Double>(e.point.x,e.point.y)
        if e.began {
            active.reset()
            if tool.mode == .clone && e.flags.contains(.option) { choose(e.start);return }
            active.begin = e.time
            if index != nil {
                active.move = .zero;active.original = SIMD2(tool.dx.sample(time),tool.dy.sample(time))
            } else {
                if brush.mode == .clone && brush.sample == .other && brush.layer == nil { job.failure = "複製する映像を選んでください。";return }
                if brush.mode == .clone && brush.sample == .still && layer.still == nil { job.failure = "スタンプに使うコマを保存してください。";return }
                var stroke = brush;stroke.id = UUID();stroke.time = time
                if stroke.mode == .clone && stroke.aligned {
                    if let aligned { stroke.source = anchor+aligned }
                    else { aligned = stroke.source-anchor }
                }
                stroke.record(x:anchor.x,y:anchor.y,force:e.pressure,elapsed:0)
                active.stroke = stroke
            }
        }
        if active.move != nil {
            active.move = v-anchor
            if e.ended,let i = index,let move = active.move {
                checkpoint()
                let delta = active.original+move
                if layer.strokes[i].dx.keys.isEmpty { layer.strokes[i].dx.value = delta.x.clamped(to:-5...5) }
                else { layer.strokes[i].dx.set(time,delta.x.clamped(to:-5...5)) }
                if layer.strokes[i].dy.keys.isEmpty { layer.strokes[i].dy.value = delta.y.clamped(to:-5...5) }
                else { layer.strokes[i].dy.set(time,delta.y.clamped(to:-5...5)) }
                active.reset()
            }
            return
        }
        guard active.stroke != nil else { return }
        active.stroke?.record(x:v.x,y:v.y,force:e.pressure,elapsed:max(0,e.time-active.begin))
        if e.ended,var stroke = active.stroke {
            defer { active.reset() }
            guard layer.strokes.count<2000 else { job.failure = "1 クリップに記録できる筆跡は 2,000 本までです。";return }
            let step = 1/Double(p.fps)
            if stroke.timing == .frame { stroke.span = step }
            if stroke.timing == .write { stroke.span = max(step,Double(stroke.points.last?.w ?? 0)) }
            checkpoint();layer.strokes.append(stroke)
            if autoStep && stroke.timing == .frame { frame = min(frame+1,c.end-1) }
        }
    }
    private func duplicateBrush() {
        var stroke = tool
        stroke.points = [];stroke.id = UUID();stroke.title = "";stroke.enabled = true
        stroke.opacity = ScalarCurve(tool.opacity.sample(time));stroke.size = ScalarCurve(tool.size.sample(time))
        stroke.trimIn = ScalarCurve(0);stroke.trimOut = ScalarCurve(1);stroke.dx = ScalarCurve(0);stroke.dy = ScalarCurve(0)
        brush = stroke;newBrush()
    }
    private func newBrush() {
        active.reset();aligned = nil;selected = nil;mode = .draw
    }
    private func checkpoint() {
        if history.last != layer { history.append(layer);if history.count>40 { history.removeFirst() } }
        future.removeAll();job.status = "";job.failure = ""
    }
    private func reorder(_ i:Int,_ change:Int) {
        checkpoint();layer.strokes.swapAt(i,i+change)
    }
    private func undo(_ redo:Bool) {
        if redo,let next = future.popLast() { history.append(layer);layer = next }
        if !redo,let last = history.popLast() { future.append(layer);layer = last }
        if index == nil { newBrush() }
        job.status = "";job.failure = ""
    }
    private func load(_ c:Clip) {
        draft.label = "ペイント";initial = c.rig.paint ?? PaintLayer()
        frame = editor.playhead.clamped(to:c.start...(c.end-1));layer = initial
        history = [];future = [];brush = Stroke();newBrush()
        version += 1;draft.dirty = false;job.status = "";job.failure = ""
    }
    private func apply(_ c:Clip) {
        job.perform {
            try layer.validate()
            var rig = c.rig;rig.paint = layer.strokes.isEmpty ? nil:layer
            try editor.apply("ペイント") { try $0.setRig(c.id,rig) }
            initial = layer;draft.dirty = false;return "ペイントを反映しました。"
        }
    }
    private func read() {
        job.perform {
            guard let url = ToolFile.choose(["komapaint"]) else { return "" }
            let value = try PaintLayer.read(Data(contentsOf:url))
            checkpoint();layer = value;newBrush()
            return "筆跡を読み込みました。参照する別レイヤーと追跡先は選び直してください。"
        }
    }
    private func store() {
        job.perform { try ToolFile.save(layer.archive(),"筆跡","komapaint") ?? "" }
    }
}

@Observable private final class InkDraft {
    var stroke:PaintLayer.Stroke?
    var begin = 0.0
    var move:SIMD2<Double>?
    var original = SIMD2<Double>.zero
    func reset() { stroke = nil;move = nil }
}

private struct PaintOverlay:View {
    let live:InkDraft
    let selected:PaintLayer.Stroke?
    let source:SIMD2<Double>?
    let t:Double
    let regions:[RegionEffect]
    var body:some View {
        let path = live.stroke ?? selected,move = live.move ?? .zero
        let ink = live.stroke != nil
        Canvas { ctx,size in
            func point(_ p:SIMD2<Double>)->CGPoint { CGPoint(x:p.x*size.width,y:p.y*size.height) }
            var mark = source
            if let s = path,let start = s.points.first {
                let d = s.offset(t,regions:regions)+move
                let origin = point(SIMD2(Double(start.x),Double(start.y))+d)
                var line = Path();line.move(to:origin)
                for v in s.points.dropFirst() { line.addLine(to:point(SIMD2(Double(v.x),Double(v.y))+d)) }
                let width = max(1,s.diameter*min(size.width,size.height)*s.size.sample(t))
                if ink {
                    let c = s.color
                    let color = s.mode == .brush ? Color(red:c.r,green:c.g,blue:c.b):Ink.mark.opacity(0.7)
                    ctx.stroke(line,with:.color(color.opacity(c.a*s.opacity.sample(t))),style:.init(lineWidth:width,lineCap:.round,lineJoin:.round))
                } else {
                    ctx.stroke(line,with:.color(.black.opacity(0.6)),lineWidth:2.5)
                    ctx.stroke(line,with:.color(.white),style:.init(lineWidth:1,dash:[4,3]))
                    let p = Path(ellipseIn:CGRect(x:origin.x-4,y:origin.y-4,width:8,height:8))
                    ctx.fill(p,with:.color(Ink.mark));ctx.stroke(p,with:.color(.black))
                }
                if let last = s.points.last {
                    let v = SIMD2(Double(last.x),Double(last.y))
                    let p = point(v+d)
                    let ring = Path(ellipseIn:CGRect(x:p.x-width/2,y:p.y-width/2,width:width,height:width))
                    ctx.stroke(ring,with:.color(.black.opacity(0.55)),lineWidth:2)
                    ctx.stroke(ring,with:.color(.white),lineWidth:0.8)
                    if ink && s.mode == .clone { mark = s.source+v-s.origin }
                }
            }
            if let mark {
                let p = point(mark)
                var cross = Path();cross.move(to:CGPoint(x:p.x-9,y:p.y));cross.addLine(to:CGPoint(x:p.x+9,y:p.y))
                cross.move(to:CGPoint(x:p.x,y:p.y-9));cross.addLine(to:CGPoint(x:p.x,y:p.y+9))
                ctx.stroke(cross,with:.color(.black),lineWidth:3)
                ctx.stroke(cross,with:.color(.red),lineWidth:1.5)
            }
        }
    }
}

