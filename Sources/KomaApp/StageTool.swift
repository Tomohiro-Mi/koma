import AppKit
import KomaCore
import KomaRender
import SwiftUI

struct StageTool: View {
    enum Page:String,CaseIterable { case shape = "物体",material = "材質",light = "照明・床",lens = "カメラ",particles = "粒子" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var changes
    @State private var initial:Scene3D?
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.shape
    @State private var scene = Scene3D(Model3D(.torus))
    @State private var modelID:UUID?
    @State private var job = ToolTask()
    @State private var frame = 0
    @State private var origin:Clip?
    @State private var version = 0
    @State private var label = "Koma"
    @State private var font = "HiraginoSans-W7"
    @State private var depth = 0.20
    @State private var length = 5
    @State private var spin = false
    @State private var staticCamera = false
    @State private var loaded = false
    @State private var starter = true
    @State private var privatePreview = false
    @State private var previewID = UUID()

    private var fps:FrameRate { editor.project.fps }
    private var chosen:Int { scene.models.firstIndex(where:{ $0.id == modelID }) ?? 0 }
    private var timing:Clip {
        var c = origin ?? scene.clip(start:0,duration:length*fps)
        c.scene = scene
        if origin == nil && !spin || staticCamera {
            for k:AnimProperty in [.orbit,.tilt,.distance,.lightAngle] { c.keyframes[k.rawValue] = nil }
        }
        return c
    }
    private var seconds:Double { timing.designTime(Double(frame-timing.start),fps:fps) }
    private var draft:Project {
        if let origin,!privatePreview {
            var p = editor.project
            p.update(origin.id) { $0 = timing }
            return p
        }
        var p = Project(name:"Studio",settings:editor.project.settings)
        p.id = previewID; p.tracks[0].clips = [timing]
        return p
    }
    private var active:Model3D { scene.models[chosen].sample(at:seconds) }
    private func edit<T>(_ key:WritableKeyPath<Model3D,T>,keyed:Bool = false) -> Binding<T> {
        Binding(get:{ active[keyPath:key] },set:{ new in
            var v = active
            v[keyPath:key] = new
            if keyed && v.poses?.isEmpty == false { v.record(at:seconds) }
            scene.models[chosen] = v
            starter = false
        })
    }
    private var materials:Binding<SurfaceMaps> { edit(\.surface) }
    private var emission:Binding<ParticleEmitter> {
        Binding(get:{active.particles ?? ParticleEmitter()},set:{scene.models[chosen].particles = $0})
    }

