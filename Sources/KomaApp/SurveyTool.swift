import SwiftUI
import KomaCore
import KomaRender

struct SurveyTool:View {
    private enum Panel:String,CaseIterable { case points = "基準点",reject = "除外",cloud = "点群",render = "合成",box = "追跡外" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var job = ToolTask()
    @State private var panel = Panel.points
    @State private var opts = SurveySolve.Options()
    @State private var inputs:FeatureTracks?
    @State private var ignored = Set<Int>()
    @State private var ignoredAtSolve = Set<Int>()
    @State private var selection = SurveyOutput.Alignment()
    @State private var camera:StageFixture?
    @State private var raw:StageFixture?
    @State private var existing:UUID?
    @State private var object = Model3D.Kind.cube
    @State private var size = 0.32
    @State private var marked = false
    @State private var manual = false
    @State private var exclude = false
    @State private var shape = Contour(.box,rect:UnitRect(0.35,0.12,0.32,0.74))
    @State private var start = 0
    @State private var frame = 0
    @State private var version = 0
    @State private var solveInfo = ""
    @State private var issue = ""
    @State private var expanded = true
    @State private var scale = 1.0
    private var p:Project { editor.project }
    private var clip:Clip? { editor.visualTarget }
    private var solved:CameraSurvey? { camera?.survey }
    private var index:Int { frame-start }
    private var marks:[Int] { selection.marks }
    private var bounds:Range<Int> {
        guard let c = clip else { return 0..<0 }
        if marked,let work = editor.cutRange,work.overlaps(c.range) { return work.clamped(to:c.range) }
        return c.range
    }
    private var model:Model3D {
        var m = Model3D(object);m.scale = size
        if marks.count == 3 && selection.surface == .floor { m.y = size }
        return m
    }
    private func source(_ c:Clip) -> Project {
        var base = p
        if c.scene != nil,let loc = base.locate(c.id) {
            for i in base.tracks.indices where i>=loc.track && base.tracks[i].kind == .video { base.tracks[i].isHidden = true }
            if base.duration < c.end {
                var row = Track(kind:.video,name:"背景");row.clips = [Clip(content:.background(.init(.solid,.black)),start:0,duration:c.end)]
                base.tracks.insert(row,at:0)
            }
        }
        return base
    }
    private func projected(_ c:Clip) -> Project {
        var next = p
        if let camera {
            _ = try? SurveyOutput.place(camera,in:&next,clip:c.id,start:start,model:model,replace:existing)
        }
        return next
    }
    private func valid(_ m:Panel)->Bool {
        switch m {
        case .cloud,.render:return camera != nil
        case .reject:return inputs != nil
        case .box:return exclude
        case .points:return true
        }
    }
    var body:some View {
        if let c = clip {
            VStack(alignment:.leading,spacing:9) {
                HStack(spacing:8) {
                    Picker("表示",selection:$panel) {
                        ForEach(Panel.allCases.filter(valid),id:\.self) { item in Text(item.rawValue).tag(item) }
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:343)
                    Spacer(minLength:3)
                    files(c)
                    Button("初期状態") { load(c) }.buttonStyle(QuietButton())
                    Button(c.scene == nil ? "3D を重ねる":"カメラを適用") { apply(c) }.buttonStyle(MarkButton())
                        .disabled(camera == nil || !issue.isEmpty || ignoredAtSolve != ignored)
                }.disabled(job.working)
                HStack(alignment:.top,spacing:14) {
                    monitor(c)
                    ScrollView {
                        VStack(alignment:.leading,spacing:12) {
                            DisclosureGroup("追跡とカメラ",isExpanded:$expanded) { setup(c).padding(.top,7) }
                            if let s = solved { fit(s,c) }
                            else if inputs != nil {
                                ToolHint("点を選び直して再計算できます。移動がほとんどない映像では「三脚」を選択してください。")
                            }
                        }.padding(.trailing,3)
                    }.frame(minWidth:271,idealWidth:285,maxWidth:340)
                }.disabled(job.working)
                if job.working || !job.failure.isEmpty || !job.status.isEmpty { ToolStatus(job) }
                else if !issue.isEmpty { ToolHint(issue,warning:true) }
                else if ignored != ignoredAtSolve { ToolHint("除外する点を変更しました。「再計算」で結果を更新してください。",warning:true) }
                else if !solveInfo.isEmpty { ToolHint(solveInfo) }
                else { ToolHint("ズームのない連続したショットが適しています。速く動く人や車は「追跡外の範囲」で外してください。") }
            }.onAppear { load(c) }
                .onChange(of:selection) { realign() }
                .onChange(of:panel) { version += 1 }
                .onChange(of:object) { version += 1 }
                .onChange(of:size) { version += 1 }
                .onChange(of:exclude) { panel = exclude ? .box:.points }
                .onChange(of:ignored) { job.status = "" }
        } else { ToolHint("背景の映像か、その上の 3D クリップを選択してください。") }
    }
    private func monitor(_ c:Clip) -> some View {
        GeometryReader { g in
            VStack(alignment:.leading,spacing:8) {
                Group {
                    switch panel {
                    case .render:
                        DraftPreview(project:projected(c),frame:frame,version:version,range:c.range)
                    case .cloud:
                        if let camera { SurveyCloud(camera:camera,frame:index) }
                    default:
                        let dots = inputs.flatMap { $0.frames.indices.contains(index) ? $0.frames[index]:nil } ?? []
                        LayerViewer(project:source(c),id:c.scene == nil ? c.id:nil,frame:frame,version:version,
                                    contour:panel == .box ? $shape:nil,zoom:$scale)
                            .overlay {
                                if panel != .box {
                                    SurveyMarkers(camera:camera,samples:dots,resolution:p.settings.size,frame:index,edit:panel == .reject,
                                                  marks:$selection.marks,ignored:$ignored,version:version)
                                }
                            }
                    }
                }.frame(height:max(146,g.size.height*0.63))
                ClipScrubber(clip:c,fps:p.fps,frame:$frame)
                if let survey = solved {
                    SurveyErrorStrip(survey:survey,clip:c,start:start,frame:$frame)
                }
                if panel == .reject {
                    ToolHint("動く物やずれた点をクリックして外します。もう一度選ぶと戻ります。赤い線は測定との差です。")
                } else if panel == .box {
                    ToolHint("動く人や車などの上に枠を置きます。枠内の特徴点は使いません。")
                } else if panel == .cloud {
                    ToolHint("ドラッグで回転。黄はカメラの移動と向き、緑はこのコマ付近で追えた点です。")
                } else if camera == nil {
                    ToolHint(c.scene == nil ? "このクリップを調べ、推定したカメラで下絵に合わせた 3D シーンを追加します。":"選んだ 3D シーンの下にある映像を調べます。")
                } else if panel == .points {
                    ToolHint("点を最大 3 つ、原点 → 右方向 → 面を決める点の順に選びます。選んだ点をクリックして外せます。")
                } else { ToolHint("物体と映像のずれを試写してください。未推定のコマは周辺キーから補います。") }
            }
        }
    }

