import AppKit
import KomaCore
import KomaRender
import SwiftUI

struct VectorTool:View {
    enum Page:String,CaseIterable { case art = "図形を描く",motion = "曲線に沿わせる" }
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.art
    @Environment(ToolDraft.self) private var changes
    @State private var initialArt:VectorArtwork?
    @State private var initialMotion:MotionRoute?
    @State private var art = VectorArtwork()
    @State private var motion = MotionRoute()
    @State private var enabled = true
    @State private var shapeIndex = 0
    @State private var pathIndex = 0
    @State private var clip:Clip?
    @State private var initial = UUID()
    @State private var frame = 0
    @State private var playingDraft = false
    @State private var version = 0
    @State private var job = ToolTask()
    @State private var controls = true
    @State private var duration = 5
    @State private var changeKeys = false
    @State private var drawTime = 1.15
    @State private var easing = Easing.easeOut
    @State private var loaded = false
    private var p:Project { editor.project }
    private var new:Bool { page == .art && clip?.graphic?.art == nil }
    private var index:Int { min(shapeIndex,art.shapes.count-1) }
    private var sub:Int { min(pathIndex,art.shapes[index].paths.count-1) }
    private var shape:Binding<VectorShape> { Binding(get:{art.shapes[index]},set:{ art.shapes[index] = $0 }) }
    private var path:Binding<VectorSubpath> {
        page == .motion ? $motion.path : Binding(get:{art.shapes[index].paths[sub]},set:{art.shapes[index].paths[sub] = $0})
    }
    private var result:Clip {
        if page == .motion, var c = clip { c.rig.route = enabled ? motion : nil; return c }
        var c = (new ? nil : clip) ?? art.clip(start:editor.playhead,duration:duration*p.fps,fps:p.fps)
        if new { c.id = initial }
        c.graphic?.art = art
        if new || changeKeys {
            c.keyframes[AnimProperty.draw.rawValue] = nil
            c.setBase(.draw,1)
            let end = min(c.duration-1,p.frames(drawTime))
            if drawTime > 0,end > 0 {
                c.setKeyframe(.draw,at:0,value:0);c.setKeyframe(.draw,at:end,value:1,easing:easing)
            }
        }
        return c
    }
    private var draft:Project {
        var copy = p
        let c = result
        if new { copy.place(c,onTrack:nil) }
        else { copy.update(c.id) { $0 = c } }
        return copy
    }
    private func load() {
        clip = editor.visualTarget
        if let c = clip {
            if let a = c.graphic?.art { art = a }
            if let route = c.composite?.route { motion = route; page = .motion }
            else if c.graphic?.art == nil,c.content != .adjustment { page = .motion }
            if c.isTitle && c.composite?.route == nil { motion.mode = .letters;motion.from = 0.5;motion.to = 0.5 }
        }
        initialArt = art;initialMotion = motion
        resetFrame();loaded = true
    }
    private func resetFrame() {
        if new { frame = result.start+min(result.duration-1,Int(1.5*Double(p.fps))) }
        else if let c = clip { frame = editor.playhead.clamped(to:c.start...(c.end-1)) }
        version += 1
    }
    var body:some View {
        HStack {
            Picker("操作",selection:$page) {
                Text(Page.art.rawValue).tag(Page.art)
                if clip != nil && clip?.content != .adjustment { Text(Page.motion.rawValue).tag(Page.motion) }
            }.pickerStyle(.segmented).labelsHidden().frame(width:249)
            Spacer()
            Button("SVG を開く…") { read() }.buttonStyle(QuietButton())
            if page == .art { Button("SVG に保存…") { write() }.buttonStyle(QuietButton()) }
        }
        HStack(alignment:.top,spacing:16) {
            VStack(alignment:.leading,spacing:10) {
                if loaded { preview }
                Spacer(minLength:0)
            }.frame(maxWidth:.infinity)
            ScrollView {
                VStack(alignment:.leading,spacing:9) {
                    if page == .art { drawing; colorPanel } else { travel }
                }.padding(.trailing,3)
            }.frame(width:296)
        }.disabled(job.working)
        HStack {
            ToolStatus(job);Spacer()
            Button(new ? "図形を追加" : "変更を適用") { save() }.buttonStyle(MarkButton()).disabled(job.working)
        }
        .onAppear { if !loaded { load() } }
        .onChange(of:art) { version += 1 }
        .onChange(of:motion) { version += 1 }
        .onChange(of:enabled) { version += 1 }
        .onChange(of:page) { resetFrame() }
        .onChange(of:duration) { frame = min(result.end-1,frame);version += 1 }
        .onChange(of:drawTime) { version += 1 }
        .onChange(of:changeKeys) { version += 1 }
        .onChange(of:easing) { version += 1 }
        .onChange(of:version) {
            guard loaded else { return }
            changes.label = "図形と経路"
            changes.dirty = art != initialArt || motion != initialMotion || !enabled || duration != 5 || changeKeys || drawTime != 1.15 || easing != .easeOut
        }
    }
    @ViewBuilder private var preview:some View {
        ZStack {
            Color.black
            DraftPreview(project:draft,frame:frame,pixels:860,version:version,range:result.range,onActive:{ playingDraft = $0 })
                .aspectRatio(p.settings.aspect,contentMode:.fit)
                .overlay {
                    if !playingDraft && controls && (page == .art || enabled) {
                        ContourHandles(shape:path.contour,closed:path.wrappedValue.closed,editing:path.wrappedValue.contour.points.count <= 512)
                    }
                }
        }.clipShape(RoundedRectangle(cornerRadius:7)).frame(maxHeight:300)
        ClipScrubber(clip:result,fps:p.fps,frame:$frame)
        HStack {
            Toggle("制御点",isOn:$controls)
            Spacer()
            Toggle("閉じる",isOn:path.closed)
            Button("反転") { path.wrappedValue = path.wrappedValue.reversed() }.buttonStyle(QuietButton())
            Menu("形") {
                Button("波形") { path.wrappedValue = .wave }
                Button("円周") { path.wrappedValue = .circle(aspect:p.settings.aspect) }
                Button("水平な線") { path.wrappedValue = VectorSubpath([CurveKnot(0.1,0.5),CurveKnot(0.9,0.5)]) }
                Button("四角") { path.wrappedValue = VectorSubpath(Contour(.box).points,closed:true) }
            }.fixedSize()
        }
        if path.wrappedValue.contour.points.count > 512 { ToolHint("頂点が 512 点を超える線は、制御点の編集を省略します。") }
        else { ToolHint("白い点をドラッグして移動、ダブルクリックで曲線に。右クリックで点を増減できます。制御点は配置や回転の前の座標です。") }
    }
    @ViewBuilder private var drawing:some View {
        ToolBlock("図形とパス") {
            HStack {
                Picker("図形",selection:$shapeIndex) {
                    ForEach(Array(art.shapes.enumerated()),id:\.element.id) { i,s in
                        Text(s.label.isEmpty ? "図形 \(i+1)" : s.label).tag(i)
                    }
                }.labelsHidden().onChange(of:shapeIndex) { pathIndex = 0 }
                IconButton(symbol:"plus",name:"図形を重ねる",isEnabled:art.shapes.count < 1024) {
                    art.shapes.append(VectorShape());shapeIndex = art.shapes.count-1;pathIndex = 0
                }
                IconButton(symbol:"trash",name:"選択中の図形を外す",isEnabled:art.shapes.count > 1) {
                    let n = index;shapeIndex = max(0,n-1);pathIndex = 0;art.shapes.remove(at:n)
                }
            }
            HStack {
                Picker("線",selection:$pathIndex) {
                    ForEach(art.shapes[index].paths.indices,id:\.self) { i in Text("パス \(i+1)").tag(i) }
                }.labelsHidden()
                IconButton(symbol:"plus",name:"同じ図形に線を追加") {
                    art.shapes[index].paths.append(.circle(aspect:p.settings.aspect));pathIndex = art.shapes[index].paths.count-1
                }
                IconButton(symbol:"trash",name:"線を外す",isEnabled:art.shapes[index].paths.count > 1) {
                    let n = sub;pathIndex = max(0,n-1);art.shapes[index].paths.remove(at:n)
                }
            }
            if clip != nil,clip?.content != .adjustment {
                Button("この線を移動経路に使う") { motion.path = path.wrappedValue;enabled = true;page = .motion }.buttonStyle(QuietButton())
            }
        }
        ToolBlock("描画の進み") {
            if new { Stepper("図形の長さ　\(duration) 秒",value:$duration,in:1...600) }
            else { Toggle("描画のキーを設定し直す",isOn:$changeKeys) }
            if new || changeKeys {
                StudioSlider("描く秒数",$drawTime,0...min(120,max(1,Double(result.duration)/Double(p.fps))),step:0.05)
                Picker("速度",selection:$easing) { ForEach(Easing.allCases,id:\.self) { Text($0.label).tag($0) } }
            }
            StudioSlider("開始点",$art.trimStart,0...1,percent:true)
            StudioSlider("線の長さ",$art.trimLength,0.01...1,percent:true)
            Toggle("図形を順に描く",isOn:$art.sequential)
            Toggle("塗りも徐々に表示",isOn:$art.drawFill)
        }
    }
    private var colorPanel:some View {
        ToolBlock("色と線") {
            ColorRow(label:"線",value:shape.stroke)
            StudioSlider("線の濃さ",shape.stroke.a,0...1,percent:true)
            StudioSlider("太さ",shape.width,0...0.2,step:0.001)
            StudioSlider("破線",shape.dash,0...0.12,step:0.001)
            if shape.wrappedValue.dash > 0 { StudioSlider("流れ",$art.march,-1...1) }
            Toggle("角と線端を丸める",isOn:shape.round)
            Toggle("塗り",isOn:Binding(get:{shape.wrappedValue.fill.a > 0 || shape.wrappedValue.gradient != nil},set:{ v in
                if !v { shape.gradient.wrappedValue = nil }
                shape.fill.a.wrappedValue = v ? 1 : 0
            }))
            if shape.wrappedValue.fill.a > 0 || shape.wrappedValue.gradient != nil {
                Toggle("グラデーション",isOn:Binding(get:{shape.wrappedValue.gradient != nil},set:{ shape.gradient.wrappedValue = $0 ? VectorGradient() : nil }))
                if let g = shape.wrappedValue.gradient {
                    ColorRow(label:"始点",value:swatch(0,g));ColorRow(label:"終点",value:swatch(g.colors.count-1,g))
                } else { ColorRow(label:"塗り色",value:shape.fill) }
                Toggle("重なった内側を抜く",isOn:shape.evenOdd)
            }
            StudioSlider("不透明度",shape.opacity,0...1,percent:true)
        }
    }
    private func swatch(_ i:Int,_ g:VectorGradient) -> Binding<RGBA> {
        Binding(get:{g.colors[i]},set:{ c in
            guard var current = shape.wrappedValue.gradient,current.colors.indices.contains(i) else { return }
            current.colors[i] = c; shape.gradient.wrappedValue = current
        })
    }

