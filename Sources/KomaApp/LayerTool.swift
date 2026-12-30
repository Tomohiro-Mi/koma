import KomaCore
import KomaRender
import SwiftUI

struct LayerTool: View {
    enum Tab:String,CaseIterable { case mask = "マスク",pin = "四隅",layers = "レイヤー",motion = "式と反復" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var changes
    @State private var cameraFit:CameraMatch.Report?
    @State private var matched:Scene3D?
    @State private var replacing:UUID?
    @State private var reference = StageFixture.Plane(AnimatedContour(Contour(.box,rect:.full)))
    @State private var initial:LayerRig?
    @Environment(\.dismiss) private var dismiss
    @State private var rig = LayerRig()
    @State private var job = ToolTask()
    @State private var frame = 0
    @State private var selected:UUID?
    @State private var tab:Tab
    @State private var original = false
    @State private var playingDraft = false
    @State private var handles = true
    @State private var method = RegionTracker.Method.subject
    @State private var cursor = 0
    @State private var channel = Modulation.Channel.x
    @State private var formula = "value + 0.08*sin(2*pi*time)"
    @State private var finishAtOut = false
    @State private var showPlate = false
    @State private var weakPins = [Int]()

    init(_ initial:Tab = .mask) { _tab = State(initialValue:initial) }
    private var p:Project { editor.project }
    private var clip:Clip? { editor.visualTarget }
    private var time:Double { clip.map { $0.designTime(Double(frame-$0.start),fps:p.fps) } ?? 0 }
    private var regionIndex:Int? { rig.regions.firstIndex(where:{ $0.id == selected }) ?? rig.regions.indices.first }
    private var layerOptions:[Clip] {
        var keys = Set<UUID>()
        return p.videoTracks.filter { !$0.isHidden }.flatMap(\.clips).filter { c in
            if case .adjustment = c.content { return false }
            return c.layerKey != clip?.layerKey && c.isEnabled && clip?.range.overlaps(c.range) == true && keys.insert(c.layerKey).inserted
        }
    }
    private var path:AnimatedContour? {
        get {
            if tab == .pin { return rig.warp }
            if tab == .mask,let i = regionIndex { return rig.regions[i].path }
            return nil
        }
        nonmutating set {
            if tab == .pin { rig.warp = newValue }
            if tab == .mask,let i = regionIndex,let newValue { rig.regions[i].path = newValue }
        }
    }
    private var draft:Project {
        var copy = p
        if !original,let clip { copy.update(clip.id) { applyDraft(&$0) } }
        if tab == .pin && showPlate,let clip,let loc = copy.locate(clip.id) {
            for i in copy.tracks.indices where i >= loc.track && copy.tracks[i].kind == .video { copy.tracks[i].isHidden = true }
        }
        return copy
    }
    var body:some View {
        if let c = clip,let loc = p.locate(c.id), !p.tracks[loc.track].isLocked {
            HStack {
                Picker("操作",selection:$tab) {
                    ForEach(Tab.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:395)
                Spacer()
                Text(c.name.isEmpty ? "映像レイヤー" : c.name).lineLimit(1).foregroundStyle(Ink.dim)
            }.disabled(job.working)
            HStack(alignment:.top,spacing:15) {
                VStack(alignment:.leading,spacing:10) {
                    ZStack {
                        Color.black
                        DraftPreview(project:draft,frame:frame,pixels:920,version:cursor,range:c.range,onActive:{ playingDraft = $0 })
                            .aspectRatio(p.settings.aspect,contentMode:.fit)
                            .overlay {
                                if !playingDraft && handles && !original && matched == nil,let path {
                                    let shown = path.value(at:time)
                                    ContourHandles(shape:Binding(get:{shown},set:{ move($0) }),perspective:tab == .pin,editing:!job.working)
                                }
                            }
                    }.clipShape(RoundedRectangle(cornerRadius:7)).frame(maxHeight:318)
                    ClipScrubber(clip:c,fps:p.fps,frame:$frame)
                    HStack {
                        Toggle("変更前",isOn:$original)
                        if path != nil { Toggle("輪郭",isOn:$handles) }
                        Spacer()
                        Button("元に戻す") { load(c) }.buttonStyle(QuietButton()).disabled(job.working)
                    }
                    if matched == nil,let path { keys(path,c) }
                    if tab == .mask, let i = regionIndex {
                        ToolHint(rig.regions[i].path.base.shape == .bezier ? "点をダブルクリックで曲線に。右クリックで点を増減し、水色のハンドルで曲げます。" : "白い角をドラッグして大きさを、中心の印で位置を調整します。")
                    }
                    Spacer(minLength:0)
                }.frame(maxWidth:.infinity,alignment:.top)
                ScrollView {
                    VStack(alignment:.leading,spacing:11) {
                        switch tab {
                        case .mask: masks(c)
                        case .pin: pins
                        case .layers: layers
                        case .motion: motion
                        }
                    }.disabled(job.working)
                }.frame(width:274)
            }
            HStack {
                ToolStatus(job)
                Spacer()
                Button("適用して閉じる") {
                    job.perform {
                        try editor.apply("マスクとレイヤー") { project in
                            var edited = c
                            applyDraft(&edited)
                            try project.setRig(c.id,edited.rig)
                            if let scene = edited.scene,matched != nil { project.update(c.id) { $0.scene = scene } }
                        }
                        changes.dirty = false
                        editor.playback.seek(frame)
                        dismiss()
                        return ""
                    }
                }.buttonStyle(MarkButton()).disabled(job.working)
            }
            .onAppear { load(c) }
            .onChange(of:rig) { changed() }
            .onChange(of:matched) { changed() }
            .onChange(of:tab) { cursor += 1 }
            .onChange(of:showPlate) { cursor += 1 }
            .onChange(of:c.id) { load(c);weakPins = [] }
            .onChange(of:original) { cursor += 1 }
            .onChange(of:channel) { loadFormula() }
        } else { ToolHint("ロックしていない映像トラックでクリップを 1 つ選んでください。"); Spacer() }
    }

    private func applyDraft(_ c:inout Clip) {
        var layer = rig
        if let matched { layer.warp = nil;c.scene = matched }
        c.rig = layer
    }
    private func changed() {
        cursor += 1
        changes.label = "レイヤーの設定"
        changes.dirty = initial != nil && (rig != initial || matched != nil)
    }
    private func load(_ c:Clip) {
        initial = c.rig;cameraFit = nil;matched = nil;replacing = nil
        rig = c.rig; selected = rig.regions.first?.id
        frame = editor.playhead.clamped(to:c.start...(c.end-1)); original = false
        loadFormula(); job.failure = ""; job.status = ""
    }
    private func move(_ shape:Contour) {
        guard var a = path else { return }
        if a.keys.isEmpty && a.track == nil { a.base = shape } else { a.record(shape,at:time) }
        path = a
    }
    private func keys(_ value:AnimatedContour,_ c:Clip) -> some View {
        let key = value.keys.firstIndex { abs($0.seconds-time) < 0.00001 }
        return HStack(spacing:6) {
            Button(key == nil ? "◇ キーを打つ" : "◆ キーを外す") {
                var a = value
                if let key { a.keys.remove(at:key) } else { a.record(a.value(at:time),at:time) }
                path = a
            }.buttonStyle(QuietButton(isOn:key != nil))
            Text("\(value.keys.count) 点").font(.caption).foregroundStyle(Ink.dim)
            Spacer()
            let before = value.keys.last(where:{ $0.seconds < time-0.00001 })
            let next = value.keys.first(where:{ $0.seconds > time+0.00001 })
            IconButton(symbol:"chevron.left",name:"前の形状キー",isEnabled:before != nil) { if let before { go(before.seconds,c) } }
            IconButton(symbol:"chevron.right",name:"次の形状キー",isEnabled:next != nil) { if let next { go(next.seconds,c) } }
        }.disabled(job.working)
    }
    private func go(_ t:Double,_ c:Clip) {
        frame = (c.start+p.frames(t-(c.designOffset ?? 0))).clamped(to:c.start...(c.end-1))
    }
    @ViewBuilder private func masks(_ c:Clip) -> some View {
        ToolBlock("範囲と処理") {
            if !rig.regions.isEmpty {
                ForEach(Array(rig.regions.enumerated()),id:\.element.id) { i,region in
                    HStack {
                        Button { selected = region.id } label:{
                            Text("\(i+1)　\(region.mode.rawValue)").lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                        }.buttonStyle(QuietButton(isOn:i == regionIndex))
                        IconButton(symbol:region.enabled ? "eye" : "eye.slash",name:"有効・無効") {
                            if let k = rig.regions.firstIndex(where:{ $0.id == region.id }) { rig.regions[k].enabled.toggle() }
                        }
                        IconButton(symbol:"trash",name:"この処理を外す") { rig.regions.removeAll { $0.id == region.id }; selected = rig.regions.first?.id }
                    }
                }
            }
            HStack {
                Button("＋ マスクを追加") {
                    let r = RegionEffect(); rig.regions.append(r); selected = r.id; original = false
                }.buttonStyle(QuietButton()).disabled(rig.regions.count >= 32)
                Spacer()
                if let i = regionIndex {
                    IconButton(symbol:"arrow.up",name:"先に処理",isEnabled:i > 0) { rig.regions.swapAt(i,i-1) }
                    IconButton(symbol:"arrow.down",name:"後に処理",isEnabled:i+1 < rig.regions.count) { rig.regions.swapAt(i,i+1) }
                }
            }
        }
        if let i = regionIndex {
            RegionEditor(region:Binding(get:{ rig.regions.indices.contains(i) ? rig.regions[i] : RegionEffect() },set:{ if rig.regions.indices.contains(i) { rig.regions[i] = $0 } }))
            trackControls(c,i)
        } else { ToolHint("ぼかし・モザイク・周囲からの補完・切り抜きなど、複数の処理を上から順に重ねられます。") }
    }
    private func trackControls(_ c:Clip,_ i:Int) -> some View {
        ToolBlock("マスクを追跡") {
            Picker("方式",selection:$method) {
                ForEach(RegionTracker.Method.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if let r = editor.cutRange,r.contains(frame) {
                Toggle("選んだ範囲内を追跡",isOn:$finishAtOut)
            }
            HStack {
                Button("前へ追跡") { track(c,i,backward:true) }.buttonStyle(QuietButton()).disabled(frame <= c.start)
                Button("後へ追跡") { track(c,i) }.buttonStyle(MarkButton()).disabled(frame >= c.end-1)
                Spacer()
                Button("解除") {
                    let frozen = rig.regions[i].path.value(at:time)
                    rig.regions[i].path = AnimatedContour(frozen)
                }.buttonStyle(QuietButton()).disabled(rig.regions[i].path.track == nil)
            }
            if let path = rig.regions[i].path.track {
                let weak = path.points.filter { $0.confidence < 0.5 }
                Text("\(path.points.count) 点　要確認 \(weak.count) 点").monospacedDigit()
                if !weak.isEmpty {
                    Button("次の要確認コマへ") {
                        if let p = weak.first(where:{ $0.seconds > time+0.0001 }) ?? weak.first { go(p.seconds,c) }
                    }.buttonStyle(QuietButton())
                }
            }
            ToolHint("輪郭を動かすと補正キーが付きます。顔を隠す場合は全コマを確認してください。")
        }
    }
    private func track(_ c:Clip,_ i:Int,backward:Bool = false) {
        let r = rig.regions[i], start = frame, before = time
        let part = finishAtOut && editor.cutRange?.contains(frame) == true ? editor.cutRange : nil
        let last = backward ? max(c.start,part?.lowerBound ?? c.start) : min(c.end-1,(part?.upperBound ?? c.end)-1)
        var copy = p
        copy.update(c.id) { $0.rig = rig }
        let input = copy
        job.run("範囲の動きを追跡中") { progress in
            try input.validateLayers()
            let found = try await RegionTracker.track(input,clipID:c.id,regionID:r.id,from:start,through:last,method:method,progress:progress)
            try Task.checkCancellation()
            let end = c.designTime(Double(last-c.start),fps:p.fps)
            let replace = min(before,end)...max(before,end)
            let old = r.path.track?.points.filter { !replace.contains($0.seconds) } ?? []
            var a = r.path
            if old.isEmpty { a.base = r.path.value(at:before) }
            a.track = MotionTrail(old + found.points)
            a.keys.removeAll { replace.contains($0.seconds) }
            if !a.keys.isEmpty { a.record(r.path.value(at:before),at:before) }
            rig.regions[i].path = a; original = false
            frame = last
            return "\(found.points.count) コマの位置を保存しました。途中のずれは輪郭を動かして補正できます。"
        }
    }
    @ViewBuilder private var pins:some View {
        if let c = clip,let scene = c.scene {
            if let result = cameraFit { matchSummary(c,result) }
            else {
                if let saved = scene.stage.rig.active(at:time),let plane = saved.plane,rig.warp == nil {
                    Button("推定に使った四隅を再調整") {
                        replacing = saved.id;reference = plane;rig.warp = plane.path;showPlate = true
                    }.buttonStyle(QuietButton())
                }
                pinControls
                if let warp = rig.warp { matchInput(c,scene,warp) }
            }
        } else { pinControls }
    }
    private var pinControls:some View {
        ToolBlock("四隅を合わせる") {
            Toggle("遠近変形",isOn:Binding(get:{rig.warp != nil},set:{ rig.warp = $0 ? AnimatedContour(Contour(.box,rect:.full)) : nil }))
            ToolHint("四隅の白い点を動かして、撮影したスクリーンや看板の角に合わせます。初めにキーを打つと、後のコマでも位置を変えられます。")
            if rig.warp != nil {
                Button("中央に縮めて始める") { move(Contour(.box,rect:UnitRect(0.1,0.1,0.8,0.8))) }.buttonStyle(QuietButton())
                Button("四隅を初期化") { rig.warp = AnimatedContour(Contour(.box,rect:.full)); weakPins = [] }.buttonStyle(QuietButton())
                if let c = clip {
                    Divider()
                    Text("背景の面を追跡").fontWeight(.semibold)
                    Toggle("はめ込む絵を隠して角を調整",isOn:$showPlate)
                    ToolHint("下のトラックに映った看板など、模様のある平面を囲みます。動きに合わせて四隅のキーを作ります。")
                    if editor.cutRange?.contains(frame) == true { Toggle("選んだ範囲内を追跡",isOn:$finishAtOut) }
                    HStack {
                        Button("前へ追跡") { pin(c,backward:true) }.buttonStyle(QuietButton()).disabled(frame <= c.start)
                        Button("後へ追跡") { pin(c,backward:false) }.buttonStyle(MarkButton()).disabled(frame >= c.end-1)
                    }
                    if !weakPins.isEmpty {
                        Button("要確認 \(weakPins.count) コマ ・ 次へ") {
                            frame = weakPins.first(where:{$0 > frame}) ?? weakPins[0]
                        }.buttonStyle(QuietButton())
                    }
                }
            }
        }
    }

    private func matchSummary(_ c:Clip,_ result:CameraMatch.Report) -> some View {
        ToolBlock("3D カメラの確認") {
            Text("\(result.count) 点・四隅のずれ \(result.rms,specifier:"%.2f") px")
            ToolHint("作品サイズでの再投影誤差です。位置が合わない場合は、縦横比・画角・四隅を調整してください。",warning:result.rms > 3)
            Button("最大のずれ \(result.worst,specifier:"%.2f") px へ") {
                frame = (c.start+p.frames(result.worstTime-(c.designOffset ?? 0))).clamped(to:c.start...(c.end-1))
            }.buttonStyle(QuietButton())
            Button("四隅の調整に戻る") { matched = nil;cameraFit = nil;showPlate = true }.buttonStyle(QuietButton())
            ToolHint("適用すると、平面の変形を 3D カメラに置き換えます。元の四隅はカメラ内に保存されます。")
        }
    }
    private func matchInput(_ clip:Clip,_ scene:Scene3D,_ warp:AnimatedContour) -> some View {
        ToolBlock("平面から 3D カメラを推定") {
            ToolHint("実物の長方形を左上から時計回りに囲みます。面の中心を X・Y または X・Z の原点として、3D の単位で実際の縦横比を指定します。")
            Picker("基準",selection:$reference.placement) {
                ForEach(StageFixture.Plane.Placement.allCases,id:\.self) { v in Text(v.rawValue).tag(v) }
            }.pickerStyle(.segmented)
            StudioSlider("横幅",$reference.width,0.05...20)
            StudioSlider("高さ",$reference.height,0.05...20)
            StudioSlider(reference.placement == .floor ? "床 Y":"壁 Z",$reference.offset,-10...10)
            StudioSlider("縦画角",$reference.angle,5...145,step:0.1)
            Button("角の傾きから画角を概算") {
                job.perform {
                    reference.path = warp
                    reference.angle = try CameraMatch.estimateAngle(reference,aspect:p.settings.aspect)
                    return "画角を概算しました。撮影時の画角がわかる場合はその値を指定します。"
                }
            }.buttonStyle(QuietButton())
            if !scene.stage.rig.cuts.isEmpty {
                ToolHint("既存のカメラ切替点より後は、切替先のカメラが優先されます。",warning:true)
            }
            Button("3D で構図を確認") {
                reference.path = warp
                let plane = reference,id = replacing,size = p.settings.size
                job.run("カメラの位置と向きを推定中") { progress in
                    let task = Task.detached(priority:.userInitiated) { try CameraMatch.fit(plane,size:size,replacing:id,progress:progress) }
                    let result = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{task.cancel()})
                    try Task.checkCancellation()
                    matched = try result.applying(to:scene)
                    cameraFit = result;showPlate = false;original = false
                    return "3D スタジオでカメラのキーを個別に調整できます。"
                }
            }.buttonStyle(MarkButton())
        }
    }

    private func pin(_ c:Clip,backward:Bool) {
        guard let warp = rig.warp else { return }
        let part = finishAtOut && editor.cutRange?.contains(frame) == true ? editor.cutRange : nil
        let end = backward ? max(c.start,part?.lowerBound ?? c.start) : min(c.end-1,(part?.upperBound ?? c.end)-1)
        let start = frame, source = p
        job.run("背景の面を追跡中") { progress in
            let result = try await PlanarTracker.pin(source,insert:c.id,outline:warp,from:start,through:end,progress:progress)
            try Task.checkCancellation()
            rig.warp = result.warp;weakPins = result.weak;frame = end;showPlate = false;original = false
            return "\(result.count) コマを追跡 ・ 特徴点の平均誤差 \(String(format:"%.2f",result.residual)) px（解析時）"
        }
    }
    private func option(_ c:Clip) -> String {
        Timecode.smpte(c.start,fps:p.fps)+"　"+(c.name.isEmpty ? "映像" : c.name)
    }
    @ViewBuilder private var layers:some View {
        ToolBlock("トラックマット") {
            Picker("参照",selection:Binding(get:{ rig.matte?.source },set:{ key in
                if let key { rig.matte = LayerMatte(key) } else { rig.matte = nil }
            })) {
                Text("なし").tag(UUID?.none)
                ForEach(layerOptions) { c in Text(option(c)).tag(Optional(c.layerKey)) }
            }
            if rig.matte != nil {
                Picker("使う値",selection:Binding(get:{rig.matte?.mode ?? .alpha},set:{rig.matte?.mode = $0})) {
                    ForEach(MatteMode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("参照元を単独では表示しない",isOn:Binding(get:{rig.matte?.hideSource ?? false},set:{ rig.matte?.hideSource = $0 }))
            }
            ToolHint("重なるタイトル・映像の不透明度や明るさで、このレイヤーを切り抜きます。参照がないコマのマットは透明です。")
        }
        ToolBlock("親の動きにつなぐ") {
            Picker("親",selection:Binding(get:{rig.parent?.source},set:{key in
                if let key { rig.parent = RigLink(key) } else { rig.parent = nil }
            })) {
                Text("なし").tag(UUID?.none)
                ForEach(layerOptions) { c in Text(option(c)).tag(Optional(c.layerKey)) }
            }
            if let link = rig.parent,let parent = layerOptions.first(where:{ $0.layerKey == link.source }) {
                Picker("動き",selection:Binding(get:{rig.parent?.relation ?? .transform},set:{rig.parent?.relation = $0})) {
                    ForEach(RigLink.Relation.allCases,id:\.self) { v in
                        Text(v.rawValue).tag(v).disabled((v == .track || v == .center) && parent.rig.regions.isEmpty)
                    }
                }
                if link.relation == .track || link.relation == .center {
                    Picker("マスク",selection:Binding(get:{rig.parent?.region ?? parent.rig.regions.first?.id},set:{rig.parent?.region = $0})) {
                        ForEach(Array(parent.rig.regions.enumerated()),id:\.element.id) { i,r in
                            Text("\(i+1)　\(r.mode.rawValue)").tag(Optional(r.id))
                        }
                    }
                }
            }
            ToolHint("追跡に合わせる場合は親にマスクを作成します。追跡だけ使うときは、マスクの目の印をオフにします。")
        }
    }
    private func loadFormula() {
        formula = rig.formulas.first(where:{ $0.channel == channel })?.source ?? "value"
    }
    @ViewBuilder private var motion:some View {
        ToolBlock("値に式を適用") {
            Picker("動かす値",selection:$channel) {
                ForEach(Modulation.Channel.allCases,id:\.self) { k in
                    Text((rig.formulas.contains(where:{ $0.channel == k }) ? "● " : "") + k.rawValue).tag(k)
                }
            }
            Menu("式の例を挿入") {
                Button("左右に往復") { example(.x,"value + 0.1*sin(2*pi*time/3)") }
                Button("揺らす") { example(.y,"wiggle(4,0.02)") }
                Button("一定の回転") { example(.angle,"value + 90*time") }
                Button("拍で拡大") { example(.scale,"value*(1+beat*0.16)") }
                Button("滑らかに現れる") { example(.opacity,"value*ease(0,1,time/0.45)") }
                Button("描画を繰り返す") { example(.draw,"pingpong(time,1)") }
            }
            TextField("式",text:$formula,axis:.vertical).font(.system(size:12,design:.monospaced)).lineLimit(2...5)
            HStack {
                Button("式を外す") { rig.formulas.removeAll { $0.channel == channel }; loadFormula() }.buttonStyle(QuietButton())
                Spacer()
                Button("式を反映") {
                    job.perform {
                        _ = try MotionExpression(formula)
                        rig.formulas.removeAll { $0.channel == channel }
                        rig.formulas.append(Modulation(channel,formula))
                        return "\(channel.rawValue) の式を反映しました。"
                    }
                }.buttonStyle(MarkButton())
            }
            ToolHint("value は元の値、time は秒、progress は進み具合、beat は拍の強さです。式を反映してからレイヤーに適用します。")
            StudioSlider("シャッター",$rig.shutter,0...2,step:0.05)
            ToolHint("1 で 1 フレーム分の動きを重ねます。0 でモーションブラーを切ります。")
        }
        ToolBlock("レイヤーの反復") {
            Stepper("自分を含めて \(rig.repeatLayer.copies) 枚",value:$rig.repeatLayer.copies,in:1...64)
            StudioSlider("横間隔",$rig.repeatLayer.dx,-1...1)
            StudioSlider("縦間隔",$rig.repeatLayer.dy,-1...1)
            StudioSlider("回転",$rig.repeatLayer.rotation,-180...180,step:1)
            StudioSlider("倍率",$rig.repeatLayer.scale,0.1...2)
            StudioSlider("濃さ",$rig.repeatLayer.opacity,0...1)
        }
    }
    private func example(_ kind:Modulation.Channel,_ value:String) {
        channel = kind
        formula = value
        rig.formulas.removeAll { $0.channel == kind }
        rig.formulas.append(Modulation(kind,value))
    }
}

private struct RegionEditor: View {
    @Binding var region:RegionEffect
    var body:some View {
        ToolBlock("選んだマスク") {
            Picker("形",selection:Binding(get:{region.path.base.shape},set:{ shape in
                func change(_ c:Contour) -> Contour {
                    if shape == .bezier { var b = c; b.shape = shape; return b }
                    return Contour(shape,rect:c.bounds)
                }
                region.path.base = change(region.path.base)
                for i in region.path.keys.indices { region.path.keys[i].contour = change(region.path.keys[i].contour) }
            })) {
                ForEach(Contour.Shape.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            if region.path.base.shape == .subject {
                ToolHint("中心の被写体を Mac で切り抜きます。検出できないコマでは楕円の範囲を使います。")
            }
            Picker("処理",selection:$region.mode) {
                ForEach(RegionEffect.Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("内側と外側を反転",isOn:$region.inverse)
            StudioSlider("ぼかし幅",$region.feather,0...0.3,step:0.001)
            StudioSlider("境界",$region.expand,-0.1...0.1,step:0.001)
            switch region.mode {
            case .patch:
                StudioSlider("参照 X",$region.patchX,-1...1)
                StudioSlider("参照 Y",$region.patchY,-1...1)
            case .keep,.erase: EmptyView()
            case .fill:
                ToolHint("周辺の色から補完します。複雑な模様は「複製で修復」で参照先を指定してください。")
            default: StudioSlider("強さ",$region.amount,0...1,percent:true)
            }
        }
    }
}
