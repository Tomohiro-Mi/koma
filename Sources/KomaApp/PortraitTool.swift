import SwiftUI
import KomaCore
import KomaRender

struct PortraitTool:View {
    private enum ViewMode:String,CaseIterable { case all = "試写",single = "拡大",before = "補正前",box = "枠の手直し" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var job = ToolTask()
    @State private var rig = Portrait()
    @State private var initial = Portrait()
    @State private var settings = PortraitAnalyzer.Options()
    @State private var selected:UUID?
    @State private var zoom = 1.0
    @State private var version = 0
    @State private var frame = 0
    @State private var mode = ViewMode.all
    @State private var gaps = [Range<Int>]()
    @State private var useRange = false
    @State private var expanded = true
    @State private var previous:Portrait?
    @State private var retry = false
    private var p:Project { editor.project }
    private var clip:Clip? { editor.visualTarget }
    private var time:Double { clip.map { $0.designTime(Double(frame-$0.start),fps:p.fps) } ?? 0 }
    private var index:Int? { rig.tracks.firstIndex { $0.id == selected } }
    private var chosen:Portrait.Track? { index.map { rig.tracks[$0] } }
    private func go(_ t:Double) {
        if let c = clip {
            let v = ((t-(c.designOffset ?? 0))*Double(p.fps)).rounded()
            frame = (c.start+Int(v)).clamped(to:c.start...(c.end-1))
        }
    }
    private func pending(_ c:Clip) -> Project {
        var next = p
        next.update(c.id) { $0.rig.portrait = mode == .before || mode == .box || rig.tracks.isEmpty ? nil:rig }
        return next
    }
    private var outline:Binding<Contour>? {
        guard let t = chosen,mode == .box,let sample = t.sample(time,hold:true) else { return nil }
        return Binding(get:{ Contour(.box,rect:chosen?.sample(time,hold:true)?.rect ?? sample.rect) },set:{ path in
            if let i = index { rig.tracks[i].correct(path.bounds,time:time) }
        })
    }
    var body:some View {
        if let c = clip,let loc = p.locate(c.id),!p.tracks[loc.track].isLocked {
            VStack(alignment:.leading,spacing:8) {
                HStack(spacing:8) {
                    Picker("表示",selection:$mode) {
                        ForEach(ViewMode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width:294)
                    if mode != .all {
                        Picker("倍率",selection:$zoom) {
                            ForEach([1.0,2,4,8],id:\.self) { Text("\(Int($0))×").tag($0) }
                        }.labelsHidden().frame(width:65)
                    }
                    Spacer(minLength:4)
                    Toggle("有効",isOn:$rig.enabled).toggleStyle(.checkbox)
                    Button("元に戻す") { load(c) }.buttonStyle(QuietButton()).disabled(!draft.dirty)
                    Button("反映") { save(c) }.buttonStyle(MarkButton()).disabled(!draft.dirty)
                }.disabled(job.working)
                HStack(alignment:.top,spacing:14) {
                    left(c)
                    ScrollView {
                        VStack(alignment:.leading,spacing:12) {
                            DisclosureGroup("顔を検出",isExpanded:$expanded) { analysis(c).padding(.top,7) }
                            controls(c)
                        }.padding(.trailing,3)
                    }.frame(minWidth:284,idealWidth:302,maxWidth:348)
                }.disabled(job.working)
                if job.working || !job.failure.isEmpty || !job.status.isEmpty { ToolStatus(job) }
                else if rig.hasRedaction {
                    ToolHint("顔が重なる場面や横顔では、検出漏れと取り違えがあります。共有前に全区間を確認してください。",warning:true)
                } else { ToolHint("顔を正面に向けた映像のわずかな視線調整向けです。横顔、閉じた目、小さな顔は処理を控えます。") }
            }.onAppear { load(c) }
                .onChange(of:rig) { _,_ in
                    version += 1;draft.dirty = rig != initial
                    gaps = chosen?.gaps(c,fps:p.fps) ?? []
                }
                .onChange(of:mode) { version += 1;if mode == .all { zoom = 1 } }
                .onChange(of:selected) { gaps = chosen?.gaps(c,fps:p.fps) ?? [] }
                .confirmationDialog("前の追跡と手直しを新しい検出結果で置き換えますか？",isPresented:$retry) {
                    Button("再検出") { detect(c) }
                }
        } else { ToolHint("ロックされていない映像クリップを選択してください。") }
    }
    private func left(_ c:Clip) -> some View {
        GeometryReader { g in
            VStack(alignment:.leading,spacing:7) {
                Group {
                    if mode == .all { DraftPreview(project:pending(c),frame:frame,version:version,range:c.range) }
                    else {
                        LayerViewer(project:pending(c),id:c.id,frame:frame,version:version,contour:outline,zoom:$zoom)
                    }
                }.frame(height:max(127,g.size.height*0.64))
                ClipScrubber(clip:c,fps:p.fps,frame:$frame)
                if let item = chosen {
                    let sample = item.sample(time)
                    HStack(spacing:7) {
                        let msg = sample == nil ? "位置なし":(item.exact(time) != nil ? "位置あり":"補間中")
                        let gaze = item.mode == .gaze && sample != nil && sample?.correctable != true
                        Text(gaze ? "視線補正を保留":msg).font(.caption).foregroundStyle(gaze || sample == nil ? Ink.warn:Ink.mark)
                        Spacer()
                        Button("前の空白") {
                            if let f = gaps.last(where:{ $0.lowerBound < frame }) { frame = f.lowerBound }
                        }.disabled(gaps.first?.lowerBound ?? c.end >= frame)
                        Button("次の空白") {
                            if let f = gaps.first(where:{ $0.lowerBound > frame }) { frame = f.lowerBound }
                        }.disabled(gaps.last?.lowerBound ?? -1 <= frame)
                    }.buttonStyle(QuietButton())
                    PortraitBar(clip:c,frame:$frame,gaps:gaps)
                    if mode == .box {
                        HStack(spacing:7) {
                            Button("ここに枠") { insertKey(item) }.disabled(sample != nil && item.exact(time) != nil)
                            Button("この枠を削除") { removeKey(item) }.disabled(item.exact(time) == nil || item.detections.count <= 1)
                        }.buttonStyle(QuietButton())
                        ToolHint("中央で動かすか、角を引いて大きさを変えます。")
                    } else if mode == .single || mode == .before { ToolHint("映像をドラッグして拡大位置を変更します。") }
                    else { ToolHint("黄色は追跡中、赤は選んだ顔の位置がない区間です。") }
                } else {
                    ToolHint("右側で効果を選び、検出を開始します。映像は Mac の中で処理します。検出できない箇所には手動の枠を追加できます。")
                }
            }
        }
    }
    private func analysis(_ c:Clip) -> some View {
        VStack(alignment:.leading,spacing:9) {
            Picker("検出時の効果",selection:$settings.mode) {
                ForEach(Portrait.Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            Picker("長辺",selection:$settings.longSide) {
                ForEach([640,960,1280,1920,2560],id:\.self) { Text("\($0) px").tag($0) }
            }
            Stepper("\(settings.interval) フレームごとに検出",value:$settings.interval,in:1...12)
            if editor.cutRange?.overlaps(c.range) == true {
                Toggle("イン・アウト内だけ検出",isOn:$useRange).toggleStyle(.checkbox)
            }
            HStack {
                Button(rig.tracks.isEmpty ? "検出する":"再検出") {
                    if rig.tracks.isEmpty { detect(c) } else { retry = true }
                }.buttonStyle(MarkButton())
                Button("手動の枠を追加") { manual(c) }.buttonStyle(QuietButton())
            }
            if previous != nil {
                Button("前の追跡に戻す") {
                    if let prev = previous { rig = prev;selected = prev.tracks.first?.id;previous = nil }
                }.buttonStyle(QuietButton())
            }
        }
    }

    @ViewBuilder private func controls(_ c:Clip) -> some View {
        if let face = chosen {
            let id = face.id
            let item = Binding<Portrait.Track>(get:{ rig.tracks.first { $0.id == id } ?? face },
                                              set:{ new in if let i = rig.tracks.firstIndex(where:{ $0.id == id }) { rig.tracks[i] = new } })
            Picker("対象",selection:$selected) {
                ForEach(rig.tracks) { t in
                    let first = Int((((t.detections.first?.seconds ?? 0)-(c.designOffset ?? 0))*Double(p.fps)).rounded())+c.start
                    Text("\(t.name)　\(Timecode.smpte(max(0,first),fps:p.fps))").tag(Optional(t.id))
                }
            }.lineLimit(1)
            HStack {
                TextField("名前",text:item.name)
                Button("先頭") { if let d = face.detections.first { go(d.seconds) } }.buttonStyle(QuietButton())
                Menu("追跡") {
                    Button("この位置で分ける") {
                        job.perform { selected = try rig.divide(id,at:time);return "前半と後半に分けました。" }
                    }
                    Menu("続きとして結合") {
                        ForEach(rig.tracks.filter { ($0.detections.first?.seconds ?? 0) > (face.detections.last?.seconds ?? 0) }) { next in
                            Button(next.name) {
                                job.perform { try rig.join(id,with:next.id);return "前半の設定で結合しました。" }
                            }
                        }
                    }
                    Menu("全員の効果を変更") {
                        ForEach(Portrait.Mode.allCases,id:\.self) { m in
                            Button(m.rawValue) { for i in rig.tracks.indices { rig.tracks[i].mode = m } }
                        }
                    }
                    Button("この追跡を削除") {
                        rig.tracks.removeAll { $0.id == id };selected = rig.tracks.first?.id
                        if selected == nil { expanded = true }
                    }
                    Button("すべて外す") { previous = rig;rig = Portrait();selected = nil;expanded = true }
                }.fixedSize()
            }
            PortraitInspector(track:item,time:time,go:go)
            if rig.hasRedaction {
                Toggle("追跡外は画面全体を覆う",isOn:$rig.coverGaps).toggleStyle(.checkbox)
                ToolHint("隠す対象のうち 1 人でも枠がないコマでは、対象クリップ全体を覆います。別のレイヤーはそのままです。")
            }
        }
    }
    private func load(_ c:Clip) {
        draft.label = "顔と視線";initial = c.rig.portrait ?? Portrait()
        rig = initial;frame = editor.playhead.clamped(to:c.start...(c.end-1))
        selected = rig.tracks.first?.id;mode = .all;previous = nil
        gaps = chosen?.gaps(c,fps:p.fps) ?? [];expanded = rig.tracks.isEmpty
        job.status = "";job.failure = "";version += 1;draft.dirty = false
    }
    private func insertKey(_ face:Portrait.Track) {
        guard let i = index,let sample = face.sample(time,hold:true) else { return }
        rig.tracks[i].correct(sample.rect,time:time)
    }
    private func removeKey(_ face:Portrait.Track) {
        if let i = index,face.detections.count > 1 { rig.tracks[i].delete(time) }
    }
    private func manual(_ c:Clip) {
        let start = c.designTime(0,fps:p.fps)
        let end = c.designTime(Double(c.duration-1),fps:p.fps)
        var face = Portrait.Track("手動 \(rig.tracks.count+1)",[])
        face.bridge = true
        face.mode = settings.mode == .gaze ? .cover:settings.mode
        let box = UnitRect(0.35,0.25,0.3,0.5)
        face.correct(box,time:start);if end > start { face.correct(box,time:end) }
        rig.tracks.append(face);selected = face.id;mode = .box;expanded = false
    }
    private func detect(_ c:Clip) {
        var config = settings
        if useRange { config.range = editor.cutRange }
        let project = p
        job.run("顔と目の位置を解析中") { progress in
            let report = try await PortraitAnalyzer.analyze(project,clip:c.id,options:config,progress:progress)
            try Task.checkCancellation()
            if !rig.tracks.isEmpty { previous = rig }
            rig = report.rig;selected = rig.tracks.first?.id;expanded = false;mode = .all
            if chosen?.sample(time) == nil,let f = chosen?.detections.first { go(f.seconds) }
            let summary = "\(report.measured) コマ中、顔なし \(report.noFaces.count) コマ"
            let skips = config.mode == .gaze ? "、目の補正を保留 \(report.skippedGaze.count) コマ":""
            return "追跡 \(rig.tracks.count) 件　"+summary+skips
        }
    }
    private func save(_ c:Clip) {
        job.perform {
            try rig.validate()
            var value = c.rig;value.portrait = rig.tracks.isEmpty ? nil:rig
            try editor.apply("顔と視線") { try $0.setRig(c.id,value) }
            initial = rig;draft.dirty = false
            return "反映しました。"+(rig.hasRedaction ? "書き出す前に見落としがないか確認してください。":"")
        }
    }
}


private struct PortraitBar:View {
    let clip:Clip
    @Binding var frame:Int
    let gaps:[Range<Int>]
    var body:some View {
        GeometryReader { g in
            Canvas { ctx,size in
                let step = size.width/Double(max(1,clip.duration))
                ctx.fill(Path(CGRect(x:0,y:4,width:size.width,height:6)),with:.color(Ink.mark))
                for gap in gaps {
                    let box = CGRect(x:Double(gap.lowerBound-clip.start)*step,y:4,width:max(1,Double(gap.count)*step),height:6)
                    ctx.fill(Path(box),with:.color(Ink.warn))
                }
                ctx.fill(Path(CGRect(x:Double(frame-clip.start)*step,y:0,width:2,height:size.height)),with:.color(.white))
            }.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { v in
                    let f = Int(v.location.x*Double(clip.duration)/max(1,g.size.width))
                    frame = (f+clip.start).clamped(to:clip.start...(clip.end-1))
                })
        }.frame(height:14)
    }
}

private struct PortraitInspector:View {
    @Binding var track:Portrait.Track
    let time:Double
    let go:(Double)->Void
    private func key(_ name:String,_ value:Binding<ScalarCurve>,_ range:ClosedRange<Double>,_ step:Double = 0.01) -> some View {
        CurveControl(label:name,curve:value,time:time,range:range,limits:range,step:step,go:go)
    }
    var body:some View {
        Picker("効果",selection:$track.mode) {
            ForEach(Portrait.Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
        }
        if track.mode != .idle && track.mode != .cover { key("強さ",$track.amount,0...1) }
        if track.mode == .gaze {
            Toggle("瞳を中央に寄せる",isOn:$track.automatic).toggleStyle(.checkbox)
            key("横方向",$track.shiftX,-0.13...0.13,0.001)
            key("縦方向",$track.shiftY,-0.065...0.065,0.001)
            ToolHint("目の幅に対する移動量です。正の値で右・下へ動きます。閉じた目と手描きの枠だけの箇所は補正しません。")
        }
        if track.mode == .light {
            key("明るさ",$track.lift,-1...1)
            StudioSlider("滑らかさ",$track.smooth,0...1)
        }
        if track.mode == .bar || track.mode == .cover { ColorRow(label:"色",value:$track.color) }
        if track.mode.hides || track.mode == .light {
            StudioSlider("余白",$track.margin,0...1.2)
            StudioSlider("境界",$track.edge,0...0.8)
        }
        Toggle("空白も補間する",isOn:$track.bridge).toggleStyle(.checkbox)
        if !track.bridge { StudioSlider("補間 秒",$track.maxGap,0...2) }
        else { ToolHint("長い空白では位置が外れやすくなります。移動が大きい箇所は「枠の手直し」で中間位置を追加してください。") }
    }
}