    var body:some View {
        HStack {
            Text(origin == nil ? "新しい 3D シーン" : origin?.name ?? "シーン").fontWeight(.medium).lineLimit(1)
            Spacer()
            Picker("操作",selection:$page) {
                ForEach(Page.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).frame(width:423).labelsHidden()
        }
        HStack(alignment:.top,spacing:16) {
            VStack(alignment:.leading,spacing:10) {
                if loaded {
                    DraftPreview(project:draft,frame:frame,pixels:800,version:version,range:timing.range).frame(maxHeight:268)
                    ClipScrubber(clip:timing,fps:fps,frame:$frame)
                }
                HStack {
                    if origin == nil {
                        Stepper("\(length) 秒",value:$length,in:1...600)
                        Spacer()
                        Toggle("カメラを周回",isOn:$spin)
                    } else { Toggle("3D だけで確認",isOn:$privatePreview) }
                }
                ToolBlock("") {
                    HStack {
                        Picker("物体",selection:Binding(get:{scene.models[chosen].id},set:{modelID = $0})) {
                            ForEach(Array(scene.models.enumerated()),id:\.element.id) { i,o in Text("\(i+1)　\(o.label)").tag(o.id) }
                        }.labelsHidden()
                        Menu("追加") {
                            ForEach(Model3D.Kind.allCases.filter { $0 != .obj },id:\.self) { k in
                                Button(k.label) { append([Model3D(k)]) }
                            }
                            Button("モデルを読み込む…") { read() }
                            Button("複製") { var o = active; o.id = UUID(); o.x += 0.3; append([o]) }
                        }.fixedSize()
                        IconButton(symbol:"trash",name:"この物体を外す",isEnabled:scene.models.count > 1) {
                            let removed = scene.models.remove(at:chosen)
                            for k in scene.stage.rig.items.indices where scene.stage.rig.items[k].aim == removed.id { scene.stage.rig.items[k].aim = nil }
                            modelID = scene.models.first?.id
                        }
                    }
                    keys
                }
                Spacer(minLength:0)
            }.frame(maxWidth:.infinity)
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    switch page {
                    case .shape: object
                    case .material: material
                    case .light: lighting
                    case .lens: camera
                    case .particles: particles
                    }
                }
            }.frame(width:293)
        }.disabled(job.working)
        HStack {
            ToolStatus(job)
            Spacer()
            Button(origin == nil ? "タイムラインに追加" : "シーンを更新") { save() }.buttonStyle(MarkButton()).disabled(job.working)
        }
        .onAppear {
            guard !loaded else { return }
            if let c = editor.visualTarget,let s = c.scene,!s.models.isEmpty {
                origin = c; scene = s; frame = editor.playhead.clamped(to:c.start...(c.end-1)); starter = false
            }
            modelID = scene.models.first?.id; initial = scene; loaded = true
        }
        .onChange(of:scene) { changed() }
        .onChange(of:spin) { changed() }
        .onChange(of:staticCamera) { changed() }
        .onChange(of:privatePreview) { version += 1 }
        .onChange(of:length) { frame = min(frame,timing.end-1); changed() }
    }

    private func changed() {
        version += 1
        guard loaded else { return }
        changes.label = "3D シーン"
        changes.dirty = scene != initial || staticCamera || spin || length != 5
    }
    private var keys:some View {
        let poses = active.poses ?? [], t = seconds
        let current = poses.contains { abs($0.seconds-t) < 0.00001 }
        let before = poses.last { $0.seconds < t-0.00001 }
        let after = poses.first { $0.seconds > t+0.00001 }
        return HStack {
            Button(current ? "◆ 姿勢を外す" : "◇ 姿勢を記録") {
                var v = active
                if current { v.forget(at:t) } else { v.record(at:t) }
                scene.models[chosen] = v; starter = false
            }.buttonStyle(QuietButton(isOn:current))
            Text("\(poses.count) 点").foregroundStyle(Ink.dim)
            Spacer()
            IconButton(symbol:"chevron.left",name:"前の姿勢",isEnabled:before != nil) { if let before { move(before) } }
            IconButton(symbol:"chevron.right",name:"次の姿勢",isEnabled:after != nil) { if let after { move(after) } }
        }
    }
    private func move(_ key:ModelPose) {
        let c = timing
        frame = (c.start+editor.project.frames(key.seconds-(c.designOffset ?? 0))).clamped(to:c.start...(c.end-1))
    }
    @ViewBuilder private var object:some View {
        ToolBlock("立体文字とモデル") {
            HStack {
                TextField("立体にする文字",text:$label)
                Picker("フォント",selection:$font) {
                    Text("角ゴシック").tag("HiraginoSans-W7")
                    Text("明朝").tag("HiraMinProN-W6")
                    Text("丸ゴシック").tag("HiraMaruProN-W4")
                    Text("Avenir").tag("AvenirNext-Bold")
                    Text("Helvetica").tag("Helvetica-Bold")
                    Text("Georgia").tag("Georgia-Bold")
                }.labelsHidden().frame(width:111)
            }
            StudioSlider("厚み",$depth,0.02...1)
            HStack {
                Button("立体文字を追加") {
                    let a = label,f = font,d = depth
                    job.run("文字を立体にしています") { _ in
                        let model = try await Task.detached(priority:.userInitiated) { try ExtrudedType.make(a,font:f,depth:d) }.value
                        try Task.checkCancellation()
                        append([model])
                        return "立体文字を追加しました。"
                    }
                }.buttonStyle(QuietButton()).disabled(label.isEmpty)
                Spacer()
                Button("読み込む…") { read() }.buttonStyle(QuietButton())
            }
            ToolHint("GLB・glTF・USDZ・OBJ・STL・PLY に対応。読み込み後は形状を作品に保存します。")
        }
        if active.animation != nil {
            MotionControls3D(scene:$scene,id:active.id,seconds:seconds).id(active.id)
        }
        ToolBlock("位置と回転") {
            StudioSlider("X",edit(\.x,keyed:true),-6...6)
            StudioSlider("Y",edit(\.y,keyed:true),-6...6)
            StudioSlider("Z",edit(\.z,keyed:true),-6...6)
            StudioSlider("大きさ",edit(\.scale,keyed:true),0.01...8)
            StudioSlider("回転 X",edit(\.pitch,keyed:true),-360...360,step:1)
            StudioSlider("回転 Y",edit(\.yaw,keyed:true),-720...720,step:1)
            StudioSlider("回転 Z",edit(\.roll,keyed:true),-360...360,step:1)
            StudioSlider("毎秒 Y",edit(\.spin),-360...360,step:1)
            Toggle("姿勢をなめらかにつなぐ",isOn:Binding(get:{active.smoothPoses ?? true},set:{scene.models[chosen].smoothPoses = $0}))
            ToolHint("一度姿勢を記録すると、位置・回転・大きさ・色の調整で、そのコマの姿勢を更新します。")
        }
    }

