import SwiftUI
import KomaCore
import KomaRender

struct TimeMapTool:View {
    @Environment(Editor.self) private var editor
    var body:some View {
        let p = editor.project
        if let c = editor.single ?? editor.visualTarget,let m = p.mediaItem(for:c),
           !c.isFrozen,m.kind != .photo,m.duration > 0 {
            RemapPanel(clip:c,item:m,fps:p.fps,playhead:editor.playhead).id(c.id)
        } else {
            ToolBlock("動画か音声を 1 つ選択") {
                ToolHint("動きの速さを自由に変えられます。映像を途中で止める、音と一緒に巻き戻す、見せ場だけを繰り返すといった編集にも使えます。")
            }
        }
    }
}

private struct RemapSettings:Equatable {
    var knots:[TimeMap.Knot]
    var frames:Int
    var backwards:Bool
    var follow:Bool
    var smooth:Bool
    var exclusive:Bool
    init(_ c:Clip,_ m:MediaItem,_ fps:FrameRate) {
        knots = c.remapKeys(fps:fps)
        for i in knots.indices { knots[i].source = knots[i].source.clamped(to:0...m.duration) }
        frames = c.duration;backwards = c.timeMap?.reverseSound ?? !c.isReversed
        follow = c.audio.patch.varispeed;smooth = c.isSmooth
        exclusive = c.timeMap?.exclusiveOut ?? c.isReversed
    }
    func apply(_ p:inout Project,id:UUID) throws {
        try p.setTimeMap(id,knots:knots,frames:frames,reverseSound:backwards,varispeed:follow,smooth:smooth,exclusiveOut:exclusive)
    }
}
private struct RemapStyle:Codable {
    var curve:TimeMap
    var follow:Bool
    var smooth:Bool
    var duration:Double
    init(_ options:RemapSettings,fps:FrameRate) throws {
        let map = try TimeMap(options.knots)
        let knots = options.knots.map { knot -> TimeMap.Knot in
            var k = knot;k.source = map.span > 1e-9 ? (k.source-map.minimum)/map.span:0
            return k
        }
        curve = try TimeMap(knots)
        curve.reverseSound = options.backwards;curve.exclusiveOut = options.exclusive
        smooth = options.smooth;follow = options.follow;duration = Double(options.frames)/Double(fps)
    }
}
private struct RemapPanel:View {
    let clip:Clip
    let item:MediaItem
    let fps:FrameRate
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var config:RemapSettings
    @State private var base:RemapSettings
    @State private var selected = 0
    @State private var local:Int
    @State private var version = 0
    @State private var fit = true
    @State private var snap = true
    @State private var styleDuration = false
    @State private var status = ToolTask()
    init(clip:Clip,item:MediaItem,fps:FrameRate,playhead:Int) {
        self.clip = clip;self.item = item;self.fps = fps
        let s = RemapSettings(clip,item,fps)
        _config = State(initialValue:s);_base = State(initialValue:s)
        _local = State(initialValue:(playhead-clip.start).clamped(to:0...max(0,clip.duration-1)))
    }
    private var keys:[TimeMap.Knot] { config.knots }
    private var n:Double { Double(config.frames) }
    private var limits:ClosedRange<Double> {
        let minT = clip.sourceStart.clamped(to:0...item.duration)
        let maxT = min(item.duration,minT+clip.sourceLength(fps:fps))
        if minT+0.0001 >= maxT { return 0...item.duration }
        return minT...maxT
    }
    private var preview:Project {
        var p = editor.project
        try? config.apply(&p,id:clip.id)
        return p
    }
    private var marks:[Int] {
        editor.project.markers.compactMap {
            let f = $0.frame-clip.start
            return (0...config.frames).contains(f) ? f:nil
        }
    }
    private var graphLimits:ClosedRange<Double> {
        guard fit else { return 0...item.duration }
        let lo = min(limits.lowerBound,keys.map(\.source).min() ?? 0)
        let hi = max(limits.upperBound,keys.map(\.source).max() ?? item.duration)
        return lo...max(lo+1e-6,hi)
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Menu("動きの例") {
                        ForEach(TimeMap.Preset.allCases,id:\.self) { preset in
                            Button(preset.rawValue) { presetGraph(preset) }
                        }
                    }.fixedSize()
                    Text(item.name).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.dim)
                    Spacer()
                    Button("元に戻す") { config = base;pick(0) }.buttonStyle(QuietButton()).disabled(base == config)
                    Button("時間カーブを反映") { apply() }.buttonStyle(MarkButton()).disabled(base == config)
                }
                ToolStatus(status)
                HStack(alignment:.top,spacing:13) {
                    let p = preview
                    DraftPreview(project:p,frame:clip.start+min(local,config.frames-1),pixels:640,version:version,
                                 range:clip.start..<(clip.start+config.frames),audioOnly:item.kind == .audio)
                        .frame(minWidth:195,maxWidth:300).frame(height:158)
                    settings
                }
                ToolBlock("") {
                    HStack {
                        Label("素材の秒数",systemImage:"arrow.up")
                        Text(String(format:"%.3f 〜 %.3f",graphLimits.lowerBound,graphLimits.upperBound)).foregroundStyle(Ink.dim)
                        Spacer()
                        Toggle("使用範囲",isOn:$fit)
                        Toggle("目印に吸着",isOn:$snap).disabled(marks.isEmpty)
                    }.font(.system(size:12)).toggleStyle(.checkbox)
                    TimeCurveGraph(points:$config.knots,selected:$selected,frame:$local,seconds:graphLimits,
                                   frames:config.frames,markers:marks,snapping:snap).frame(height:165)
                    cursor
                    if keys.indices.contains(selected) { details }
                }
                ToolHint("グラフの空いた所をドラッグして試し、点を追加します。右上がりは順再生、右下がりは逆再生、水平は静止です。ベジェは黄色の丸で加減速を調整できます。")
                ToolBlock("別のクリップで再利用") {
                    HStack {
                        Button("カーブを保存") { save() }
                        Button("読み込む") { load() }
                        Toggle("保存時の長さも使う",isOn:$styleDuration)
                    }.buttonStyle(QuietButton())
                    ToolHint("読み込んだカーブを現在のクリップの使用範囲に合わせます。素材や音声はファイルに含みません。")
                }
            }.padding(.bottom,10)
        }
        .onChange(of:config) {
            version += 1;local = local.clamped(to:0...max(0,config.frames-1))
            draft.label = "時間カーブ";draft.dirty = config != base
        }
        .onChange(of:editor.revision) { version += 1 }
    }
    @ViewBuilder private var settings:some View {
        let ramp = try? TimeMap(keys)
        let u = Double(local)/n
        let at = ramp?.raw(u) ?? 0,speed = ramp?.speed(at:u,duration:n/Double(fps)) ?? 0
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("長さ")
                TextField("コマ数",value:Binding(get:{config.frames},set:{config.frames = $0.clamped(to:1...(86400*fps))}),format:.number.grouping(.never))
                    .frame(width:65).multilineTextAlignment(.trailing)
                Text("コマ").foregroundStyle(Ink.dim)
                Text(Timecode.smpte(config.frames,fps:fps)).monospacedDigit()
                Spacer()
            }
            Text(String(format:"素材 %.3f 秒   %+.2f 倍",at,speed)).monospacedDigit().foregroundStyle(Ink.mark)
            if item.hasAudio {
                HStack {
                    Toggle("逆の音も鳴らす",isOn:$config.backwards)
                    Toggle("音程も変える",isOn:$config.follow)
                }
            }
            if item.kind == .video {
                Toggle("スロー区間でコマを補間",isOn:$config.smooth)
                if ramp?.descends == true {
                    Toggle("逆再生は指定位置の直前から",isOn:$config.exclusive).help("終了位置を含めない場合に使います。素材の末尾から戻す場合に適しています。")
                }
            }
            if item.hasAudio { Text("静止中とジャンプ区間は無音です").foregroundStyle(Ink.dim) }
        }.font(.system(size:12)).toggleStyle(.checkbox).padding(.top,4)
    }
    private var cursor:some View {
        HStack(spacing:8) {
            IconButton(symbol:"backward.frame.fill",name:"1 コマ前") { local = max(0,local-1) }
            Slider(value:Binding(get:{Double(local)},set:{ local = Int($0) }),in:0...max(1,n-1),step:1).controlSize(.small).disabled(n <= 1)
            IconButton(symbol:"forward.frame.fill",name:"1 コマ後") { local = min(config.frames-1,local+1) }
            Text(Timecode.smpte(local,fps:fps)).font(.caption.monospacedDigit())
            Button("＋ 点を追加") { insert() }.buttonStyle(QuietButton()).disabled(local == 0 || keys.count >= 25000)
        }
    }
    private var details:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:8) {
                IconButton(symbol:"chevron.left",name:"前の点") { pick(selected-1) }.disabled(selected == 0)
                Text("\(selected+1) / \(keys.count)").monospacedDigit()
                IconButton(symbol:"chevron.right",name:"次の点") { pick(selected+1) }.disabled(selected+1 >= keys.count)
                Spacer()
                if selected+1 < keys.count {
                    Picker("次まで",selection:$config.knots[selected].mode) {
                        ForEach(TimeMap.Knot.Interpolation.allCases,id:\.self) { kind in Text(kind.rawValue).tag(kind) }
                    }.pickerStyle(.segmented).frame(maxWidth:315)
                }
                Button("点を削除") { config.knots.remove(at:selected);pick(selected-1) }
                    .buttonStyle(QuietButton()).disabled(selected == 0 || selected == keys.count-1)
            }
            HStack(spacing:12) {
                if selected > 0 && selected < keys.count-1 {
                    Text("出力")
                    TextField("コマ",value:position,format:.number.precision(.fractionLength(0...3)))
                        .multilineTextAlignment(.trailing).frame(width:65)
                    Text("コマ").foregroundStyle(Ink.dim)
                }
                StudioSlider("素材秒",source,0...item.duration,step:0.001)
                Button("停止") { config.knots[selected+1].source = keys[selected].source;config.knots[selected].mode = .linear }
                    .buttonStyle(QuietButton()).disabled(selected >= keys.count-1).help("次の点までこのフレームを表示")
            }
            if keys[selected].mode == .bezier,selected < keys.count-1 {
                let t = $config.knots[selected].timing
                HStack { StudioSlider("出発 X",t.x1,0...1);StudioSlider("Y",t.y1,0...1) }
                HStack { StudioSlider("到着 X",t.x2,0...1);StudioSlider("Y",t.y2,0...1) }
            }
        }.font(.system(size:12))
    }
    private var position:Binding<Double> {
        Binding(get:{keys.indices.contains(selected) ? keys[selected].position*n:0},set:{ value in
            guard value.isFinite,selected > 0,selected+1 < keys.count else { return }
            let a = keys[selected-1].position+1e-8,b = keys[selected+1].position-1e-8
            if a <= b { config.knots[selected].position = (value/n).clamped(to:a...b);pick(selected) }
        })
    }
    private var source:Binding<Double> {
        Binding(get:{keys.indices.contains(selected) ? keys[selected].source:0},set:{ t in
            if keys.indices.contains(selected),t.isFinite { config.knots[selected].source = t.clamped(to:0...item.duration) }
        })
    }
    private func pick(_ i:Int) {
        selected = i.clamped(to:0...max(0,keys.count-1))
        if keys.indices.contains(selected) { local = min(config.frames-1,Int((keys[selected].position*n).rounded())) }
    }
    private func insert() {
        guard let current = try? TimeMap(keys),local > 0,local < config.frames else { return }
        let u = Double(local)/n
        let updated = current.editableKeys(inserting:u).map { k -> TimeMap.Knot in
            var k = k;k.source = (k.source+current.minimum).clamped(to:0...item.duration);return k
        }
        config.knots = updated
        pick(keys.firstIndex(where:{abs($0.position-u) < 1e-8}) ?? 0)
    }
    private func presetGraph(_ preset:TimeMap.Preset) {
        config.knots = preset.keys(limits.upperBound-limits.lowerBound).map { k in
            var result = k;result.source += limits.lowerBound;return result
        }
        config.exclusive = preset == .reverse || preset == .bounce
        pick(0)
    }
    private func apply() {
        status.perform {
            try editor.apply("時間カーブ") { p in try config.apply(&p,id:clip.id) }
            base = config;draft.dirty = false
            return "反映しました。タイムラインで再生できます。"
        }
    }
    private func save() {
        status.perform {
            let shape = try RemapStyle(config,fps:fps)
            return try ToolFile.save(JSONEncoder().encode(shape),"時間カーブ","komatime") ?? ""
        }
    }
    private func load() {
        status.perform {
            guard let url = ToolFile.choose(["komatime"]) else { return "" }
            let bytes = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            guard bytes < 12000000 else { throw StudioError("カーブのファイルが大きすぎます。") }
            let shape = try JSONDecoder().decode(RemapStyle.self,from:Data(contentsOf:url))
            try shape.curve.validate()
            guard shape.duration > 0,shape.duration <= 86400,shape.curve.minimum >= 0,shape.curve.maximum <= 1 else { throw StudioError("時間カーブの範囲を確認してください。") }
            config.knots = shape.curve.editableKeys().map { k in
                var k = k;k.source = limits.lowerBound+(limits.upperBound-limits.lowerBound)*k.source;return k
            }
            config.backwards = shape.curve.reverseSound;config.follow = shape.follow
            config.exclusive = shape.curve.exclusiveOut ?? false;config.smooth = shape.smooth
            if styleDuration { config.frames = max(1,Int((shape.duration*Double(fps)).rounded())) }
            pick(0);return "カーブを読み込みました。試写してから反映してください。"
        }
    }
}
