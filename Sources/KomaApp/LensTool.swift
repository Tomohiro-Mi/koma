import SwiftUI
import KomaCore
import KomaRender

struct LensTool:View {
    private enum Mode:String,CaseIterable { case adjust = "補正後",measure = "直線を指定",before = "補正前",play = "試写" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var lens = LensProfile()
    @State private var initial = LensProfile()
    @State private var job = ToolTask()
    @State private var mode = Mode.adjust
    @State private var version = 0
    @State private var frame = 0
    @State private var grid = true
    @State private var zoom = 1.0
    @State private var guides = [LensProfile.Guide]()
    @State private var active:UUID?
    @State private var point:Int?
    @State private var degree = 2
    @State private var tangential = false
    @State private var center = false
    @State private var record = false
    @State private var fitZoom = true
    @State private var result:LensProfile.Estimate?
    @State private var previous:LensProfile?
    @State private var advanced = false
    private var p:Project { editor.project }
    private var clip:Clip? { editor.visualTarget }
    private var time:Double { clip.map { $0.designTime(Double(frame-$0.start),fps:p.fps) } ?? 0 }
    private var index:Int? { guides.firstIndex { $0.id == active } }
    private func pending(_ c:Clip,raw:Bool = false) -> Project {
        var q = p
        q.update(c.id) { v in
            v.rig.lens = raw || mode == .before || mode == .measure ? nil:lens
            if raw || mode != .play {
                var key = ScreenKeyer();key.view = .source
                v.rig.keyer = key
            }
        }
        return q
    }

