import SwiftUI
import KomaCore
import KomaRender

struct MotionControls3D:View {
    @Binding var scene:Scene3D
    let id:UUID
    let seconds:Double
    @State private var linked = true
    private var motion:ModelMotion? { scene.models.first(where:{ $0.id == id })?.animation }
    private func update(_ body:(inout ModelMotion) -> Void) {
        guard let i = scene.models.firstIndex(where:{ $0.id == id }),scene.models[i].animation != nil else { return }
        body(&scene.models[i].animation!)
    }
    private func setting<T>(_ path:WritableKeyPath<ModelMotion.Playback,T>,_ initial:T) -> Binding<T> {
        Binding(get:{ (motion?.playback ?? .init())[keyPath:path] },set:{ value in
            guard let g = motion?.group else { return }
            for k in scene.models.indices where scene.models[k].id == id || (linked && scene.models[k].animation?.group == g) {
                scene.models[k].animation?.playback[keyPath:path] = value
            }
            if linked {
                for k in scene.stage.rig.items.indices where scene.stage.rig.items[k].imported?.group == g {
                    scene.stage.rig.items[k].imported?.playback[keyPath:path] = value
                }
            }
        })
    }
    private func shape(_ i:Int) -> Binding<Double> {
        Binding(get:{
            guard let m = motion, m.names.indices.contains(i) else { return 0 }
            return Double(m.animatedWeights(at:seconds)[i])
        },set:{ value in
            update { m in
                guard m.names.indices.contains(i) else { return }
                var v = m.animatedWeights(at:seconds)
                v[i] = Float(value)
                m.setMorph(v,at:seconds,keyframe:false)
            }
        })
    }
    @ViewBuilder var body:some View {
        if let m = motion {
            if !m.actions.isEmpty {
                ToolBlock("モデルの動作") {
                    Picker("動作",selection:setting(\.selected,0)) {
                        Text("基本姿勢").tag(-1)
                        ForEach(m.actions.indices,id:\.self) { i in
                            Text("\(i+1)　\(m.actions[i].name)").tag(i)
                        }
                    }.labelsHidden()
                    if let take = m.active, take.duration > 0 {
                        let t = m.playback.position(seconds,duration:take.duration)
                        Text("\(t, specifier:"%.2f") / \(take.duration, specifier:"%.2f") 秒　\(m.joints.count) 関節").monospacedDigit().foregroundStyle(Ink.dim)
                        Picker("終わり",selection:setting(\.loop,.cycle)) {
                            ForEach(ModelMotion.Loop.allCases) { loop in Text(loop.rawValue).tag(loop) }
                        }
                        StudioSlider("速度",setting(\.rate,1.0),0...10,step:0.05)
                        StudioSlider("開始秒",setting(\.offset,0.0),-take.duration...take.duration,step:min(0.01,take.duration/100))
                        Toggle("逆向きに再生",isOn:setting(\.reverse,false))
                    }
                    if scene.models.filter({ $0.animation?.group == m.group }).count > 1 || scene.stage.rig.items.contains(where:{ $0.imported?.group == m.group }) {
                        Toggle("同じ素材の各部も連動",isOn:$linked)
                        ToolHint("動作と再生設定を機材も含めて変更します。変形の調整は選んだ物体だけに効きます。")
                    }
                }
            }
            if !m.names.isEmpty {
                let keys = m.morphKeys ?? []
                let current = keys.contains { abs($0.seconds-seconds) < 1e-5 }
                ToolBlock("形状の変化") {
                    HStack {
                        Button(current ? "◆ 変形を外す" : "◇ 変形を記録") {
                            update { a in
                                if current { a.removeMorph(at:seconds) }
                                else { a.setMorph(a.animatedWeights(at:seconds),at:seconds,keyframe:true) }
                            }
                        }.buttonStyle(QuietButton(isOn:current))
                        Spacer()
                        Text("\(keys.count) 点").foregroundStyle(Ink.dim)
                        Button("自動に戻す") { update { $0.overrideWeights = nil; $0.morphKeys = nil } }
                            .buttonStyle(QuietButton()).disabled(keys.isEmpty && m.overrideWeights == nil)
                    }
                    ToolHint("記録前は全体を調整します。記録後はそのコマに値が入り、隣り合う値が直線でつながります。")
                    ForEach(m.names.indices,id:\.self) { i in
                        Text(m.names[i]).lineLimit(1).help(m.names[i])
                        StudioSlider("量",shape(i),-1...2)
                    }
                }
            }
        }
    }
}
