import SwiftUI
import KomaCore
import KomaRender

struct PinTool:View {
    enum Action:String,CaseIterable { case bind = "配置",pose = "変形",take = "動きを記録",watch = "試写" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var job = ToolTask()
    @State private var mesh = PinMesh()
    @State private var initial = PinMesh()
    @State private var selected:UUID?
    @State private var action = Action.bind
    @State private var frame = 0
    @State private var wire = false
    @State private var version = 0
    @State private var zoom = 1.0
    @State private var key = true
    @State private var width = 4
    @State private var height = 4
    @State private var take = LivePins()
    @State private var original:PinMesh.Pin?
    @State private var start = 0
    @State private var stamp = 0.0
    @State private var speed = 1.0
    @State private var history = [PinMesh]()
    @State private var future = [PinMesh]()
    @State private var editingGrid = false
    private var p:Project { editor.project }
    private var clip:Clip? { editor.visualTarget }
    private var time:Double { clip.map { $0.designTime(Double(frame-$0.start),fps:p.fps) } ?? 0 }
    private var index:Int? { mesh.pins.firstIndex { $0.id == selected } }
    private var chosen:PinMesh.Pin? { index.map { mesh.pins[$0] } }
    private var grid:Bool { mesh.mode == .grid }
    // A control can finish editing after a grid reset or a selection change.
    private func binding(for pin:PinMesh.Pin) -> Binding<PinMesh.Pin> {
        Binding(get:{ mesh.pins.first { $0.id == pin.id } ?? pin }, set:{ next in
            guard selected == pin.id,let i = index else { return }
            mesh.pins[i] = next
        })
    }
    private func pending(_ c:Clip) -> Project {
        var next = p
        next.update(c.id) { $0.rig.pins = action == .bind || mesh.pins.isEmpty ? nil:mesh }
        return next
    }
    var body:some View {
        if let c = clip,let loc = p.locate(c.id),!p.tracks[loc.track].isLocked {
            VStack(alignment:.leading,spacing:8) {
                HStack(spacing:8) {
                    Picker("操作",selection:$action) {
                        ForEach(Action.allCases,id:\.self) { a in
                            if a != .bind || !grid { Text(a.rawValue).tag(a) }
                        }
                    }.frame(width:grid ? 200:246).labelsHidden().pickerStyle(.segmented)
                    Button { undo(false) } label:{ Image(systemName:"arrow.uturn.backward") }
                        .buttonStyle(.plain).disabled(history.isEmpty).help("直前のピン操作を戻す")
                    Button { undo(true) } label:{ Image(systemName:"arrow.uturn.forward") }
                        .buttonStyle(.plain).disabled(future.isEmpty).help("ピン操作をやり直す")
                    Spacer(minLength:2)
                    Toggle("有効",isOn:$mesh.enabled).toggleStyle(.checkbox)
                    Menu {
                        Button("変形ファイルを開く…") { read() }
                        Button("変形を保存…") { store() }.disabled(mesh.pins.isEmpty)
                        Divider()
                        Button("全ピンを消す") { checkpoint();replace(PinMesh()) }.disabled(mesh.pins.isEmpty)
                        Button("編集前に戻す") { load(c) }.disabled(!draft.dirty)
                    } label:{ Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                    Button("反映") { apply(c) }.buttonStyle(MarkButton()).disabled(!draft.dirty)
                }
                HStack(alignment:.top,spacing:14) {
                    monitor(c)
                    ScrollView {
                        VStack(alignment:.leading,spacing:12) {
                            basics
                            if let current = chosen {
                                Divider()
                                PinInspector(pin:binding(for:current),grid:grid,time:time,go:go).id(current.id)
                            } else { ToolHint("点を選ぶと、ピンの名前や動きを調整できます。") }
                        }.padding(.trailing,4)
                    }.frame(minWidth:280,idealWidth:305,maxWidth:360)
                }
                if !job.status.isEmpty || !job.failure.isEmpty { ToolStatus(job) }
                else { ToolHint(hint) }
            }.onAppear { load(c) }
                .onChange(of:mesh) { version += 1;draft.dirty = mesh != initial }
                .onChange(of:action) { version += 1 }
        } else { ToolHint("ロックされていない映像クリップを選択してください。") }
    }

    private var hint:String {
        switch action {
        case .bind:return "動かしたい場所と、残したい場所をクリック。位置を決めたら「変形」へ。⌥ ドラッグで表示を移動します。"
        case .pose:return "点をドラッグしてポーズを作ります。キーがある項目は現在位置に記録します。⌥ ドラッグで表示を移動します。"
        case .take:return "点をつかんで動かすと、ドラッグ中の動きだけを現在位置から記録します。低速での収録もできます。"
        case .watch:return "試写はほかのレイヤーと音も含みます。個々のピンの重なり順は「手前」で調整できます。"
        }
    }
    private func monitor(_ c:Clip) -> some View {
        GeometryReader { g in
            VStack(alignment:.leading,spacing:9) {
                Group {
                    if action == .watch {
                        DraftPreview(project:pending(c),frame:frame,version:version,range:c.range)
                    } else {
                        PinStage(project:p,clip:c,take:take,version:version,frame:frame,mesh:mesh,selected:selected,
                                 bind:action == .bind,wire:wire,zoom:$zoom,drag:{ motion($0,c) })
                    }
                }.frame(height:max(127,g.size.height-157))
                ClipScrubber(clip:c,fps:p.fps,frame:$frame)
                HStack {
                    if action != .watch {
                        Picker("倍率",selection:$zoom) {
                            ForEach([1.0,2,4,8],id:\.self) { Text("\(Int($0))×").tag($0) }
                        }.labelsHidden().frame(width:63)
                        Toggle("網目",isOn:$wire).toggleStyle(.checkbox)
                    }
                    if action == .pose { Toggle("キーを自動追加",isOn:$key).toggleStyle(.checkbox) }
                    if action == .take {
                        Picker("記録",selection:$speed) {
                            ForEach([0.25,0.5,1,2],id:\.self) { Text(String(format:"%g×",$0)).tag($0) }
                        }.frame(width:106)
                    }
                    Spacer(minLength:2)
                    Text("\(mesh.pins.count) 点").monospacedDigit().foregroundStyle(Ink.dim)
                }
                if let i = index,let pin = chosen {
                    HStack(spacing:5) {
                        Picker("選択",selection:$selected) {
                            ForEach(mesh.pins) { q in Text(q.label.isEmpty ? "ピン":q.label).tag(Optional(q.id)) }
                        }.labelsHidden().frame(maxWidth:.infinity)
                        Button { checkpoint();mesh.pins[i].locked.toggle() } label:{
                            Image(systemName:pin.locked ? "lock.fill":"lock.open")
                        }.help("ドラッグをロック")
                        if !grid {
                            Button { checkpoint();mesh.pins.remove(at:i);selected = mesh.pins.first?.id } label:{ Image(systemName:"trash") }
                                .disabled(pin.locked).help("選択したピンを削除")
                        }
                    }.controlSize(.small)
                    HStack(spacing:6) {
                        Button { if let v = pin.times.last(where:{ $0 < time-0.000001 }) { go(v) } } label:{ Image(systemName:"chevron.left") }
                            .disabled(pin.times.first.map { $0>=time-0.000001 } ?? true)
                        Button("全項目にキー") { checkpoint();mesh.pins[i].record(time) }
                        Button("キー削除") { checkpoint();mesh.pins[i].clear(time) }.disabled(!pin.times.contains { abs($0-time)<1e-6 })
                        Button { if let v = pin.times.first(where:{ $0 > time+0.000001 }) { go(v) } } label:{ Image(systemName:"chevron.right") }
                            .disabled(pin.times.last.map { $0<=time+0.000001 } ?? true)
                        Text("\(pin.times.count)").monospacedDigit().foregroundStyle(Ink.dim)
                    }.controlSize(.small)
                } else {
                    Button("中央にピンを置く") { add(0.5,0.5) }.buttonStyle(QuietButton()).disabled(grid)
                }
            }
        }
    }

    @ViewBuilder private var basics:some View {
        HStack {
            if grid {
                Button("自由なピンに戻す") { checkpoint();replace(PinMesh()) }.buttonStyle(QuietButton())
            } else {
                Picker("方式",selection:$mesh.mode) {
                    Text("形を保つ").tag(PinMesh.Mode.rigid);Text("しなやか").tag(PinMesh.Mode.elastic)
                }.labelsHidden().pickerStyle(.segmented)
            }
            Button(grid ? "格子を再設定":"格子を作る") { editingGrid = true }.controlSize(.small)
                .popover(isPresented:$editingGrid) {
                    VStack(alignment:.leading,spacing:12) {
                        Stepper("横 \(width) 区画",value:$width,in:1...16)
                        Stepper("縦 \(height) 区画",value:$height,in:1...16)
                        if !mesh.pins.isEmpty { ToolHint("現在のピンと動きを新しい格子で置き換えます。") }
                        Button("格子を作成") {
                            checkpoint();replace(.grid(columns:width,rows:height));editingGrid = false
                        }.buttonStyle(MarkButton())
                    }.frame(width:235).padding(14)
                }
        }
        if !grid {
            Toggle("画面の端を固定",isOn:$mesh.fixedEdges).toggleStyle(.checkbox)
            StudioSlider("集中度",$mesh.falloff,0.12...4)
        }
        CurveControl(label:"変形量",curve:$mesh.strength,time:time,range:0...1,limits:-1...2,step:0.01,go:go)
        Stepper("細かさ　\(mesh.density)",value:$mesh.density,in:6...135)
    }


    private func go(_ t:Double) {
        if let c = clip {
            let v = ((t-(c.designOffset ?? 0))*Double(p.fps)).rounded()
            frame = (c.start+Int(v)).clamped(to:c.start...(c.end-1))
        }
    }
    private func add(_ x:Double,_ y:Double) {
        if grid || mesh.pins.count >= 96 { job.failure = "ピンは 96 本まで追加できます。";return }
        checkpoint()
        let pin = PinMesh.Pin(x.clamped(to:0...1),y.clamped(to:0...1),name:"ピン \(mesh.pins.count+1)")
        mesh.pins.append(pin);selected = pin.id
    }
    private func motion(_ e:ViewerDrag,_ c:Clip) {
        if e.began {
            original = nil;take.mesh = nil
            func distance(_ pin:PinMesh.Pin) -> Double {
                let q = action == .bind ? SIMD2(pin.x,pin.y):pin.position(time)
                return hypot((e.start.x-q.x)*e.size.width,(e.start.y-q.y)*e.size.height)
            }
            if let near = mesh.pins.min(by:{ distance($0)<distance($1) }),distance(near) < 13 {
                selected = near.id
                if !near.locked && !(grid && action == .bind) { original = near;checkpoint() }
            } else if action == .bind {
                guard mesh.pins.count < 96 else { job.failure = "ピンは 96 本まで追加できます。";return }
                add(e.start.x,e.start.y);original = chosen
            }
            start = frame;stamp = e.time
        }
        guard let pin = original,let i = index,pin.id == mesh.pins[i].id else { return }
        var working = take.mesh ?? mesh
        var show = start
        defer {
            if e.ended { mesh = working;frame = show;original = nil;take.mesh = nil }
            else { take.mesh = working;take.frame = show }
            take.revision += 1
        }
        let x = e.point.x-e.start.x,y = e.point.y-e.start.y
        if action == .bind {
            working.pins[i].x = (pin.x+x).clamped(to:0...1);working.pins[i].y = (pin.y+y).clamped(to:0...1)
            return
        }
        if hypot(x*e.size.width,y*e.size.height)<0.7 && action != .take && working.pins[i] == pin { return }
        let t0 = c.designTime(Double(start-c.start),fps:p.fps)
        let at = pin.position(t0)
        if action == .take {
            let elapsed = max(0,e.time-stamp)*speed
            show = min(c.end-1,start+Int((elapsed*Double(p.fps)).rounded()))
        }
        let t = c.designTime(Double(show-c.start),fps:p.fps)
        let record = key || action == .take
        if record {
            let first = c.designTime(0,fps:p.fps)
            if start>c.start {
                if working.pins[i].dx.keys.isEmpty { working.pins[i].dx.set(first,pin.dx.value) }
                if working.pins[i].dy.keys.isEmpty { working.pins[i].dy.set(first,pin.dy.value) }
            }
        }
        if action == .take {
            let last = e.began ? t0:lastSample
            if t-last > 0.000001 {
                for field:WritableKeyPath<PinMesh.Pin,ScalarCurve> in [\.dx,\.dy] {
                    if let k = working.pins[i][keyPath:field].index(at:last) {
                        var end = k+1
                        while end < working.pins[i][keyPath:field].keys.count && working.pins[i][keyPath:field].keys[end].time < t-0.000001 { end += 1 }
                        if end > k+1 { working.pins[i][keyPath:field].keys.removeSubrange(k+1..<end) }
                    }
                }
            }
            lastSample = t
        }
        working.pins[i].move(at.x+x,at.y+y,at:t,record:record)
    }
    @State private var lastSample = 0.0
    private func checkpoint() {
        if history.last != mesh {
            history.append(mesh)
            if history.count>48 { history.removeFirst() }
        }
        future.removeAll()
        job.status = "";job.failure = ""
    }
    private func undo(_ redo:Bool) {
        if redo,let next = future.popLast() { history.append(mesh);replace(next) }
        if !redo,let last = history.popLast() { future.append(mesh);replace(last) }
    }
    private func replace(_ value:PinMesh) {
        mesh = value
        if !value.pins.contains(where:{ $0.id == selected }) { selected = value.pins.first?.id }
        width = value.columns;height = value.rows;wire = grid
        action = value.pins.isEmpty ? .bind:.pose
    }
    private func load(_ c:Clip) {
        draft.label = "ピンと格子";initial = c.rig.pins ?? PinMesh()
        frame = editor.playhead.clamped(to:c.start...(c.end-1))
        replace(initial);version += 1;draft.dirty = false
        job.status = "";job.failure = "";history.removeAll();future.removeAll()
    }
    private func apply(_ c:Clip) {
        job.perform {
            try mesh.validate()
            var value = c.rig;value.pins = mesh.pins.isEmpty ? nil:mesh
            try editor.apply("ピンと格子") { try $0.setRig(c.id,value) }
            initial = mesh;draft.dirty = false;return "変形を反映しました。"
        }
    }
    private func read() {
        job.perform {
            guard let url = ToolFile.choose(["komamesh"]) else { return "" }
            let value = try PinMesh.read(Data(contentsOf:url))
            checkpoint();replace(value);return "変形を読み込みました。"
        }
    }
    private func store() {
        job.perform { try ToolFile.save(mesh.archive(),"変形","komamesh") ?? "" }
    }
}

private struct PinInspector:View {
    @Binding var pin:PinMesh.Pin
    let grid:Bool
    let time:Double
    let go:(Double)->Void
    private func row(_ name:String,_ v:Binding<ScalarCurve>,_ range:ClosedRange<Double>,_ limits:ClosedRange<Double>,_ step:Double) -> some View {
        CurveControl(label:name,curve:v,time:time,range:range,limits:limits,step:step,go:go)
    }
    var body:some View {
        TextField("ピン名",text:$pin.label)
        row("横移動",$pin.dx,-0.5...0.5,-4...4,0.001)
        row("縦移動",$pin.dy,-0.5...0.5,-4...4,0.001)
        if !grid {
            row("回転 °",$pin.angle,-180...180,-36000...36000,0.1)
            row("拡大",$pin.scale,0.05...3,0.01...16,0.01)
            StudioSlider("影響力",$pin.weight,0.05...6)
        }
        row("手前",$pin.front,-2...2,-10...10,0.01)
        ToolHint("移動量は画面の幅と高さが基準。キーのひし形を右クリックすると補間の種類を変更できます。")
    }
}

@Observable private final class LivePins {
    var mesh:PinMesh?
    var frame:Int = 0
    var revision = 0
}

private struct PinStage:View {
    let project:Project
    let clip:Clip
    let take:LivePins
    let version,frame:Int
    let mesh:PinMesh
    let selected:UUID?
    let bind,wire:Bool
    @Binding var zoom:Double
    let drag:(ViewerDrag)->Void
    private func draft(_ live:PinMesh)->Project {
        var next = project
        next.update(clip.id) { $0.rig.pins = bind || live.pins.isEmpty ? nil:live }
        return next
    }
    var body:some View {
        let live = take.mesh ?? mesh
        let f = take.mesh == nil ? frame:take.frame
        let t = clip.designTime(Double(f-clip.start),fps:project.fps)
        LayerViewer(project:draft(live),id:clip.id,frame:f,version:version+take.revision,zoom:$zoom,
                    overlay:{ _ in AnyView(PinOverlay(mesh:live,time:t,bind:bind,wire:wire,selected:selected)) },drag:drag)
    }
}

private struct PinOverlay:View {
    let mesh:PinMesh
    let time:Double
    let bind,wire:Bool
    let selected:UUID?
    var body:some View {
        Canvas { ctx,size in
            if wire {
                let g = mesh.surface(size:size,time:time,quality:mesh.mode == .grid ? 18:12)
                let n = g.columns+1
                func to(_ i:Int) -> CGPoint {
                    let v = g.vertices[i]
                    return CGPoint(x:Double(bind ? v.z:v.x)*size.width,y:Double(bind ? v.w:v.y)*size.height)
                }
                var path = Path()
                for j in 0...g.rows {
                    path.move(to:to(j*n))
                    for i in 1...g.columns { path.addLine(to:to(j*n+i)) }
                }
                for i in 0...g.columns {
                    path.move(to:to(i))
                    for j in 1...g.rows { path.addLine(to:to(j*n+i)) }
                }
                ctx.stroke(path,with:.color(.black.opacity(0.45)),lineWidth:1.5)
                ctx.stroke(path,with:.color(.white.opacity(0.6)),lineWidth:0.65)
            }
            for pin in mesh.pins {
                let a = CGPoint(x:pin.x*size.width,y:pin.y*size.height),v = pin.position(time)
                let b = bind ? a:CGPoint(x:v.x*size.width,y:v.y*size.height)
                let hot = selected == pin.id
                let r:CGFloat = hot ? 6:4
                let circle = Path(ellipseIn:CGRect(x:b.x-r,y:b.y-r,width:r*2,height:r*2))
                if hot {
                    var path = Path();path.move(to:a);path.addLine(to:b)
                    ctx.stroke(path,with:.color(.white),style:.init(lineWidth:1,dash:[3,3]))
                    ctx.stroke(Path(ellipseIn:CGRect(x:b.x-10,y:b.y-10,width:20,height:20)),with:.color(.white),lineWidth:1)
                }
                ctx.stroke(circle,with:.color(.black),lineWidth:3)
                ctx.fill(circle,with:.color(pin.locked ? Ink.warn:(hot ? Ink.mark:.white)))
            }
        }
    }
}
