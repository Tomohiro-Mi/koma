import KomaCore
import KomaRender
import SwiftUI
import simd

struct SurveyMarkers:View {
    let camera:StageFixture?
    let samples:[FeatureTracks.Dot]
    let resolution:CGSize
    let frame:Int
    let edit:Bool
    @Binding var marks:[Int]
    @Binding var ignored:Set<Int>
    let version:Int
    var body:some View {
        let targets = camera.map { SurveyOutput.targets($0,frame:frame) } ?? []
        let indexed = Dictionary(uniqueKeysWithValues:samples.map { ($0.id,$0) })
        GeometryReader { proxy in
            let z = min(proxy.size.width/resolution.width,proxy.size.height/resolution.height)
            let w = z*resolution.width,h = z*resolution.height
            let points = Dictionary(uniqueKeysWithValues:targets.map { ($0.id,CGPoint(x:$0.x*w,y:$0.y*h)) })
            let raw = indexed.mapValues { d in CGPoint(x:d.x*z,y:d.y*z) }
            let active = edit ? raw:points
            Canvas { ctx,_ in
                for (id,p) in active {
                    let n = marks.firstIndex(of:id)
                    let selected = n != nil
                    let color:Color = edit && ignored.contains(id) ? Ink.warn:(selected ? Ink.mark:Color(hex:0x7BEED2))
                    let r = selected ? 5.2:3.3
                    let path = Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
                    ctx.stroke(path,with:.color(Color.black.opacity(0.78)),lineWidth:3.4)
                    ctx.stroke(path,with:.color(color),lineWidth:1.6)
                    if edit,!ignored.contains(id),let o = points[id] {
                        var line = Path();line.move(to:p);line.addLine(to:o)
                        ctx.stroke(line,with:.color(Ink.warn),lineWidth:1)
                    }
                    if let n,!edit {
                        ctx.draw(Text("\(n+1)").font(.caption.bold()).foregroundColor(Ink.mark),at:CGPoint(x:p.x+10,y:p.y-8))
                    }
                }
                if !edit,marks.count >= 2 {
                    var tri = Path()
                    for (i,id) in marks.enumerated() {
                        guard let xy = points[id] else { return }
                        if i == 0 { tri.move(to:xy) } else { tri.addLine(to:xy) }
                    }
                    if marks.count == 3 { tri.closeSubpath();ctx.fill(tri,with:.color(Ink.mark.opacity(0.2))) }
                    ctx.stroke(tri,with:.color(Ink.mark),lineWidth:1.4)
                }
            }.frame(width:w,height:h).clipShape(Rectangle()).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onEnded { e in
                    func distance(_ p:CGPoint)->Double { hypot(p.x-e.location.x,p.y-e.location.y) }
                    guard let pt = active.min(by:{ distance($0.value)<distance($1.value) }),distance(pt.value)<15 else { return }
                    let id = pt.key
                    if edit {
                        if !ignored.insert(id).inserted { ignored.remove(id) }
                    } else if marks.contains(id) { marks.removeAll { $0 == id } }
                    else if marks.count == 3 { marks = [id] }
                    else { marks.append(id) }
                }).position(x:proxy.size.width/2,y:proxy.size.height/2)
        }
    }
}

struct SurveyErrorStrip:View {
    let survey:CameraSurvey
    let clip:Clip
    let start:Int
    @Binding var frame:Int
    var body:some View {
        let current = frame-start
        let error:Double? = survey.errors.indices.contains(current) ? survey.errors[current]:nil
        let n = survey.errors.count
        let ceiling = max(0.25,survey.errors.compactMap { $0 }.max() ?? 1)
        return VStack(alignment:.leading,spacing:4) {
            HStack(spacing:9) {
                Text("再投影誤差").foregroundStyle(Ink.dim)
                Text(error.map { String(format:"%.3f px",$0) } ?? "推定なし").monospacedDigit().foregroundStyle(error == nil ? Ink.warn:Ink.mark)
                Spacer()
                Button("最大へ") {
                    if let i = survey.errors.indices.max(by:{ (survey.errors[$0] ?? -1)<(survey.errors[$1] ?? -1) }) {
                        frame = (start+i).clamped(to:clip.start...(clip.end-1))
                    }
                }
                let holes = survey.errors.indices.filter { survey.errors[$0] == nil && clip.range.contains($0+start) }
                if !holes.isEmpty {
                    Button("未推定 \(holes.count)") { frame = start+(holes.first(where:{ $0>current }) ?? holes[0]) }
                        .foregroundStyle(Ink.warn)
                }
            }.font(.caption).buttonStyle(.borderless)
            GeometryReader { g in
                Canvas { ctx,size in
                    let step = size.width/Double(n)
                    for i in survey.errors.indices {
                        let v = survey.errors[i]
                        let h = max(1,size.height*(v ?? ceiling)/ceiling)
                        let path = Path(CGRect(x:step*Double(i),y:size.height-h,width:max(1,step),height:h))
                        ctx.fill(path,with:.color(v == nil ? Ink.warn:Color(hex:0x60C8B3)))
                    }
                    ctx.fill(Path(CGRect(x:step*(0.5+Double(current)),y:0,width:2,height:size.height)),with:.color(.white))
                }.background(Color.black.opacity(0.28)).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged { e in
                        let i = Int(Double(n)*e.location.x/max(1,g.size.width)).clamped(to:0...(n-1))
                        frame = (start+i).clamped(to:clip.start...(clip.end-1))
                    })
            }.frame(height:31)
        }
    }
}


