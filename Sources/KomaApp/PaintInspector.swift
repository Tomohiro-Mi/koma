import KomaCore
import SwiftUI

struct PaintInspector:View {
    typealias Stroke = PaintLayer.Stroke
    @Binding var stroke:Stroke
    let isNew:Bool
    let clip:Clip
    let project:Project
    let time:Double
    @Binding var frame:Int
    @Binding var autoStep:Bool
    let go:(Double)->Void
    let capture,removePlate:()->Void
    let plate:Bool
    let choose:()->Void
    @State private var shape = false
    @State private var expanded = false
    @State private var source = false
    private func row(_ name:String,_ value:Binding<ScalarCurve>,_ range:ClosedRange<Double>,
                     _ limits:ClosedRange<Double>? = nil) -> some View {
        CurveControl(label:name,curve:value,time:time,range:range,limits:limits ?? range,step:0.001,go:go)
    }
    var body:some View {
        Picker("道具",selection:$stroke.mode) {
            ForEach(Stroke.Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
        }
        if stroke.mode == .brush {
            HStack {
                ColorRow(label:"色",value:$stroke.color)
                Button("採取") { choose() }.buttonStyle(QuietButton())
            }
        }
        if stroke.mode == .clone { clone }
        timing
        StudioSlider("太さ",$stroke.diameter,0.0001...max(0.3,stroke.diameter),step:0.001)
        StudioSlider("ぼかし",$stroke.softness,0...1,percent:true)
        if isNew { StudioSlider("濃さ",$stroke.opacity.value,0...1,percent:true) }
        else { row("濃さ",$stroke.opacity,0...1) }
        if stroke.mode == .brush || stroke.mode == .clone {
            Picker("合成",selection:$stroke.blend) {
                ForEach(BlendMode.allCases,id:\.self) { Text($0.label).tag($0) }
            }
        }
        DisclosureGroup("筆先と筆圧",isExpanded:$shape) {
            VStack(spacing:9) {
                Toggle("ペンタブレットの筆圧で太さを変える",isOn:$stroke.pressure).toggleStyle(.checkbox)
                StudioSlider("真円率",$stroke.roundness,0.01...1)
                StudioSlider("角度 °",$stroke.angle,-180...180,step:0.5)
                StudioSlider("入り抜き",$stroke.taper,0...1)
            }.padding(.vertical,7)
        }
        if !clip.rig.regions.isEmpty || stroke.follow != nil {
            Picker("追従先",selection:$stroke.follow) {
                Text("なし").tag(Optional<UUID>.none)
                ForEach(Array(clip.rig.regions.enumerated()),id:\.element.id) { n,v in
                    Text("\(n+1)　"+v.mode.rawValue).tag(Optional(v.id))
                }
                if let id = stroke.follow,!clip.rig.regions.contains(where:{ $0.id == id }) {
                    Text("参照先がありません").tag(Optional(id))
                }
            }
            ToolHint("マスクの中心に合わせて筆跡を移動します。追跡だけ使う場合はマスクの効果を無効にします。")
        }
        if !isNew {
            DisclosureGroup("筆跡を動かす",isExpanded:$expanded) {
                VStack(spacing:9) {
                    row("横移動",$stroke.dx,-0.5...0.5,-5...5)
                    row("縦移動",$stroke.dy,-0.5...0.5,-5...5)
                    row("太さ 倍",$stroke.size,0...3,0...12)
                    row("始点",$stroke.trimIn,0...1)
                    row("終点",$stroke.trimOut,0...1)
                    ToolHint("始点と終点は筆を置いた位置を 0、離した位置を 1 とします。キーで筆跡を伸ばしたり消したりできます。")
                }.padding(.vertical,7)
            }
        }
    }
    @ViewBuilder private var clone:some View {
        Picker("複製元",selection:$stroke.sample) {
            ForEach(Stroke.Sample.allCases,id:\.self) { Text($0.rawValue).tag($0) }
        }
        if stroke.sample == .other {
            LayerPicker(label:"映像",value:$stroke.layer,choices:LayerChoice.choices(project,for:clip),empty:"選んでください")
        }
        if stroke.sample == .still {
            HStack {
                Button(plate ? "別のコマで上書き":"今のコマを保存") { capture() }.buttonStyle(QuietButton())
                if plate { Button("外す") { removePlate() }.buttonStyle(QuietButton()) }
            }
            ToolHint("同じクリップのスタンプで 1 枚を共有します。撮り直すと保存済みの筆跡も変わります。")
        }
        HStack {
            Button("複製元を採取") { choose() }.buttonStyle(QuietButton())
                .disabled(stroke.sample == .other && stroke.layer == nil || stroke.sample == .still && !plate)
            if isNew { Toggle("位置を合わせる",isOn:$stroke.aligned).toggleStyle(.checkbox) }
        }
        DisclosureGroup("複製元の位置と角度",isExpanded:$source) {
            VStack(spacing:8) {
                StudioSlider("横位置",$stroke.source.x,0...1,step:0.001)
                StudioSlider("縦位置",$stroke.source.y,0...1,step:0.001)
                StudioSlider("拡大",$stroke.copyScale,0.02...5)
                StudioSlider("角度 °",$stroke.copyAngle,-180...180,step:0.5)
                Toggle("左右を反転",isOn:$stroke.flip).toggleStyle(.checkbox)
            }.padding(.vertical,7)
        }
    }
    @ViewBuilder private var timing:some View {
        Picker("表示",selection:Binding(get:{ stroke.timing },set:{ v in
            stroke.timing = v
            if v == .frame { stroke.span = 1/Double(project.fps) }
            else if v == .write { stroke.span = max(1/Double(project.fps),Double(stroke.points.last?.w ?? 0)) }
        })) {
            ForEach(Stroke.Timing.allCases,id:\.self) { Text($0.rawValue).tag($0) }
        }
        if !isNew && stroke.timing != .all {
            HStack {
                let offset = Int(((stroke.time-(clip.designOffset ?? 0))*Double(project.fps)).rounded())
                Text(Timecode.smpte(max(0,clip.start+offset),fps:project.fps)).monospacedDigit()
                Spacer()
                Button("現在位置から") { stroke.time = time }.buttonStyle(QuietButton())
            }
        }
        if stroke.timing == .range || stroke.timing == .write && !isNew {
            let limit = max(1,Double(clip.duration)/Double(project.fps),stroke.span)
            StudioSlider("秒数",$stroke.span,(1/Double(project.fps))...limit,step:1/Double(project.fps))
        }
        if stroke.timing == .frame && isNew { Toggle("描くたびに 1 コマ進む",isOn:$autoStep).toggleStyle(.checkbox) }
        if stroke.timing == .write && isNew { ToolHint("ドラッグした速度で筆跡が現れます。描いた後に表示の長さを変えられます。") }
    }
}

