import SwiftUI
import KomaCore
import KomaRender

struct BusControls:View {
    @Binding var strip:ChannelStrip
    let frame:Int,fps:FrameRate
    private var sample:Int { MixPoint.sample(frame:frame,fps:fps) }
    private func ride(_ path:WritableKeyPath<MixPoint,Double>)->Binding<Double> {
        Binding(get:{ strip.reading(at:sample)[keyPath:path] },set:{ v in
            var key = strip.reading(at:sample);key[keyPath:path] = v;strip.insert(key)
        })
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Toggle("音質とカーブをバイパス",isOn:$strip.bypass).toggleStyle(.checkbox)
            StudioSlider("音量 dB",$strip.decibels,-60...12,step:0.1)
            StudioSlider("左右",$strip.balance,-1...1)
            DisclosureGroup("音量・左右・送りのキー　\(strip.keys.count)") {
                VStack(alignment:.leading,spacing:8) {
                    SoundTransport()
                    Text(Timecode.smpte(frame,fps:fps)).monospacedDigit()
                    StudioSlider("音量 dB",ride(\.decibels),-90...18,step:0.1)
                    StudioSlider("左右",ride(\.pan),-1...1)
                    StudioSlider("残響",ride(\.send),0...2)
                    HStack {
                        Button("キーを追加") { strip.insert(strip.reading(at:sample)) }
                        Button("キーを削除") { strip.keys.removeAll { $0.sample == sample } }
                            .disabled(!strip.keys.contains { $0.sample == sample })
                    }
                }.padding(.vertical,6)
            }
            StudioSlider("低音",$strip.bass,-18...18,step:0.1)
            StudioSlider("中音",$strip.middle,-18...18,step:0.1)
            StudioSlider("高音",$strip.treble,-18...18,step:0.1)
            StudioSlider("しきい値",$strip.threshold,-60...0,step:0.5)
            StudioSlider("圧縮比",$strip.ratio,1...20,step:0.1)
            StudioSlider("低域カット",$strip.rack.highPass,0...1200,step:1)
            StudioSlider("ゲート",$strip.rack.gate,-90...0,step:0.5)
            StudioSlider("歯擦音",$strip.rack.sibilance,0...1)
            StudioSlider("広がり",$strip.rack.width,0...2)
            StudioSlider("反響",$strip.rack.echo,0...1)
            StudioSlider("遅延 秒",$strip.rack.time,0.01...2)
            StudioSlider("反復",$strip.rack.feedback,0...0.92)
            StudioSlider("残響",$strip.rack.room,0...1)
            StudioSlider("減衰 秒",$strip.rack.decay,0.1...10)
            Toggle("リミッター",isOn:Binding(get:{ strip.rack.ceiling != nil },set:{ strip.rack.ceiling = $0 ? -1:nil })).toggleStyle(.checkbox)
            if let db = Binding($strip.rack.ceiling) { StudioSlider("上限 dB",db,-48...0,step:0.1) }
        }
    }
}

struct LevelHistory:View {
    let report:BusReport
    let fps:FrameRate,frame:Int
    let target:Double
    let jump:(Int)->Void
    var body:some View {
        GeometryReader { g in
            let duration = max(0.01,Double(report.frames)/48000)
            Canvas { ctx,size in
                func y(_ v:Double)->Double { (1-(v+60)/66).clamped(to:0...1)*size.height }
                func guide(_ a:CGPoint,_ b:CGPoint,_ color:Color,_ dash:[CGFloat]) {
                    var line = Path();line.move(to:a);line.addLine(to:b)
                    ctx.stroke(line,with:.color(color),style:StrokeStyle(lineWidth:1,dash:dash))
                }
                for db in [-50.0,-40,-30,-20,-10,0] {
                    guide(.init(x:0,y:y(db)),.init(x:size.width,y:y(db)),.gray.opacity(0.32),[])
                }
                guide(.init(x:0,y:y(target)),.init(x:size.width,y:y(target)),.white,[5,3])
                func graph(_ key:KeyPath<LoudnessPoint,Double?>,_ color:Color) {
                    var path = Path(),started = false
                    let points = report.history
                    let step = max(1,Int(Double(points.count)/max(1,size.width)))
                    for j in stride(from:0,to:points.count,by:step) {
                        let span = points[j..<min(points.count,j+step)]
                        let x = points[j].seconds/duration*size.width
                        var lo = 10.0,hi = -Double.infinity
                        for p in span { if let v = p[keyPath:key] { lo = min(lo,v);hi = max(hi,v) } }
                        guard hi.isFinite else { started = false;continue }
                        let p = CGPoint(x:x,y:y(hi))
                        if !started { path.move(to:p);started = true } else { path.addLine(to:p) }
                        if hi>lo { path.addLine(to:CGPoint(x:x,y:y(lo))) }
                    }
                    ctx.stroke(path,with:.color(color),lineWidth:1.4)
                }
                graph(\.momentary,Ink.mark);graph(\.shortTerm,.cyan)
                let x = Double(frame)/Double(fps)/duration*size.width
                guide(.init(x:x,y:0),.init(x:x,y:size.height),.white,[])
            }.background(Ink.canvas).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { v in
                    jump(Int((v.location.x/max(1,g.size.width)*duration*Double(fps)).rounded()))
                })
        }
    }
}
