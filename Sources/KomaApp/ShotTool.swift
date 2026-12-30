import SwiftUI
import KomaCore
import KomaRender

struct ShotTool: View {
    @Environment(Editor.self) private var editor
    @State private var job = ToolTask()
    @State private var mode = 0
    @State private var frame = 0
    @State private var sensitivity = 0.50
    @State private var minimum = 0.25
    @State private var boundaries:[ShotBoundary] = []
    @State private var chosen = Set<Int>()
    @State private var trail: MotionTrail?
    @State private var smoothing = 0.6
    @State private var subject = ShotAnalysis.Subject.automatic
    @State private var preset:AspectPreset?
    @State private var sample = 3
    @State private var pathVisible = true
    @State private var update = 0

    var body: some View {
        if let c = editor.visualTarget, let m = editor.project.mediaItem(for:c), m.kind == .video, !c.isFrozen {
            Picker("作業",selection:$mode) {
                Text("シーンの切れ目").tag(0)
                Text("自動リフレーム").tag(1)
            }.labelsHidden().pickerStyle(.segmented).disabled(job.working)
            HStack(alignment:.top,spacing:16) {
                VStack(alignment:.leading,spacing:12) {
                    Text(c.name.isEmpty ? m.name : c.name).lineLimit(1).fontWeight(.semibold)
                    let p = test(c)
                    ToolStill(project:p,frame:frame,version:update+editor.revision)
                        .frame(maxHeight:243)
                    ClipScrubber(clip:c,fps:editor.project.fps,frame:$frame)
                    if mode == 0 { detect(c,m) } else { reframe(c,m) }
                }.frame(maxWidth:.infinity)
                VStack(alignment:.leading,spacing:10) {
                    if mode == 0 { cuts(c) } else { framing(c) }
                }.frame(width:260)
            }
            .onAppear {
                trail = c.reframe
                frame = editor.playhead.clamped(to:c.start...(c.end-1))
            }
            .onChange(of:mode) { update += 1 }
            .onChange(of:smoothing) { update += 1 }
            .onChange(of:preset) { update += 1 }
            .onChange(of:pathVisible) { update += 1 }
            ToolStatus(job)
        } else {
            ToolHint("タイムラインの動画を 1 本選びます。写真・静止したフレーム・複合クリップでは、元の動画を選んでください。")
            Spacer()
        }
    }
    private func test(_ c:Clip) -> Project {
        var p = editor.project
        if mode == 1 {
            if let preset { p.settings.width = preset.size.0; p.settings.height = preset.size.1 }
            if let trail, pathVisible {
                let path = trail.smoothed(window:smoothing)
                p.update(c.id) { $0.reframe = path; $0.fit = .fill }
            } else if !pathVisible { p.update(c.id) { $0.reframe = nil } }
        }
        return p
    }
    @ViewBuilder private func detect(_ c:Clip,_ m:MediaItem) -> some View {
        ToolBlock("検出条件") {
            HStack {
                Text("感度")
                Slider(value:$sensitivity,in:0...1,step:0.05)
                Text(sensitivity,format:.percent.precision(.fractionLength(0))).monospacedDigit().frame(width:46)
            }
            HStack {
                Stepper(String(format:"最短 %.2f 秒",minimum),value:$minimum,in:0.05...8,step:0.05)
                Spacer()
                Button("切れ目を探す") {
                    let fps = editor.project.fps
                    job.run("各フレームを比較しています") { progress in
                        let hits = try await ShotAnalysis.boundaries(m,clip:c,fps:fps,sensitivity:sensitivity,minimum:minimum,progress:progress)
                        try Task.checkCancellation()
                        boundaries = hits; chosen = Set(hits.map(\.frame))
                        if let first = hits.first { frame = first.frame }
                        return hits.isEmpty ? "候補がありません。感度を上げると、小さな変化も検出します。" : "\(hits.count) か所の候補を確認してください。"
                    }
                }.buttonStyle(MarkButton())
            }
        }.disabled(job.working)
    }
    private func cuts(_ c:Clip) -> some View {
        ToolBlock("切り替わる最初のコマ") {
            HStack {
                Text("\(chosen.count) / \(boundaries.count)").monospacedDigit()
                Spacer()
                Button("全選択") { chosen = Set(boundaries.map(\.frame)) }.buttonStyle(QuietButton())
                Button("解除") { chosen.removeAll() }.buttonStyle(QuietButton())
            }
            ScrollView {
                LazyVStack(spacing:4) {
                    ForEach(boundaries) { edge in
                        HStack {
                            Toggle("選択",isOn:Binding(get:{chosen.contains(edge.frame)},set:{ if $0 {chosen.insert(edge.frame)} else {chosen.remove(edge.frame)} })).labelsHidden()
                            Button {
                                frame = edge.frame
                            } label:{
                                HStack {
                                    Text(Timecode.smpte(edge.frame,fps:editor.project.fps)).monospacedDigit()
                                    Spacer()
                                    Text(edge.score,format:.percent.precision(.fractionLength(0))).font(.caption).foregroundStyle(Ink.dim)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }.padding(5).background(frame == edge.frame ? Ink.raised : .clear,in:RoundedRectangle(cornerRadius:5))
                    }
                }
            }.overlay { if boundaries.isEmpty { ToolHint("映像の変化が大きいコマを探し、時刻と変化量を一覧にします。") } }
            HStack {
                Button("マーカー") { apply(c,false) }.buttonStyle(QuietButton())
                Spacer()
                Button("選んだ位置で分割") { apply(c,true) }.buttonStyle(MarkButton())
            }.disabled(chosen.isEmpty)
        }.disabled(job.working)
    }
    private func apply(_ c:Clip,_ split:Bool) {
        job.perform {
            let n = chosen.count
            var ids = [UUID]()
            let changed = try editor.apply(split ? "シーンで分割" : "シーンにマーカー") {
                ids = try $0.applyShots(c.id,frames:Array(chosen),splitCuts:split)
            }
            if split, let id = ids.first {
                editor.selection = [id]; boundaries = []; chosen = []; frame = c.start
                editor.playback.seek(frame)
            }
            return !changed ? "選択位置にはすでにマーカーがあります。" : (split ? "\(n+1) カットに分割しました。" : "マーカーを追加しました。")
        }
    }
    private func reframe(_ c:Clip,_ m:MediaItem) -> some View {
        ToolBlock("注目する対象") {
            Picker("対象",selection:$subject) {
                ForEach(ShotAnalysis.Subject.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            HStack {
                Stepper("毎秒 \(sample) 点",value:$sample,in:1...15)
                Spacer()
                Button("動きを解析") {
                    let fps = editor.project.fps
                    job.run("顔や注目領域の動きを解析中") { progress in
                        let path = try await ShotAnalysis.follow(m,clip:c,fps:fps,subject:subject,frequency:sample,progress:progress)
                        try Task.checkCancellation()
                        trail = path; update += 1; pathVisible = true
                        return "\(path.points.count) 点を検出しました。プレビューで構図を確認して適用します。"
                    }
                }.buttonStyle(MarkButton())
            }
        }.disabled(job.working)
    }
    private func framing(_ c:Clip) -> some View {
        ToolBlock("仕上がりの構図") {
            Picker("画面比",selection:$preset) {
                Text("今のサイズ").tag(AspectPreset?.none)
                ForEach(AspectPreset.allCases) { Text($0.label).tag(Optional($0)) }
            }
            ToolHint("画面比を変えると、作品全体の解像度が変わります。動きの補正はこのクリップだけです。")
            Divider()
            Toggle("追従後の映像を表示",isOn:$pathVisible).disabled(trail == nil)
            HStack {
                Text("なめらかさ")
                Slider(value:$smoothing,in:0...2,step:0.1)
            }
            if let trail {
                pathChart(trail)
                Text("水色は左右、白は上下の位置").font(.caption).foregroundStyle(Ink.dim)
            }
            Spacer(minLength:5)
            HStack {
                Button("追従を外す") {
                    editor.edit("追従を外す") { $0.update(c.id) { $0.reframe = nil } }
                    trail = nil; update += 1
                }.buttonStyle(QuietButton()).disabled(c.reframe == nil)
                Spacer()
                Button("構図を適用") {
                    let value = test(c)
                    editor.edit("構図を適用") { $0 = value }
                    job.status = "画面比と構図を適用しました。"
                }.buttonStyle(MarkButton()).disabled(trail == nil || !pathVisible)
            }
        }.disabled(job.working)
    }
    private func pathChart(_ path:MotionTrail) -> some View {
        Canvas { context, size in
            guard let a = path.points.first?.seconds, let b = path.points.last?.seconds, a < b else { return }
            let pts = path.smoothed(window:smoothing).points
            for i in 0...1 {
                var line = Path()
                for (j,p) in pts.enumerated() {
                    let pos = CGPoint(x:(p.seconds-a)*size.width/(b-a),y:(i == 0 ? p.x : p.y)*size.height)
                    if j == 0 { line.move(to:pos) } else { line.addLine(to:pos) }
                }
                context.stroke(line,with:.color(i == 0 ? .cyan : .white),lineWidth:1.5)
            }
        }.frame(height:80).background(Ink.canvas,in:RoundedRectangle(cornerRadius:4))
    }
}