    private var travel:some View {
        ToolBlock(clip?.name ?? "移動経路") {
            Toggle("曲線を適用",isOn:$enabled)
            if clip?.isTitle == true {
                Picker("文字",selection:$motion.mode) {
                    ForEach(MotionRoute.Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
                .onChange(of:motion.mode) {
                    motion.from = motion.mode == .letters ? 0.5 : 0
                    motion.to = motion.mode == .letters ? 0.5 : 1
                }
            }
            if enabled {
                Toggle("進む方向に傾ける",isOn:$motion.oriented)
                if motion.mode == .letters { StudioSlider("文字間",$motion.spread,0.25...4,step:0.05) }
                Picker("再生",selection:$motion.loop) {
                    ForEach(MotionRoute.Loop.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("なめらかに加減速",isOn:$motion.ease)
                StudioSlider("始点",$motion.from,0...1,percent:true)
                StudioSlider("終点",$motion.to,0...1,percent:true)
                StudioSlider("開始秒",$motion.start,0...max(1,Double(result.duration)/Double(p.fps)+(result.designOffset ?? 0)),step:0.05)
                StudioSlider("所要秒",$motion.duration,0.05...max(5,Double(result.duration)/Double(p.fps)),step:0.05)
                if motion.mode == .letters {
                    ToolHint("始点と終点を同じ位置にすると静止します。横書きで座布団のない題字が適しています。")
                } else {
                    ToolHint("素材の位置を基準に移動します。経路どおりに配置するには位置を中央に戻してください。")
                }
            }
        }
    }
    private func read() {
        guard let file = ToolFile.choose(["svg"],message:"選択した SVG で編集中の図形を入れ替えます。") else { return }
        let size = p.settings.size
        job.run("図形を解析しています") { _ in
            let result = try await Task.detached(priority:.userInitiated) {
                let props = try file.resourceValues(forKeys:[.fileSizeKey])
                guard (props.fileSize ?? 0) <= 12*1024*1024 else { throw StudioError("SVG は 12 MB までです。") }
                return try SVGArtwork.read(Data(contentsOf:file),canvas:size)
            }.value
            try Task.checkCancellation()
            pathIndex = 0;shapeIndex = 0;art = result.artwork;page = .art;controls = false
            return "\(art.shapes.count) 個の図形を読み込みました。" + result.notes.prefix(2).joined()
        }
    }
    private func write() {
        job.perform { try ToolFile.save(SVGArtwork.write(art,canvas:p.settings.size),p.name+"-図形","svg") ?? "" }
    }
    private func save() {
        job.perform {
            let c = result
            try c.graphic?.art?.validate()
            try editor.apply(page == .art ? "ベクター図形" : "移動経路") { project in
                if new { project.place(c,onTrack:nil) }
                else {
                    guard let l = project.locate(c.id),!project.tracks[l.track].isLocked else { throw StudioError("トラックのロックを解除してください。") }
                    project.update(c.id) { $0 = c }
                }
                try project.validateLayers()
            }
            editor.selection = [c.id];editor.playback.seek(frame)
            changes.dirty = false;dismiss();return ""
        }
    }
}

