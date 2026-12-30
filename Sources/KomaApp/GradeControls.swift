import KomaCore
import KomaRender
import SwiftUI

struct BalanceControls:View {
    @Binding var grade:ColorAdjust
    var body:some View {
        ToolBlock("色のバランス") {
            HStack(spacing:12) {
                Wheel(label:"影",r:$grade.liftR,g:$grade.liftG,b:$grade.liftB,reach:0.25)
                Wheel(label:"中間",r:$grade.gammaR,g:$grade.gammaG,b:$grade.gammaB,reach:0.3)
                Wheel(label:"光",r:$grade.gainR,g:$grade.gainG,b:$grade.gainB,reach:0.4)
            }.frame(height:109)
            StudioSlider("露出",$grade.exposure,-1...1)
            StudioSlider("対比",$grade.contrast,-1...1)
            StudioSlider("明部",$grade.highlights,-1...1)
            StudioSlider("暗部",$grade.shadows,-1...1)
            StudioSlider("彩度",$grade.saturation,-1...1)
            StudioSlider("自然な彩度",$grade.vibrance,-1...1)
            StudioSlider("色温度",$grade.temperature,-1...1)
            StudioSlider("緑〜桃",$grade.tint,-1...1)
            StudioSlider("色相",$grade.hue,-1...1)
            Button("基本補正を戻す") { grade = .identity }.buttonStyle(QuietButton())
        }
        GraphCurves(curves:$grade.curves)
        ToolBlock("質感") {
            StudioSlider("輪郭",$grade.sharpen,0...1)
            StudioSlider("にじみ",$grade.bloom,0...1)
            StudioSlider("粒子",$grade.grain,0...1)
            StudioSlider("色あせ",$grade.fade,0...1)
            StudioSlider("周辺",$grade.vignette,-1...1)
        }
    }
}

struct GraphCurves:View {
    @Binding var curves:ToneCurves
    var selective = false
    @State private var channel = ToneCurves.Channel.all
    private var chosen:ToneCurves.Channel { selective && channel == .all ? .red : channel }
    private func label(_ c:ToneCurves.Channel) -> String {
        if selective { switch c { case .red:return "色相→色相";case .green:return "色相→彩度";default:return "輝度→彩度" } }
        return c.label
    }
    var body:some View {
        ToolBlock(selective ? "色別のカーブ" : "トーンカーブ") {
            Picker("カーブ",selection:Binding(get:{chosen},set:{channel = $0})) {
                ForEach(ToneCurves.Channel.allCases.filter { !selective || $0 != .all },id:\.self) { c in Text(label(c)).tag(c) }
            }.pickerStyle(.segmented).labelsHidden()
            if selective && chosen != .blue {
                LinearGradient(colors:[.red,.yellow,.green,.cyan,.blue,.purple,.red],startPoint:.leading,endPoint:.trailing)
                    .frame(height:6).clipShape(Capsule())
            }
            CurveEditor(curve:$curves[chosen],tint:CurveSection.tint(chosen),bars:[]).frame(height:157)
            Button("このカーブを戻す") { curves[chosen] = ToneCurve() }.buttonStyle(QuietButton())
            ToolHint(selective ? "横軸の色または輝度に対し、対角線からの差が変化量になります。ダブルクリックで点を削除します。" : "線の上をドラッグして明るさを調整します。")
        }
    }
}

struct ZoneControls:View {
    @Binding var zone:ColorZones
    var body:some View {
        ToolBlock("明るさを絞る") {
            HStack {
                ForEach([-3,0,2],id:\.self) { value in
                    Button(value == 0 ? "中間" : value < 0 ? "暗部" : "明部") { zone.center = Double(value);zone.width = 1.5 }.buttonStyle(QuietButton())
                }
            }
            StudioSlider("中心 EV",$zone.center,-12...4,step:0.1)
            StudioSlider("幅 EV",$zone.width,0.1...8,step:0.1)
            StudioSlider("境界 EV",$zone.softness,0...6,step:0.1)
            StudioSlider("露出 EV",$zone.exposure,-6...6,step:0.05)
            StudioSlider("彩度",$zone.saturation,-1...2)
            HStack {
                Wheel(label:"色かぶり",r:$zone.red,g:$zone.green,b:$zone.blue,reach:1).frame(width:107,height:134)
                ToolHint("リニア化した明るさの 18% を 0 EV として選びます。1 EV で光量が 2 倍です。")
            }
        }
    }
}

struct TripleControls:View {
    var name:String
    @Binding var v:SIMD3<Double>
    var limits:ClosedRange<Double>
    var body:some View {
        ToolBlock(name) {
            ForEach(0..<3,id:\.self) { i in
                StudioSlider(["赤","緑","青"][i],Binding(get:{v[i]},set:{v[i] = $0}),limits,step:0.005)
            }
        }
    }
}
struct DecisionControls:View {
    @Binding var d:ColorDecision
    var body:some View {
        ToolBlock("ASC CDL") {
            TextField("補正の ID",text:$d.label)
            StudioSlider("彩度",$d.saturation,0...4,step:0.005)
        }
        TripleControls(name:"傾き · Slope",v:$d.slope,limits:0...4)
        TripleControls(name:"加算 · Offset",v:$d.offset,limits:-1...1)
        TripleControls(name:"指数 · Power",v:$d.power,limits:0.01...4)
    }
}
struct ChannelControls:View {
    @Binding var mix:ColorChannels
    var body:some View {
        TripleControls(name:"赤の出力",v:$mix.red,limits:-2...2)
        TripleControls(name:"緑の出力",v:$mix.green,limits:-2...2)
        TripleControls(name:"青の出力",v:$mix.blue,limits:-2...2)
        TripleControls(name:"加算",v:$mix.constant,limits:-1...1)
        Button("RGB を戻す") { mix = ColorChannels() }.buttonStyle(QuietButton())
    }
}

