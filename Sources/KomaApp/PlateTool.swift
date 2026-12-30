import KomaCore
import KomaRender
import SwiftUI
import AppKit

struct PlateTool:View {
    enum Pencil:String,CaseIterable { case path = "輪郭",add = "描き足す",remove = "削る" }
    enum Life:String,CaseIterable { case one = "1 コマ",marked = "選択範囲",forward = "以降",all = "全体" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var job = ToolTask()
    @State private var region = RegionEffect()
    @State private var saved = RegionEffect()
    @State private var frame = 0
    @State private var settings = PlatePass.Settings()
    @State private var pencil = Pencil.path
    @State private var life = Life.one
    @State private var brush = 0.055
    @State private var follow = true
    @State private var marked = false
    @State private var place = true
    @State private var preview:CGImage?
    @State private var points = [SIMD2<Float>]()
    @State private var imageVersion = 0
    @State private var result:URL?
    private var p:Project { editor.project }
    private var clip:Clip? { editor.visualTarget }
    private var t:Double { clip.map { $0.designTime(Double(frame-$0.start),fps:p.fps) } ?? 0 }
    private var shape:Contour { region.path.value(at:t) }
    private var before:Project {
        var q = p
        if let clip { q.update(clip.id) { $0.rig.regions.removeAll { $0.id == region.id } } }
        return q
    }
    private var edits:Project {
        var q = p
        if let clip {
            q.update(clip.id) { x in
                x.rig.regions.removeAll { $0.id == region.id }
                var r = region; r.enabled = true; r.mode = .keep
                x.rig.regions.append(r)
            }
        }
        return q
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            if let c = clip,let loc = p.locate(c.id),!p.tracks[loc.track].isLocked {
                HStack {
                    Picker("マスク",selection:Binding(get:{region.id},set:{ id in
                        if let r = c.rig.regions.first(where:{$0.id == id}) { draft.proceed { set(r) } }
                    })) {
                        ForEach(Array(c.rig.regions.enumerated()),id:\.element.id) { i,r in
                            Text("\(i+1) ・ \(r.path.base.shape.rawValue)").tag(r.id)
                        }
                        if !c.rig.regions.contains(where:{ $0.id == region.id }) { Text("新しいマスク").tag(region.id) }
                    }.frame(maxWidth:195)
                    Button("新規") { draft.proceed { add() } }.buttonStyle(QuietButton())
                    Spacer()
                    Picker("保存内容",selection:$settings.output) {
                        ForEach(PlatePass.Output.allCases) { v in Text(v.rawValue).tag(v) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width:370)
                }.disabled(job.working)
                HStack(alignment:.top,spacing:14) {
                    VStack(alignment:.leading,spacing:10) {
                        picture(c)
                        ClipScrubber(clip:c,fps:p.fps,frame:$frame)
                        HStack {
                            Button("編集に戻る") { preview = nil }.buttonStyle(QuietButton()).disabled(preview == nil)
                            Spacer()
                            Button("白黒で確認") { look(c,true) }.buttonStyle(QuietButton())
                            Button("仕上がりを確認") { look(c,false) }.buttonStyle(QuietButton())
                        }
                        ToolHint("輪郭を合わせてから描き足し・削りを使えます。マスクと追跡で作った輪郭も使えます。")
                    }.frame(width:392)
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            drawing(c)
                            output(c)
                        }.padding(.trailing,5)
                    }.frame(height:375)
                }.disabled(job.working)
                HStack {
                    if let result {
                        Button("Finder に表示") { NSWorkspace.shared.activateFileViewerSelecting([result]) }.buttonStyle(QuietButton())
                    }
                    Spacer()
                    Button("マスクだけ反映") { record(c) }.buttonStyle(QuietButton())
                    Button("ProRes 4444 に保存…") { save(c) }.buttonStyle(MarkButton())
                }.disabled(job.working)
                ToolStatus(job)
                    .onAppear { load(c) }
                    .onChange(of:c.id) { load(c) }
                    .onChange(of:region) {
                        draft.label = "マスクの補正";draft.dirty = region != saved
                        preview = nil;imageVersion += 1
                    }
                    .onChange(of:frame) { preview = nil }
                    .onChange(of:settings.output) { preview = nil }
            } else {
                ToolHint("映像クリップを 1 つ選択してください。元の素材を残して補正用の映像を作ります。")
            }
        }
    }

    @ViewBuilder private func picture(_ c:Clip) -> some View {
        ZStack {
            Color.black
            if let preview {
                Image(decorative:preview,scale:1).resizable().scaledToFit()
            } else {
                ZStack {
                    ToolStill(project:before,frame:frame,pixels:880,version:imageVersion)
                    if pencil != .path { ToolStill(project:edits,frame:frame,pixels:880,version:imageVersion).opacity(0.62) }
                }.aspectRatio(p.settings.aspect,contentMode:.fit)
                    .overlay {
                        if pencil == .path {
                            ContourHandles(shape:Binding(get:{shape},set:{ s in
                                if region.path.keys.isEmpty && region.path.track == nil { region.path.base = s }
                                else { region.path.record(s,at:t) }
                            }))
                        } else { surface(c) }
                    }
            }
        }.frame(width:392,height:254).clipShape(RoundedRectangle(cornerRadius:6))
    }
    private func surface(_ c:Clip) -> some View {
        GeometryReader { geom in
            let w = max(1,geom.size.width), h = max(1,geom.size.height)
            let color = pencil == .remove ? Color.red : Ink.mark
            ZStack(alignment:.topLeading) {
                Color.clear
                Path { path in
                    for (i,p) in points.enumerated() {
                        let pt = CGPoint(x:Double(p.x)*w,y:Double(p.y)*h)
                        if i == 0 { path.move(to:pt) } else { path.addLine(to:pt) }
                    }
                }.stroke(color.opacity(0.75),style:StrokeStyle(lineWidth:brush*min(w,h),lineCap:.round,lineJoin:.round))
            }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { gesture in
                let point = SIMD2(Float(min(1,max(0,gesture.location.x/w))),Float(min(1,max(0,gesture.location.y/h))))
                if points.count < 16000,points.last != point { points.append(point) }
            }.onEnded { _ in finishStroke(c) })
        }
    }

    private func finishStroke(_ c:Clip) {
        defer { points = [] }
        guard !points.isEmpty else { return }
        var start:Double?,end:Double?
        switch life {
        case .one: start = t-0.01/Double(p.fps);end = t+0.99/Double(p.fps)
        case .all: break
        case .forward: start = t-0.01/Double(p.fps)
        case .marked:
            guard let r = editor.cutRange,r.contains(frame) else { job.failure = "イン点とアウト点の間に移動してください。";return }
            start = c.designTime(Double(r.lowerBound-c.start)-0.01,fps:p.fps)
            end = c.designTime(Double(r.upperBound-c.start)-0.01,fps:p.fps)
        }
        let b = follow ? shape.bounds : .full
        let dots = points.map { p in SIMD2<Float>((p.x-Float(b.x))/Float(b.w),(p.y-Float(b.y))/Float(b.h)) }
        let stroke = MaskStroke(points:dots,diameter:brush,subtract:pencil == .remove,follow:follow,from:start,until:end)
        var r = region
        r.strokes = (r.strokes ?? []) + [stroke]
        guard r.validPainting else { job.failure = "ブラシの点が多すぎるか、輪郭の大きさが不足しています。";return }
        region = r
    }


    @ViewBuilder private func drawing(_ c:Clip) -> some View {
        ToolBlock("マスク補正") {
            Picker("操作",selection:$pencil) {
                ForEach(Pencil.allCases,id:\.self) { x in Text(x.rawValue).tag(x) }
            }.labelsHidden().pickerStyle(.segmented).onChange(of:pencil) { imageVersion += 1;preview = nil }
            if pencil == .path {
                Picker("形",selection:Binding(get:{shape.shape},set:{ mode in
                    region.path = AnimatedContour(Contour(mode,rect:shape.bounds))
                })) {
                    ForEach(Contour.Shape.allCases,id:\.self) { x in Text(x.rawValue).tag(x) }
                }.disabled(region.path.track != nil || !region.path.keys.isEmpty)
                HStack {
                    Button("前へ追跡") { track(c,backward:true) }.buttonStyle(QuietButton()).disabled(frame <= c.start)
                    Button("後へ追跡") { track(c,backward:false) }.buttonStyle(QuietButton()).disabled(frame >= c.end-1)
                    Button("解除") { region.path = AnimatedContour(shape) }.buttonStyle(QuietButton())
                        .disabled(region.path.track == nil && region.path.keys.isEmpty)
                }
                if let trail = region.path.track { ToolHint("追跡 \(trail.points.count) コマ ・ 要確認 \(trail.points.filter{$0.confidence < 0.5}.count) コマ") }
            } else {
                Picker("期間",selection:$life) { ForEach(Life.allCases,id:\.self) { x in Text(x.rawValue).tag(x) } }
                StudioSlider("太さ",$brush,0.002...0.45,step:0.002,percent:true)
                Toggle("輪郭の移動に追従",isOn:$follow)
            }
            if let list = region.strokes,!list.isEmpty {
                HStack {
                    Text("ブラシ \(list.count) 本").foregroundStyle(Ink.dim)
                    Spacer()
                    Button("1 本戻す") { region.strokes?.removeLast() }.buttonStyle(QuietButton())
                }
            }
            StudioSlider("ぼかし",$region.feather,0...0.16,step:0.001,percent:true)
            StudioSlider("拡張",$region.expand,-0.1...0.1,step:0.001,percent:true)
            StudioSlider("輪郭強調",Binding(get:{region.edgeContrast ?? 0},set:{region.edgeContrast = $0}),0...1,percent:true)
            if shape.shape == .subject { Toggle("被写体が見つからない時は停止",isOn:$settings.strict) }
        }
    }

    @ViewBuilder private func output(_ c:Clip) -> some View {
        ToolBlock("出力と配置") {
            if settings.output == .repair {
                Stepper("前後 \(settings.radius) コマ",value:$settings.radius,in:0...60)
                if let cap = try? pass(c).radius, cap != settings.radius { ToolHint("この解像度ではメモリ使用量を抑えるため前後 \(cap) コマで処理します。") }
                Toggle("カメラの平行移動を補正",isOn:$settings.align)
                Toggle("明るさを合わせる",isOn:$settings.lighting)
                StudioSlider("保護幅",$settings.protect,0...0.1,step:0.001,percent:true)
                HStack {
                    Button("背景の静止画…") { if let u = ToolFile.choose(["png","tiff","jpg","jpeg","heic"]) { settings.clean = u;preview = nil } }.buttonStyle(QuietButton())
                    if let url = settings.clean {
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Button("外す") { settings.clean = nil;preview = nil }.buttonStyle(.plain)
                    }
                }
                ToolHint("参照画像は同じ画角・画面比で用意します。画像がない場合は前後の映像から選び、隠れ続ける部分は周辺の色で補間します。")
            } else {
                Toggle("マスクを反転",isOn:$region.inverse)
            }
            if settings.output != .matte,editor.cutRange?.overlaps(c.range) == true {
                Toggle("選んだ範囲だけ",isOn:$marked)
            }
            if settings.output != .cutout {
                Toggle(settings.output == .matte ? "マットとして接続" : "修復レイヤーを追加",isOn:$place)
                ToolHint("自動配置すると元のマスクを残して効果をオフにします。")
            } else { ToolHint("透過映像を素材に登録します。音声は元のクリップに残ります。") }
        }
        .onChange(of:settings.radius) { preview = nil }
        .onChange(of:settings.align) { preview = nil }
        .onChange(of:settings.lighting) { preview = nil }
        .onChange(of:settings.protect) { preview = nil }
    }

    private func set(_ r:RegionEffect) {
        region = r;saved = r;preview = nil;draft.dirty = false;pencil = .path
    }
    private func add() {
        var r = RegionEffect();r.mode = .keep;r.feather = 0.005
        set(r)
    }
    private func load(_ c:Clip) {
        if let r = c.rig.regions.first { set(r) } else { add() }
        frame = min(max(c.start,editor.playhead),c.end-1)
    }
    private func withMask(_ target:inout Project,_ c:Clip,_ r:RegionEffect) throws {
        target.update(c.id) { current in
            if let i = current.rig.regions.firstIndex(where:{$0.id == r.id}) { current.rig.regions[i] = r }
            else { current.rig.regions.append(r) }
        }
        try target.validateLayers()
    }
    private func record(_ c:Clip) {
        job.perform {
            var r = region;r.enabled = true
            try editor.apply("マスクの補正") { try withMask(&$0,c,r) }
            set(r)
            return "マスクを反映しました。"
        }
    }
    private func pass(_ c:Clip) throws -> PlatePass {
        var s = settings
        s.work = marked && s.output != .matte ? editor.cutRange : nil
        return try PlatePass(p,clipID:c.id,region:region,settings:s)
    }
    private func track(_ c:Clip,backward:Bool) {
        let target = region, start = frame,end = backward ? c.start : c.end-1
        job.run("マスクを追跡中") { progress in
            var source = p
            try withMask(&source,c,target)
            let path = try await RegionTracker.track(source,clipID:c.id,regionID:target.id,from:start,through:end,progress:progress)
            try Task.checkCancellation()
            let at = c.designTime(Double(start-c.start),fps:p.fps)
            let old = target.path.track?.points.filter { backward ? $0.seconds > at : $0.seconds < at } ?? []
            var v = target.path
            if old.isEmpty { v.base = target.path.value(at:at) }
            v.track = MotionTrail(old+path.points)
            v.keys.removeAll { backward ? $0.seconds <= at : $0.seconds >= at }
            if !v.keys.isEmpty { v.record(target.path.value(at:at),at:at) }
            region.path = v;frame = end
            return "追跡した \(path.points.count) コマを確認してください。"
        }
    }
    private func look(_ c:Clip,_ mask:Bool) {
        let at = frame
        job.run("確認画像を作成中") { _ in
            let image = try await pass(c).preview(at:at,showMask:mask)
            try Task.checkCancellation()
            preview = image;return ""
        }
    }
    private func save(_ c:Clip) {
        guard let output = ToolFile.destination(c.name+"・"+settings.output.rawValue,"mov") else { return }
        let rev = editor.revision, target = region
        result = nil
        job.run("透過映像を作成中") { progress in
            let v = try pass(c)
            let rendered = try await v.write(to:output,progress:progress)
            result = output
            guard editor.revision == rev else { throw StudioError("編集内容が変わりました。映像だけを保存しました。") }
            try editor.apply("マスクと修復レイヤー") { project in
                var inactive = target
                if !c.rig.regions.contains(where:{$0.id == target.id}) { inactive.enabled = false }
                try withMask(&project,c,inactive)
                try v.install(rendered,in:&project,place:place)
            }
            saved = region;draft.dirty = false
            let message = rendered.unmatched > 0 ? " 被写体を特定できなかった \(rendered.unmatched) コマに輪郭を使用しました。" : ""
            return "\(rendered.range.count) コマを保存しました。" + (rendered.fallback > 0 ? " 時間方向の参照なし \(rendered.fallback) コマ。" : "") + message
        }
    }
}