    var body:some View {
        if let c = clip,let loc = p.locate(c.id),!p.tracks[loc.track].isLocked {
            VStack(alignment:.leading,spacing:8) {
                HStack(spacing:8) {
                    Picker("表示",selection:$mode) {
                        ForEach(Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width:273)
                    Spacer(minLength:2)
                    Toggle("有効",isOn:$lens.enabled).toggleStyle(.checkbox)
                    Menu("設定") {
                        Button("レンズ補正を読み込む…") { read() }
                        Button("レンズ補正を保存…") { store() }
                        Divider()
                        Button("直前の推定・プリセットに戻す") {
                            if let v = previous { previous = lens;lens = v;result = nil }
                        }.disabled(previous == nil)
                        Button("編集前に戻す") { load(c) }.disabled(!draft.dirty)
                    }.fixedSize()
                    Button("反映") { apply(c) }.buttonStyle(MarkButton()).disabled(!draft.dirty)
                }.disabled(job.working)
                HStack(alignment:.top,spacing:14) {
                    GeometryReader { g in
                        VStack(alignment:.leading,spacing:8) {
                            Group {
                                if mode == .play { DraftPreview(project:pending(c),frame:frame,version:version,range:c.range) }
                                else {
                                    LayerViewer(project:pending(c),id:c.id,frame:frame,version:version,zoom:$zoom,overlay:{ _ in
                                        AnyView(LensOverlay(grid:grid && mode != .measure,guides:mode == .measure ? guides:[],selected:active))
                                    },drag:mode == .measure ? mark:nil)
                                }
                            }.frame(height:max(134,g.size.height-129))
                            ClipScrubber(clip:c,fps:p.fps,frame:$frame)
                            HStack(spacing:7) {
                                if mode != .play {
                                    Picker("倍率",selection:$zoom) {
                                        ForEach([1.0,2,4,8],id:\.self) { Text("\(Int($0))×").tag($0) }
                                    }.labelsHidden().frame(width:63)
                                    if mode != .measure { Toggle("格子",isOn:$grid).toggleStyle(.checkbox) }
                                }
                                Spacer()
                                Button("直線を探す") { detect(c) }.buttonStyle(QuietButton())
                            }
                            if let result {
                                let v = result
                                Text(String(format:"%d 点　直線とのずれ　%.2f → %.2f px",v.samples,v.original,v.corrected))
                                    .font(.caption.monospacedDigit()).foregroundStyle(v.corrected<v.original ? Ink.mark:Ink.warn)
                            } else if !guides.isEmpty {
                                Text("測定中の線　\(guides.count) 本").font(.caption).foregroundStyle(Ink.dim)
                            }
                        }
                    }
                    ScrollView {
                        VStack(alignment:.leading,spacing:11) {
                            if mode == .measure { measurement }
                            else { controls }
                        }.padding(.trailing,5)
                    }.frame(minWidth:276,idealWidth:295,maxWidth:346)
                }.disabled(job.working)
                if job.working || !job.status.isEmpty || !job.failure.isEmpty { ToolStatus(job) }
                else if mode == .measure { ToolHint("平らな線の端と途中に 3 点以上を順に置きます。不要な線は選択して削除。⌥ ドラッグで拡大表示を移動します。") }
                else { ToolHint("補正後の格子を目安に確認します。顔の補正やペイント、ほかの映像を含めた結果は「試写」で確認できます。") }
            }.onAppear { load(c) }
                .onChange(of:mode) { version += 1;job.status = "";job.failure = "" }
                .onChange(of:lens) { version += 1;draft.dirty = lens != initial;if result?.profile != lens { result = nil } }
                .onChange(of:frame) { guides = [];active = nil;result = nil }
        } else { ToolHint("ロックされていない映像クリップを選択してください。") }
    }
    @ViewBuilder private var measurement:some View {
        HStack {
            Button("新しい線") { addLine() }.buttonStyle(QuietButton())
            Button("1 点戻す") {
                if let i = index,!guides[i].points.isEmpty { guides[i].points.removeLast();result = nil }
            }.buttonStyle(QuietButton()).disabled(index == nil)
            Button("全て消す") { guides = [];active = nil;result = nil }.buttonStyle(QuietButton()).disabled(guides.isEmpty)
        }
        if !guides.isEmpty {
            HStack {
                Picker("直線",selection:$active) {
                    ForEach(Array(guides.enumerated()),id:\.element.id) { n,g in
                        Text("\(n+1) 番　\(g.points.count) 点").tag(Optional(g.id))
                    }
                }
                Button {
                    if let i = index { guides.remove(at:i);active = guides.first?.id;result = nil }
                } label:{ Image(systemName:"trash") }.disabled(index == nil)
            }
        }
        Picker("放射方向の係数",selection:$degree) {
            Text("1").tag(1);Text("2").tag(2);Text("3").tag(3)
        }.pickerStyle(.segmented)
        Toggle("中心を推定",isOn:$center).toggleStyle(.checkbox)
        Toggle("接線方向も推定",isOn:$tangential).toggleStyle(.checkbox)
        Toggle("等距離魚眼",isOn:$lens.fisheye).toggleStyle(.checkbox)
        Toggle("余白を自動調整",isOn:$fitZoom).toggleStyle(.checkbox)
        Toggle("現在位置にキーを追加",isOn:$record).toggleStyle(.checkbox)
        Button("選択した線から推定") { fit() }.buttonStyle(MarkButton()).disabled(!guides.contains(where:{ $0.points.count>=3 }))
        ToolHint("3 点以上ある全ての線を使います。曲線と誤検出を外してください。中心を求めるには画面の四辺に沿って複数の線を選びます。フレームを変えると指定は消えます。")
    }
    private func row(_ label:String,_ v:Binding<ScalarCurve>,_ range:ClosedRange<Double>,
                     _ limits:ClosedRange<Double>? = nil,_ step:Double = 0.001)->some View {
        CurveControl(label:label,curve:v,time:time,range:range,limits:limits ?? range,step:step,go:go)
    }
    @ViewBuilder private var controls:some View {
        HStack {
            Menu("プリセット") {
                ForEach(LensProfile.Preset.allCases,id:\.self) { name in
                    Button(name.rawValue) { previous = lens;lens = .preset(name) }
                }
            }
            Button("余白を調整") { adjust() }.buttonStyle(QuietButton())
        }
        Toggle("ゆがみを逆に加える",isOn:$lens.reversed).toggleStyle(.checkbox)
        Toggle("等距離魚眼",isOn:$lens.fisheye).toggleStyle(.checkbox)
        row("焦点",$lens.focus,0.25...2,0.1...8)
        row("樽・糸巻",$lens.k1,-0.5...0.5,-5...5)
        row("外周 2",$lens.k2,-0.4...0.4,-5...5)
        row("外周 3",$lens.k3,-0.35...0.35,-5...5)
        row("倍率",$lens.zoom,0.5...2,0.05...50)
        Picker("余白",selection:$lens.edge) {
            ForEach(LensProfile.Edge.allCases,id:\.self) { Text($0.rawValue).tag($0) }
        }
        DisclosureGroup("光軸と接線方向",isExpanded:$advanced) {
            VStack(spacing:8) {
                row("中心 X",$lens.centerX,0...1,-1...2)
                row("中心 Y",$lens.centerY,0...1,-1...2)
                row("接線 1",$lens.p1,-0.1...0.1,-1...1,0.0001)
                row("接線 2",$lens.p2,-0.1...0.1,-1...1,0.0001)
            }.padding(.vertical,6)
        }
        row("赤ずれ",$lens.red,-0.015...0.015,-0.35...0.35,0.0001)
        row("青ずれ",$lens.blue,-0.015...0.015,-0.35...0.35,0.0001)
        row("周辺光",$lens.falloff,-2...2,-8...8)
        ToolHint("焦点の 1 は画面対角線の半分。極端な補正で像が折れたり、逆変換できない場所が透明になる場合があります。")
    }


    private func addLine() {
        guard guides.count<80 else { return }
        let line = LensProfile.Guide();guides.append(line);active = line.id;point = nil
    }
    private func mark(_ e:ViewerDrag) {
        if e.began {
            job.status = "";result = nil
            var nearest = 12.0,target:UUID?,j:Int?
            for g in guides {
                for (n,u) in g.points.enumerated() {
                    let dist = hypot((u.x-e.start.x)*e.size.width,(u.y-e.start.y)*e.size.height)
                    if dist<nearest { nearest = dist;target = g.id;j = n }
                }
            }
            if let target { active = target;point = j }
            else {
                if guides.isEmpty || index == nil { addLine() }
                guard let i = index,guides[i].points.count<200 else { return }
                point = guides[i].points.count;guides[i].points.append(.zero)
            }
        }
        if let i = index,let point,guides[i].points.indices.contains(point) {
            guides[i].points[point] = SIMD2<Double>(e.point.x.clamped(to:0...1),e.point.y.clamped(to:0...1))
        }
        if e.ended { point = nil }
    }
    private func go(_ t:Double) {
        if let c = clip {
            let f = Int(((t-(c.designOffset ?? 0))*Double(p.fps)).rounded())
            frame = (c.start+f).clamped(to:c.start...(c.end-1))
        }
    }
    private func adjust() {
        job.perform {
            let z = try lens.fitting(at:time,size:p.settings.size)
            if lens.zoom.keys.isEmpty { lens.zoom.value = z } else { lens.zoom.set(time,z) }
            return "四辺を基準に倍率を調整しました。元の映像の余白も確認してください。"
        }
    }
    private func detect(_ c:Clip) {
        let project = pending(c,raw:true),f = frame
        let size = project.settings.size
        let k = min(1,1640/max(size.width,size.height))
        let dims = CGSize(width:(size.width*k/2).rounded()*2,height:(size.height*k/2).rounded()*2)
        mode = .measure
        job.run("このコマの直線を探しています…") { _ in
            let img = try await Exporter.still(project,frame:f,size:dims,isolate:c.id)
            let worker = Task.detached(priority:.userInitiated) { try LensEdges.detect(img) }
            let next = try await withTaskCancellationHandler { try await worker.value } onCancel:{ worker.cancel() }
            try Task.checkCancellation()
            guard !next.isEmpty else { throw StudioError("長い線を見つけられません。映像をクリックして直線上の位置を指定してください。") }
            guides = next;active = next.first?.id;point = nil;result = nil
            return "\(next.count) 本の候補を検出しました。本来は曲線のものや別々の輪郭をつないだ線は削除してください。"
        }
    }
    private func fit() {
        let a = lens,lines = guides,t = time,size = p.settings.size,order = degree
        let tangent = tangential,optical = center,key = record,crop = fitZoom
        job.run("ゆがみを推定中…") { _ in
            let worker = Task.detached(priority:.userInitiated) {
                var estimate = try a.fit(lines,time:t,size:size,order:order,tangential:tangent,recenter:optical,record:key)
                if crop,let z = try? estimate.profile.fitting(at:t,size:size) {
                    if key || !estimate.profile.zoom.keys.isEmpty { estimate.profile.zoom.set(t,z) }
                    else { estimate.profile.zoom.value = z }
                }
                return estimate
            }
            let estimate = try await withTaskCancellationHandler { try await worker.value } onCancel:{ worker.cancel() }
            try Task.checkCancellation()
            previous = a;result = estimate;lens = estimate.profile;mode = .adjust
            return ""
        }
    }
    private func read() {
        job.perform {
            guard let url = ToolFile.choose(["komalens"]) else { return "" }
            let q = try LensProfile.read(Data(contentsOf:url))
            previous = lens;lens = q;mode = .adjust
            return "レンズの補正値を読み込みました。"
        }
    }
    private func store() {
        job.perform { try ToolFile.save(lens.archive(),"レンズ補正","komalens") ?? "" }
    }
    private func load(_ c:Clip) {
        draft.label = "レンズ補正";initial = c.rig.lens ?? LensProfile()
        lens = initial;version += 1;draft.dirty = false;frame = editor.playhead.clamped(to:c.start...(c.end-1))
        guides = [];active = nil;previous = nil;result = nil;job.status = "";job.failure = ""
    }
    private func apply(_ c:Clip) {
        job.perform {
            try lens.validate()
            var value = c.rig;value.lens = lens == LensProfile() ? nil:lens
            try editor.apply("レンズ補正") { try $0.setRig(c.id,value) }
            initial = lens;draft.dirty = false;return "レンズ補正を反映しました。"
        }
    }
}

private struct LensOverlay:View {
    let grid:Bool
    let guides:[LensProfile.Guide]
    let selected:UUID?
    var body:some View {
        Canvas { ctx,size in
            if grid {
                var path = Path()
                for n in 1..<12 {
                    let x = size.width*Double(n)/12,y = size.height*Double(n)/12
                    path.move(to:CGPoint(x:x,y:0));path.addLine(to:CGPoint(x:x,y:size.height))
                    path.move(to:CGPoint(x:0,y:y));path.addLine(to:CGPoint(x:size.width,y:y))
                }
                ctx.stroke(path,with:.color(.black.opacity(0.36)),lineWidth:1.5)
                ctx.stroke(path,with:.color(.white.opacity(0.67)),lineWidth:0.7)
            }
            for (n,g) in guides.enumerated() {
                let hot = selected == g.id
                var line = Path(),dots = Path()
                let color = hot ? Ink.mark:Color.cyan
                for (i,v) in g.points.enumerated() {
                    let p = CGPoint(x:v.x*size.width,y:v.y*size.height)
                    if i == 0 { line.move(to:p) } else { line.addLine(to:p) }
                    let r:Double = hot ? 3:1
                    dots.addEllipse(in:CGRect(x:p.x-r,y:p.y-r,width:r*2,height:r*2))
                }
                ctx.stroke(line,with:.color(.black.opacity(0.65)),lineWidth:3)
                ctx.stroke(line,with:.color(color),lineWidth:hot ? 2:1)
                ctx.stroke(dots,with:.color(.black),lineWidth:0.8);ctx.fill(dots,with:.color(color))
                if hot,let v = g.points.first {
                    let p = CGPoint(x:v.x*size.width+12,y:v.y*size.height+9)
                    ctx.fill(Path(ellipseIn:CGRect(x:p.x-9,y:p.y-9,width:18,height:18)),with:.color(Ink.mark))
                    ctx.draw(Text(String(n+1)).font(.caption.bold()).foregroundStyle(.black),at:p)
                }
            }
        }
    }
}