    @ViewBuilder private var material:some View {
        ToolBlock(active.label) {
            ColorRow(label:"基本色",value:edit(\.tint,keyed:true))
            StudioSlider("金属感",edit(\.metal),0...1)
            StudioSlider("粗さ",edit(\.roughness),0.03...1)
            StudioSlider("発光",materials.emission,0...4)
            Toggle("ワイヤーフレーム",isOn:materials.wire)
            Toggle("照明の影響を受けない",isOn:materials.details.unlit)
            Toggle("半透明を重ねる",isOn:materials.details.blend)
            if materials.details.blend.wrappedValue {
                StudioSlider("不透明度",edit(\.tint,keyed:true).a,0...1,percent:true)
                ToolHint("物体の中心が遠い順に重ねます。互いに交差する面では順番が前後することがあります。")
            }
        }
        ToolBlock("テクスチャ") {
            map("色・アルファ",materials.base)
            map("法線",materials.normal)
            map("粗さ・金属",materials.material)
            if materials.normal.wrappedValue != nil { StudioSlider("凹凸",materials.details.normalScale,0...3) }
            map("遮蔽",materials.details.occlusion)
            if materials.details.occlusion.wrappedValue != nil { StudioSlider("遮蔽量",materials.details.occlusionStrength,0...1) }
            map("発光",materials.details.emissive)
            ColorRow(label:"発光色",value:materials.details.glow)
            StudioSlider("強さ",materials.details.power,0...10,step:0.05)
            StudioSlider("反復",materials.tile,0.1...10,step:0.1)
            StudioSlider("透過境界",materials.threshold,0...1)
            ToolHint("基本色に画像の色を掛けます。画像どおりの色に近づけるには白を指定します。粗さは G、金属感は B チャンネルです。")
        }
    }
    private func map(_ name:String,_ binding:Binding<Data?>) -> some View {
        HStack {
            Text(name).lineLimit(1)
            Spacer()
            if let d = binding.wrappedValue {
                Text(ByteCountFormatter.string(fromByteCount:Int64(d.count),countStyle:.file)).font(.caption).foregroundStyle(Ink.dim)
            }
            Button(binding.wrappedValue == nil ? "選択…" : "変更…") {
                guard let url = ToolFile.choose(["png","jpg","jpeg","tiff"]) else { return }
                job.perform {
                    let n = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max
                    guard n <= 32*1024*1024 else { throw StudioError("テクスチャは 32 MB 以下にしてください。") }
                    binding.wrappedValue = try ModelImport.checkedTexture(Data(contentsOf:url))
                    return "材質を更新しました。"
                }
            }.buttonStyle(QuietButton())
            if binding.wrappedValue != nil { IconButton(symbol:"xmark",name:"画像を外す") { binding.wrappedValue = nil } }
        }
    }

