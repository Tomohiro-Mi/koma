import SwiftUI
import KomaCore

struct TimeCurveGraph:View {
    @Binding var points:[TimeMap.Knot]
    @Binding var selected:Int
    @Binding var frame:Int
    let seconds:ClosedRange<Double>
    let frames:Int
    let markers:[Int]
    var snapping:Bool
    @State private var dragging:Part?
    enum Part { case point(Int), handle(Int,Bool), cursor }

    private func u(_ x:Double,_ size:CGSize) -> Double { ((x-12)/max(1,size.width-24)).clamped(to:0...1) }
    private func v(_ y:Double,_ size:CGSize) -> Double {
        seconds.lowerBound+(seconds.upperBound-seconds.lowerBound)*(1-(y-12)/max(1,size.height-24)).clamped(to:0...1)
    }
    private func point(_ x:Double,_ y:Double,_ size:CGSize) -> CGPoint {
        let y = (y-seconds.lowerBound)/max(0.000001,seconds.upperBound-seconds.lowerBound)
        return CGPoint(x:12+x*(size.width-24),y:12+(1-y)*(size.height-24))
    }
    private func point(_ k:TimeMap.Knot,_ size:CGSize) -> CGPoint { point(k.position,k.source,size) }
    private func control(_ a:TimeMap.Knot,_ b:TimeMap.Knot,first:Bool,size:CGSize) -> CGPoint {
        let t = a.timing,x = first ? t.x1:t.x2,y = first ? t.y1:t.y2
        return point(a.position+(b.position-a.position)*x,a.source+(b.source-a.source)*y,size)
    }
    private func draw(_ context:inout GraphicsContext,_ size:CGSize) {
        let top = 12.0,bottom = max(13.0,size.height-12),left = 12.0,right = max(13.0,size.width-12)
        func line(_ a:CGPoint,_ b:CGPoint,_ color:Color,_ dash:[CGFloat] = []) {
            var p = Path();p.move(to:a);p.addLine(to:b)
            context.stroke(p,with:.color(color),style:StrokeStyle(lineWidth:1,dash:dash))
        }
        func dot(_ p:CGPoint,_ color:Color,_ d:Double) {
            let shape = Path(ellipseIn:CGRect(x:p.x-d/2,y:p.y-d/2,width:d,height:d))
            context.fill(shape,with:.color(color));context.stroke(shape,with:.color(.black.opacity(0.7)),lineWidth:1.2)
        }
        for i in 0...4 {
            let x = left+(right-left)*Double(i)/4,y = top+(bottom-top)*Double(i)/4
            line(.init(x:x,y:top),.init(x:x,y:bottom),Ink.dim.opacity(0.22))
            line(.init(x:left,y:y),.init(x:right,y:y),Ink.dim.opacity(0.22))
        }
        for m in markers.prefix(2500) {
            let x = left+(right-left)*Double(m)/Double(max(1,frames))
            line(.init(x:x,y:top),.init(x:x,y:bottom),Ink.warn.opacity(0.55),[3,4])
        }
        for i in points.indices.dropLast() {
            let a = points[i],b = points[i+1]
            let p = point(a,size),q = point(b,size)
            var path = Path();path.move(to:p)
            switch a.mode {
            case .linear:path.addLine(to:q)
            case .hold:
                let corner = CGPoint(x:q.x,y:p.y)
                path.addLine(to:corner)
                line(corner,q,Ink.dim,[3,3])
            case .bezier:
                let c1 = control(a,b,first:true,size:size),c2 = control(a,b,first:false,size:size)
                path.addCurve(to:q,control1:c1,control2:c2)
                if selected == i {
                    line(p,c1,Ink.dim);line(q,c2,Ink.dim)
                    dot(c1,Ink.warn,8);dot(c2,Ink.warn,8)
                }
            }
            let color = a.mode == .hold || abs(a.source-b.source) < 1e-8 ? Ink.dim : (a.source > b.source ? Ink.warn:Ink.mark)
            context.stroke(path,with:.color(color),lineWidth:i == selected ? 3:2)
        }
        let x = left+(right-left)*Double(frame)/Double(max(1,frames))
        line(.init(x:x,y:0),.init(x:x,y:size.height),.white.opacity(0.85))
        for (i,k) in points.enumerated() {
            dot(point(k,size),selected == i ? Ink.mark:.white,selected == i ? 12:(points.count < 150 ? 8:4))
        }
    }
    private func hit(_ p:CGPoint,_ size:CGSize) -> Part {
        func d(_ a:CGPoint) -> Double { hypot(a.x-p.x,a.y-p.y) }
        if points.indices.contains(selected),selected+1 < points.count,points[selected].mode == .bezier {
            for start in [true,false] {
                if d(control(points[selected],points[selected+1],first:start,size:size)) < 8 { return .handle(selected,start) }
            }
        }
        var best = 13.0,result:Part = .cursor
        for (i,k) in points.enumerated() {
            let error = d(point(k,size))
            if error < best { result = .point(i);best = error }
        }
        return result
    }
    private func move(_ event:DragGesture.Value,_ size:CGSize) {
        let part = dragging ?? hit(event.startLocation,size)
        dragging = part
        let n = Double(frames)
        let y = v(event.location.y,size)
        var x = u(event.location.x,size)
        var f = (x*n).rounded()
        if snapping,let near = markers.min(by:{ abs(Double($0)-f) < abs(Double($1)-f) }),
           abs(Double(near)-f) < max(1,6*n/max(1,size.width-24)) { f = Double(near) }
        switch part {
        case .point(let i):
            guard points.indices.contains(i) else { return }
            selected = i
            if abs(event.translation.width)+abs(event.translation.height) > 1 {
                if i > 0 && i+1 < points.count {
                    let lo = points[i-1].position+1e-8,hi = points[i+1].position-1e-8
                    if lo < hi { points[i].position = (f/n).clamped(to:lo...hi) }
                }
                points[i].source = y
            }
            f = points[i].position*n
        case .handle(let i,let first):
            guard points.indices.contains(i),i+1 < points.count else { return }
            let a = points[i],b = points[i+1]
            x = ((x-a.position)/max(1e-12,b.position-a.position)).clamped(to:0...1)
            let rel = abs(b.source-a.source) < 1e-9 ? (first ? 0.0:1.0):((y-a.source)/(b.source-a.source)).clamped(to:0...1)
            if first { points[i].timing.x1 = x;points[i].timing.y1 = rel }
            else { points[i].timing.x2 = x;points[i].timing.y2 = rel }
        case .cursor:break
        }
        frame = Int(f.rounded()).clamped(to:0...max(0,frames-1))
    }
    var body:some View {
        GeometryReader { g in
            Canvas { context,size in draw(&context,size) }.background(Ink.canvas,in:RoundedRectangle(cornerRadius:7))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { move($0,g.size) }.onEnded { _ in dragging = nil })
                .accessibilityLabel("横軸は再生位置、縦軸は素材の秒数。下の数値欄でも点を編集できます。")
        }
    }
}