    private func setup(_ c:Clip) -> some View {
        VStack(alignment:.leading,spacing:9) {
            Picker("撮影方法",selection:$opts.pivot) {
                Text("移動").tag(false);Text("三脚").tag(true)
            }.pickerStyle(.segmented)
            if !opts.pivot {
                Toggle("画角も推定",isOn:$opts.autoLens).toggleStyle(.checkbox)
            }
            if !opts.autoLens || opts.pivot { StudioSlider("垂直角 °",$opts.angle,6...145,step:0.1) }
            StudioSlider("誤差 px",$opts.tolerance,0.25...12,step:0.05)
            Toggle("高精度で調べる",isOn:$opts.detailed).toggleStyle(.checkbox)
            Toggle("追跡外の範囲",isOn:$exclude).toggleStyle(.checkbox)
            if editor.cutRange?.overlaps(c.range) == true {
                Toggle("イン・アウト内だけ追跡",isOn:$marked).toggleStyle(.checkbox)
            }
            if !opts.pivot {
                Toggle("基準コマを選ぶ",isOn:$manual).toggleStyle(.checkbox)
                if manual {
                    HStack {
                        Button("A  \(opts.first.map(String.init) ?? "未設定")") { opts.first = index }
                        Button("B  \(opts.last.map(String.init) ?? "未設定")") { opts.last = index }
                    }.buttonStyle(QuietButton())
                    ToolHint("再生位置で A → B と指定。両方に写る点と視差が必要です。")
                }
            }
            HStack {
                Button(inputs == nil ? "追跡する":"追跡し直す") { scan(c) }.buttonStyle(MarkButton())
                if let inputs {
                    Button("再計算") { compute(inputs,c) }.buttonStyle(QuietButton())
                }
            }
            if let inputs {
                Text("\(inputs.frames.count) コマ・観測 \(inputs.count) 点").font(.caption).foregroundStyle(Ink.dim)
                HStack {
                    Button("点を除外  \(ignored.count)") { panel = .reject }.buttonStyle(QuietButton())
                    Button("除外を解除") { ignored = [] }.buttonStyle(QuietButton()).disabled(ignored.isEmpty)
                }
            }
            if opts.pivot { ToolHint("三脚では回転だけを推定し、点を同じ距離の球面に並べます。実際の奥行きは分かりません。") }
            else { ToolHint("垂直画角を指定すると安定します。レンズのゆがみやズームには対応しません。") }
        }
    }
    @ViewBuilder private func fit(_ data:CameraSurvey,_ c:Clip) -> some View {
        ToolBlock("推定結果") {
            HStack {
                Text(String(format:"%.3f px RMS",data.rms)).foregroundStyle(Ink.mark).monospacedDigit()
                Spacer()
                Text(String(format:"%.2f°",camera?.pose.angle ?? 0))
            }
            ToolHint("\(data.points.count) 点・採用 \(data.observations) 件・除外 \(data.rejected) 件")
            let missing = data.errors.filter { $0 == nil }.count
            if missing>0 { ToolHint("未推定 \(missing) コマ。下のグラフから位置を確認できます。",warning:true) }
            if data.pivot { ToolHint("三脚の推定点には遠近の情報がありません。") }
        }
        ToolBlock("合わせる位置") {
            HStack {
                Text(marks.isEmpty ? (existing == nil ? "画面の中央":"シーンの原点"):marks.map { "#\($0)" }.joined(separator:"  →  ")).font(.caption)
                Spacer()
                Button("外す") { selection = .init() }.buttonStyle(QuietButton()).disabled(marks.isEmpty)
            }
            if marks.count >= 2 && !data.pivot {
                Toggle("2 点間の長さを指定",isOn:$selection.scaled).toggleStyle(.checkbox)
                if selection.scaled { StudioSlider("距離",$selection.distance,0.01...10,step:0.01) }
            }
            if marks.count == 3 {
                Picker("面",selection:$selection.surface) {
                    ForEach(SurveyOutput.Surface.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
            }
            if c.scene == nil {
                Picker("置く物体",selection:$object) {
                    ForEach(Model3D.Kind.allCases.filter { $0 != .obj },id:\.self) { Text($0.label).tag($0) }
                }
                StudioSlider("大きさ",$size,0.02...3,step:0.01)
            }
            HStack {
                Button("点を選ぶ") { panel = .points }.buttonStyle(QuietButton())
                Button("合成を確認") { panel = .render }.buttonStyle(QuietButton())
            }
        }
    }
    private func files(_ c:Clip)->some View {
        Menu("ファイル") {
            Button("2D 追跡点の CSV を開く…") {
                job.perform {
                    guard let url = ToolFile.choose(["csv"]) else { return "" }
                    let f = try FeatureTracks.parse(Data(contentsOf:url,options:.mappedIfSafe),width:p.settings.width,height:p.settings.height,
                                                    fps:p.fps,length:bounds.count)
                    accept(f,startAt:bounds.lowerBound);panel = .reject;expanded = true
                    return "読み込んだ \(f.count) 点から「再計算」でカメラを求めます。"
                }
            }
            if let inputs {
                Button("2D 追跡点の CSV を保存…") {
                    job.perform { try ToolFile.save(filtered(inputs).csv(),"2D-追跡点","csv") ?? "" }
                }
            }
            if let camera,let survey = camera.survey {
                Divider()
                Button("3D カメラを保存…") { job.perform { try ToolFile.save(SurveyOutput.gltf(camera),"カメラ","gltf") ?? "" } }
                Button("点群を保存…") { job.perform { try ToolFile.save(survey.ply(),"点群","ply") ?? "" } }
            }
        }.fixedSize()
    }

    private func load(_ c:Clip) {
        draft.label = "3D カメラ追跡";draft.dirty = false
        opts = .init();inputs = nil;raw = nil;camera = nil;existing = nil
        start = c.start;frame = editor.playhead.clamped(to:c.start...(c.end-1))
        ignored = [];ignoredAtSolve = [];panel = .points;expanded = true
        marked = false;exclude = false;selection = .init();manual = false;solveInfo = "";issue = ""
        job.status = "";job.failure = ""
        if let saved = SurveyOutput.localized(c,fps:p.fps) {
            raw = saved.camera;camera = saved.camera;existing = saved.camera.id
            opts.angle = saved.camera.pose.angle;opts.pivot = saved.camera.survey?.pivot ?? false
            start = saved.start;expanded = false
        }
        version += 1
    }
    private func filtered(_ f:FeatureTracks) -> FeatureTracks {
        if ignored.isEmpty { return f }
        var next = f;next.frames = f.frames.map { r in r.filter { !ignored.contains($0.id) } }
        return next
    }
    private func accept(_ f:FeatureTracks,startAt n:Int) {
        inputs = f;ignored = [];ignoredAtSolve = [];start = n
        selection = .init();issue = "";solveInfo = "";raw = nil;camera = nil;draft.dirty = true;panel = .reject
        frame = frame.clamped(to:n...(n+f.frames.count-1))
    }
    private func scan(_ c:Clip) {
        let original = p,span = bounds
        var o = SurveyScanner.Options()
        o.range = span;o.below = c.scene != nil;o.detail = opts.detailed
        if exclude { o.excluding = shape.bounds }
        job.run("映像を追跡し、カメラを推定中") { progress in
            let f = try await SurveyScanner.capture(original,clip:c.id,settings:o,progress:{ progress($0*0.7) })
            try Task.checkCancellation()
            accept(f,startAt:span.lowerBound)
            return try await solve(f,progress:{ progress(0.7+0.3*$0) })
        }
    }
    private func compute(_ f:FeatureTracks,_ c:Clip) {
        job.run("カメラを計算中") { progress in try await solve(filtered(f),progress:progress) }
    }
    private func solve(_ f:FeatureTracks,progress:@escaping @Sendable (Double)->Void) async throws -> String {
        var o = opts
        if !manual { o.first = nil;o.last = nil }
        else if !o.pivot && (o.first == nil || o.last == nil) { throw StudioError("基準に使う A と B を選んでください。") }
        let output = try await SurveyScanner.solve(f,settings:o,progress:progress)
        try Task.checkCancellation()
        ignoredAtSolve = ignored;raw = output.camera;camera = output.camera
        selection = .init();version += 1;panel = .points;expanded = false;draft.dirty = true
        issue = "";opts.angle = output.angle
        let info = output.parallax.map { String(format:"視差 %.2f°",$0) } ?? "三脚"
        solveInfo = "基準 \(output.origin) → \(output.paired) コマ　"+info+"　重ねた後も「3D スタジオ」で調整できます。"
        return ""
    }
    private func realign() {
        guard let raw else { return }
        do {
            camera = try SurveyOutput.align(raw,selection)
            version += 1;issue = "";job.status = "";job.failure = ""
            if !marks.isEmpty || existing == nil { draft.dirty = true }
        } catch { issue = error.localizedDescription;job.status = "" }
    }
    private func apply(_ c:Clip) {
        guard let camera else { return }
        job.perform {
            if let failure = Studio3D.shared.failure { throw StudioError(failure) }
            var selected = c.id
            try editor.apply("3D カメラ追跡") { project in
                selected = try SurveyOutput.place(camera,in:&project,clip:c.id,start:start,model:model,replace:existing)
            }
            editor.selection = [selected];editor.playback.seek(frame)
            if let saved = p.clip(selected) { load(saved) }
            draft.dirty = false;panel = .render
            return "カメラを反映しました。「3D スタジオ」で物体・光・カメラのキーを編集できます。" + (c.scene?.stage.rig.cuts.isEmpty == false ? " 既存の切り替えキーは残しています。":"")
        }
    }
}