    @ViewBuilder private var lighting:some View {
        FixtureControls(scene:$scene,cameras:false,seconds:seconds,clip:timing,fps:fps,job:job)
        ToolBlock("主光と補助光") {
            ColorRow(label:"主光",value:$scene.lightColor)
            StudioSlider("向き",$scene.lightAngle,-180...180,step:1)
            StudioSlider("高さ",$scene.lightHeight,-90...90,step:1)
            StudioSlider("強さ",$scene.intensity,0...6)
            ColorRow(label:"補助光",value:$scene.stage.fillColor)
            StudioSlider("向き",$scene.stage.fillAngle,-180...180,step:1)
            StudioSlider("高さ",$scene.stage.fillHeight,-90...90,step:1)
            StudioSlider("強さ",$scene.stage.fill,0...4)
            StudioSlider("環境光",$scene.ambient,0...2)
            StudioSlider("輪郭光",$scene.rim,0...2)
            map("環境の反射",$scene.stage.environment)
            if scene.stage.environment != nil {
                StudioSlider("回転",$scene.stage.environmentAngle,-180...180,step:1)
                StudioSlider("反射",$scene.stage.reflection,0...6)
            }
        }
        ToolBlock("床と影") {
            Picker("床",selection:$scene.stage.ground) {
                ForEach(Stage3D.Ground.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if scene.stage.ground == .floor { ColorRow(label:"床の色",value:$scene.stage.groundColor) }
            if scene.stage.ground != .none { StudioSlider("床の高さ",$scene.stage.floorY,-5...2) }
            Toggle("主光で影を落とす",isOn:$scene.stage.shadows)
            if scene.stage.shadows {
                StudioSlider("濃さ",$scene.stage.opacity,0...1)
                StudioSlider("柔らかさ",$scene.stage.softness,0...4)
            }
            ToolHint("「影だけ」では床を透明にし、下の映像に影を重ねます。")
        }.onChange(of:scene.stage.ground) { if scene.stage.ground == .shadow { scene.stage.shadows = true } }
    }
    @ViewBuilder private var camera:some View {
        FixtureControls(scene:$scene,cameras:true,seconds:seconds,clip:timing,fps:fps,job:job)
        if scene.stage.rig.active(at:seconds) == nil { orbit }
        StudioSlider("拍で寄る",$scene.bpmResponse,0...1)
    }
    private var orbit:some View {
        ToolBlock("カメラと被写界深度") {
            if let origin, [.orbit,.tilt,.distance,.lightAngle].contains(where:{ origin.hasKeyframes($0) }) {
                Toggle("カメラと光の既存キーを外す",isOn:$staticCamera)
                ToolHint("既存のキーがある場合、その値が優先されます。個別のキーは右のインスペクタで調整できます。")
            }
            StudioSlider("方位",$scene.yaw,-360...360,step:1)
            StudioSlider("仰角",$scene.pitch,-89...89,step:1)
            StudioSlider("距離",$scene.distance,1.1...30)
            StudioSlider("画角",$scene.fieldOfView,15...100,step:1)
            Toggle("平行投影",isOn:$scene.stage.orthographic)
            if !scene.stage.orthographic {
                StudioSlider("開口",$scene.stage.aperture,0...0.35,step:0.005)
                StudioSlider("焦点距離",$scene.stage.focus,0.4...20)
                Button("注視点にピントを合わせる") { scene.stage.focus = timing.value(.distance,atLocal:Double(frame-timing.start)) }.buttonStyle(QuietButton())
                ToolHint("開口を上げると、ピントから外れた前後がぼけます。7 視点を合成するため描画に時間がかかります。")
            }
            StudioSlider("注視 X",$scene.stage.targetX,-3...3)
            StudioSlider("注視 Y",$scene.stage.targetY,-3...3)
            StudioSlider("注視 Z",$scene.stage.targetZ,-3...3)
        }
    }
    private var particles:some View {
        ToolBlock("3D パーティクル") {
            Toggle("選択した物体を放出",isOn:Binding(get:{ active.particles != nil },set:{ scene.models[chosen].particles = $0 ? ParticleEmitter() : nil }))
            if active.particles != nil {
                Stepper("粒子数　\(emission.count.wrappedValue)",value:emission.count,in:1...2000)
                Stepper("乱数の種　\(emission.seed.wrappedValue)",value:emission.seed,in:0...100000)
                StudioSlider("寿命 秒",emission.life,0.2...12,step:0.05)
                StudioSlider("初速",emission.velocity,0...6)
                StudioSlider("開き角",emission.cone,0...180,step:1)
                StudioSlider("重力",emission.gravity,-3...9.8)
                StudioSlider("回転",emission.spin,-360...360,step:1)
                StudioSlider("倍率",emission.radius,0.01...1)
                Toggle("同時に放出",isOn:emission.burst)
                Toggle("一度だけ放出",isOn:emission.forces.oneShot)
                StudioSlider("開始秒",emission.forces.start,0...max(1,Double(timing.duration)/Double(fps)))
                StudioSlider("風 X",emission.forces.windX,-4...4)
                StudioSlider("風 Z",emission.forces.windZ,-4...4)
                StudioSlider("横抵抗",emission.forces.drag,0...6)
                StudioSlider("乱れ",emission.forces.turbulence,0...2)
                Toggle("床で跳ね返る",isOn:emission.forces.collision)
                if emission.forces.collision.wrappedValue {
                    StudioSlider("床の高さ",$scene.stage.floorY,-5...2)
                    StudioSlider("反発",emission.forces.restitution,0...1)
                    StudioSlider("摩擦",emission.forces.friction,0...1)
                    ToolHint("重力が正のとき、粒子の中心と床面で衝突を判定します。")
                }
                ToolHint("複雑な物体は描画頂点の上限に合わせて粒子数を制限します。")
            } else { ToolHint("立体文字や読み込んだ形状も、粒子の一つとして使えます。") }
        }
    }
    private func append(_ models:[Model3D]) {
        guard let first = models.first else { return }
        if starter { scene.models = models; starter = false }
        else { scene.models.append(contentsOf:models) }
        modelID = first.id
    }
    private func read() {
        guard let url = ToolFile.choose(ModelImport.extensions,message:"3D 形状を選択します") else { return }
        job.run("3D 素材を読み込んでいます") { _ in
            let asset = try await Task.detached(priority:.userInitiated) { try ModelImport.read(url) }.value
            try Task.checkCancellation()
            let fresh = starter
            var rig = scene.stage.rig
            rig.items += asset.fixtures
            let cameras = asset.fixtures.filter { $0.kind.camera }
            if fresh,let first = cameras.first { rig.camera = first.id }
            try rig.validate()
            append(asset.models)
            scene.stage.rig = rig
            let extra = asset.fixtures.isEmpty ? "" : "・カメラ \(cameras.count) 台・照明 \(asset.fixtures.count-cameras.count) 灯"
            return "\(asset.models.count) 物体・三角形 \(asset.triangles) 枚\(extra)　" + asset.notes.joined()
        }
    }
    private func save() {
        job.perform {
            try scene.validate()
            if let reason = Studio3D.shared.failure { throw StudioError(reason) }
            if let origin {
                let result = timing
                guard let i = editor.project.locate(origin.id), !editor.project.tracks[i.track].isLocked else { throw StudioError("トラックのロックを解除してください。") }
                editor.edit("3D スタジオ") { $0.update(origin.id) { $0 = result } }; editor.playback.seek(frame)
            } else { editor.addScene(scene,at:editor.playhead,seconds:Double(length),orbit:spin) }
            changes.dirty = false; dismiss(); return ""
        }
    }
}
