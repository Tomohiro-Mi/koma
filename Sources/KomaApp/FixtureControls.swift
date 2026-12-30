import SwiftUI
import KomaCore
import KomaRender

struct FixtureControls:View {
    @Binding var scene:Scene3D
    let cameras:Bool
    let seconds:Double
    let clip:Clip
    let fps:FrameRate
    let job:ToolTask
    @State private var selected:UUID?
    @State private var gap = 1
    private var fixtures:[StageFixture] { scene.stage.rig.items.filter { $0.kind.camera == cameras } }
    private var current:StageFixture? {
        if cameras { return scene.stage.rig.active(at:seconds) }
        return fixtures.first(where:{ $0.id == selected }) ?? fixtures.first
    }
    private var hasCut:Bool { scene.stage.rig.cuts.contains { abs($0.seconds-seconds) < 0.00001 } }
    private func choose(_ id:UUID?) {
        if cameras {
            if scene.stage.rig.cuts.isEmpty { scene.stage.rig.camera = id }
            else { scene.stage.rig.cut(at:seconds,to:id) }
        } else { selected = id }
    }
    private func edit(_ id:UUID,_ action:(inout StageFixture) -> Void) {
        guard let index = scene.stage.rig.items.firstIndex(where:{ $0.id == id }) else { return }
        action(&scene.stage.rig.items[index])
    }
    private func fixture(_ item:StageFixture) -> Binding<StageFixture> {
        Binding(get:{ scene.stage.rig.items.first { $0.id == item.id } ?? item },set:{ value in edit(item.id) { $0 = value } })
    }
    private func pose(_ item:StageFixture) -> Binding<StageFixture.Pose> {
        Binding(get:{fixture(item).wrappedValue.sample(at:seconds)},set:{ p in edit(item.id) { $0.setPose(p,at:seconds) } })
    }
    var body:some View {
        ToolBlock(cameras ? "撮影カメラ" : "追加の照明") {
            HStack {
                if !fixtures.isEmpty {
                    Picker(cameras ? "表示" : "光源",selection:Binding<UUID?>(get:{current?.id},set:choose)) {
                        if cameras { Text("標準の周回カメラ").tag(nil as UUID?) }
                        ForEach(Array(fixtures.enumerated()),id:\.element.id) { i,f in
                            Text("\(i+1)　\(f.name)").tag(f.id as UUID?)
                        }
                    }.labelsHidden()
                } else { Text(cameras ? "標準の周回カメラ" : "点光源・スポット・平行光").foregroundStyle(Ink.dim) }
                Spacer(minLength:0)
                Menu("追加") {
                    ForEach(StageFixture.Kind.allCases.filter { $0.camera == cameras }) { k in
                        Button(k.rawValue) {
                            let f = StageFixture(k)
                            scene.stage.rig.items.append(f)
                            choose(f.id)
                        }
                    }
                    if let f = current {
                        Button("複製") {
                            var copy = f; copy.id = UUID();copy.name += " ②"
                            scene.stage.rig.items.append(copy);choose(copy.id)
                        }
                    }
                }.fixedSize().disabled(fixtures.count >= (cameras ? 32:24))
            }
            if cameras && !fixtures.isEmpty {
                HStack {
                    Button(hasCut ? "◆ 切替点を外す":"◇ 視点を記録") {
                        if hasCut { scene.stage.rig.cuts.removeAll { abs($0.seconds-seconds) < 0.00001 } }
                        else { let id = current?.id; scene.stage.rig.cut(at:seconds,to:id) }
                    }.buttonStyle(QuietButton(isOn:hasCut))
                    Spacer()
                    Text("\(scene.stage.rig.cuts.count) カット").foregroundStyle(Ink.dim)
                }
                ToolHint("視点を記録した後、コマを移動してカメラを選ぶと切替点が増えます。")
            }
        }
        if let f = current { settings(f) }
    }
    @ViewBuilder private func settings(_ f:StageFixture) -> some View {
        let v = fixture(f),p = pose(f)
        let keyed = f.keys.contains { abs($0.seconds-seconds) < 1e-5 }
        ToolBlock(f.kind.rawValue) {
            HStack {
                TextField("名前",text:v.name)
                if !cameras { Toggle("点灯",isOn:v.enabled).fixedSize() }
                IconButton(symbol:"trash",name:"この機材を外す") { scene.stage.rig.remove(f.id);selected = nil }
            }
            HStack {
                Button(keyed ? "◆ キーを外す" : "◇ キーを記録") {
                    edit(f.id) { item in
                        if keyed { item.remove(at:seconds) }
                        else { item.setPose(item.sample(at:seconds),at:seconds,record:true) }
                    }
                }.buttonStyle(QuietButton(isOn:keyed))
                Text("\(f.keys.count) 点").foregroundStyle(Ink.dim)
                Spacer()
                Toggle("滑らか",isOn:v.smooth).fixedSize()
            }
            if f.imported != nil {
                ToolHint("読み込んだ動作に、次の値を加えます。")
                take(f)
            }
            if f.kind != .point {
                Picker("注視",selection:v.aim) {
                    Text("手動").tag(nil as UUID?)
                    ForEach(Array(scene.models.enumerated()),id:\.element.id) { i,m in Text("\(i+1)　\(m.label)").tag(m.id as UUID?) }
                }
            }
            if f.kind != .directional || f.aim != nil {
                StudioSlider("X",p.x,-20...20)
                StudioSlider("Y",p.y,-20...20)
                StudioSlider("Z",p.z,-20...20)
            }
            if f.kind != .point {
                if f.aim == nil {
                    StudioSlider("方位",p.yaw,-360...360,step:0.5)
                    StudioSlider("仰角",p.pitch,-180...180,step:0.5)
                }
                if cameras { StudioSlider("傾き",p.roll,-360...360,step:0.5) }
            }
            if cameras {
                if f.kind == .orthographic { StudioSlider("半高",p.halfHeight,0.03...20) }
                else {
                    StudioSlider("縦画角",p.angle,1...170,step:0.5)
                    StudioSlider("開口",p.aperture,0...0.35,step:0.005)
                    if f.aim != nil { Toggle("注視先にピントを合わせる",isOn:v.autoFocus) }
                    if f.aim == nil || !f.autoFocus { StudioSlider("焦点",p.focus,0.01...40) }
                }
                StudioSlider("露出 EV",p.exposure,-10...10,step:0.1)
            } else {
                ColorRow(label:"光の色",value:p.color)
                StudioSlider("強さ",p.intensity,0...max(100,p.wrappedValue.intensity),step:0.05)
                if f.kind != .directional { StudioSlider("範囲",p.range,0...40);ToolHint("範囲 0 は距離による減衰だけを使います。") }
                if f.kind == .spot {
                    StudioSlider("広がり",p.angle,1...179,step:1)
                    StudioSlider("ぼかし",p.falloff,0...1)
                }
            }
            if f.imported != nil || f.aim != nil {
                HStack {
                    Stepper("\(gap) コマごと",value:$gap,in:1...120)
                    Button("キーに変換") { bake(f) }.buttonStyle(QuietButton())
                }
                ToolHint("この機材の素材内の動作と注視を、クリップ全体の位置・回転キーに置き換えます。")
            }
        }
    }
    @ViewBuilder private func take(_ f:StageFixture) -> some View {
        if let motion = f.imported,!motion.actions.isEmpty {
            let b = Binding<ModelMotion.Playback>(get:{fixture(f).wrappedValue.imported?.playback ?? motion.playback},
                set:{ value in edit(f.id) { $0.imported?.playback = value } })
            Picker("動作",selection:b.selected) {
                Text("基本姿勢").tag(-1)
                ForEach(motion.actions.indices,id:\.self) { i in Text(motion.actions[i].name).tag(i) }
            }
            if let take = motion.active,take.duration > 0 {
                Picker("終わり",selection:b.loop) {
                    ForEach(ModelMotion.Loop.allCases) { Text($0.rawValue).tag($0) }
                }
                StudioSlider("速度",b.rate,0...10,step:0.05)
                StudioSlider("開始秒",b.offset,-take.duration...take.duration,step:min(0.01,take.duration/100))
                Toggle("逆向きに再生",isOn:b.reverse)
            }
        }
    }
    private func bake(_ f:StageFixture) {
        let start = clip.designTime(0,fps:fps),n = clip.duration,models = scene.models,step = gap,rate = fps
        job.run("動作を変換しています") { _ in
            let task = Task.detached(priority:.userInitiated) { try f.baked(start:start,frames:n,fps:rate,stride:step,models:models) }
            let result = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
            try Task.checkCancellation()
            edit(f.id) { $0 = result }
            return "\(result.keys.count) 点のキーに変換しました。"
        }
    }
}