struct SurveyCloud:View {
    let camera:StageFixture
    let frame:Int
    @State private var yaw = -0.49
    @State private var pitch = 0.32
    @State private var start:SIMD2<Double>?
    @State private var zoom = 1.0
    var body:some View {
        if let survey = camera.survey {
            let q = simd_quatd(angle:pitch,axis:SIMD3(1,0,0))*simd_quatd(angle:yaw,axis:SIMD3(0,1,0))
            let p = camera.sample(at:Double(frame)/Double(max(1,survey.fps)))
            Canvas { ctx,size in
                let unit = min(size.width,size.height)*0.108*zoom
                func project(_ v:SIMD3<Double>)->CGPoint {
                    let x = q.act(v)
                    return CGPoint(x:size.width*0.5+unit*x.x,y:size.height*0.54-unit*x.y)
                }
                func segment(_ a:SIMD3<Double>,_ b:SIMD3<Double>,_ color:Color,_ width:Double = 1) {
                    var path = Path()
                    path.move(to:project(a));path.addLine(to:project(b))
                    ctx.stroke(path,with:.color(color),lineWidth:width)
                }
                let grey = Color.white.opacity(0.12)
                for i in -5...5 {
                    let d = Double(i)
                    segment(.init(d,0,-5),.init(d,0,5),grey);segment(.init(-5,0,d),.init(5,0,d),grey)
                }
                segment(.zero,.init(1,0,0),Ink.warn,2);segment(.zero,.init(0,1,0),.green,2);segment(.zero,.init(0,0,1),.blue,2)
                for point in survey.points {
                    let xy = project(point.point)
                    guard xy.x >= 0 && xy.y >= 0 && xy.x<size.width && xy.y<size.height else { continue }
                    let active = frame>=point.first && frame<=point.last
                    let mark = Path(ellipseIn:CGRect(x:xy.x-1.7,y:xy.y-1.7,width:3.4,height:3.4))
                    ctx.fill(mark,with:.color(active ? Color(hex:0x82EAD3):Ink.dim.opacity(0.34)))
                }
                for (a,b) in zip(camera.keys,camera.keys.dropFirst()) {
                    segment(.init(a.position),.init(b.position),Ink.mark,1.7)
                }
                let eye = SIMD3<Double>(p.position)
                var ends = [SIMD3<Double>]()
                for c in [SIMD2<Float>(-1,1),.init(1,1),.init(1,-1),.init(-1,-1)] {
                    let v = Float(tan(p.angle*Double.pi/360))
                    let ray = p.orientation.act(.init(c.x*v*Float(survey.width)/Float(survey.height),c.y*v,-1))
                    let next = eye+SIMD3<Double>(ray)
                    ends.append(next);segment(eye,next,Ink.mark)
                }
                for i in 0..<4 { segment(ends[i],ends[(i+1)%4],Ink.mark) }
            }.background(Color.black.opacity(0.6),in:RoundedRectangle(cornerRadius:6)).clipped()
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:1).onChanged { v in
                    let a = start ?? .init(yaw,pitch);start = a
                    yaw = a.x+v.translation.width*0.01;pitch = a.y+v.translation.height*0.01
                }.onEnded { _ in start = nil })
                .overlay(alignment:.bottomLeading) {
                    HStack {
                        Button("正面") { yaw = 0;pitch = 0 }
                        Button("上") { yaw = 0;pitch = -.pi/2 }
                        Slider(value:$zoom,in:0.18...2.6).frame(maxWidth:100)
                    }.buttonStyle(QuietButton()).controlSize(.small).padding(7)
                }
        }
    }
}

