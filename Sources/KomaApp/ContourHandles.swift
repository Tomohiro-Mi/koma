import KomaCore
import SwiftUI

struct ContourHandles: View {
    @Binding var shape:Contour
    var perspective = false
    var closed = true
    var editing = true
    @State private var original:Contour?
    @State private var selected:Int?
    @State private var offset:CGSize = .zero
    private let space = "contour-space"

    var body:some View {
        GeometryReader { g in
            let s = g.size
            let outline = Path(shape.path(size:s,closed:closed))
            ZStack(alignment:.topLeading) {
                outline.stroke(.black.opacity(0.8),lineWidth:3)
                outline.stroke(Ink.mark,style:StrokeStyle(lineWidth:1.5,dash:shape.shape == .subject ? [5,3] : []))
                if editing {
                    let b = shape.bounds
                    let center = CGPoint(x:(b.x+b.w*0.5)*s.width,y:(b.y+b.h*0.5)*s.height)
                    Image(systemName:"move.3d").font(.system(size:14,weight:.bold)).foregroundStyle(.white)
                        .frame(width:23,height:23).background(.black.opacity(0.72),in:Circle()).contentShape(Circle()).position(center)
                        .gesture(DragGesture(minimumDistance:1,coordinateSpace:.named(space)).onChanged { v in
                            let c = original ?? shape; if original == nil { original = c }
                            var r = c.bounds
                            r.x = (r.x+v.translation.width/max(s.width,1)).clamped(to:(-r.w+0.005)...0.995)
                            r.y = (r.y+v.translation.height/max(s.height,1)).clamped(to:(-r.h+0.005)...0.995)
                            shape = c.placed(in:r)
                        }.onEnded { _ in original = nil })
                        .help("範囲全体を動かす")
                    if let i = selected,shape.shape == .bezier,shape.points.indices.contains(i) {
                        tangent(i,s,incoming:true)
                        tangent(i,s,incoming:false)
                    }
                    ForEach(shape.points.indices,id:\.self) { i in
                        let node = shape.points[i]
                        Circle().fill(selected == i ? Ink.mark : .white).frame(width:10,height:10)
                            .overlay { Circle().stroke(.black.opacity(0.8),lineWidth:1.2) }
                            .frame(width:18,height:18).contentShape(Rectangle())
                            .position(x:s.width*node.x,y:s.height*node.y)
                            .gesture(pointGesture(i,s))
                            .onTapGesture(count:2) { if shape.shape == .bezier { shape.round(i); selected = i } }
                            .onTapGesture { selected = i }
                            .contextMenu {
                                if shape.shape == .bezier {
                                    Button("曲線のハンドルを作る") { shape.round(i); selected = i }
                                    Button("角に戻す") { shape.round(i,amount:0); selected = i }
                                    Button("次の辺に点を追加") {
                                        let a = shape.points[i], b = shape.points[(i+1)%shape.points.count]
                                        shape.points.insert(CurveKnot((a.x+b.x)/2,(a.y+b.y)/2),at:i+1); selected = i+1
                                    }.disabled(shape.points.count >= 512)
                                    Button("この点を削除") { shape.points.remove(at:i); selected = nil }.disabled(shape.points.count <= (closed ? 3 : 2))
                                } else { Text("角をドラッグすると大きさを調整できます") }
                            }
                            .accessibilityLabel("頂点 \(i+1)")
                    }
                }
            }.frame(width:s.width,height:s.height).coordinateSpace(name:space)
        }
    }

    private func pointGesture(_ i:Int,_ s:CGSize) -> some Gesture {
        DragGesture(minimumDistance:1,coordinateSpace:.named(space)).onChanged { v in
            let a = original ?? shape
            guard a.points.indices.contains(i) else { return }
            if original == nil { original = a; selected = i }
            var p = a.points[i]
            p.x = (p.x+v.translation.width/max(1,s.width)).clamped(to:0...1)
            p.y = (p.y+v.translation.height/max(1,s.height)).clamped(to:0...1)
            var c = a
            if !perspective && c.shape != .bezier && c.points.count == 4 {
                let other = a.points[(i+2)%4]
                let x = i == 0 || i == 3 ? min(p.x,other.x-0.01) : max(p.x,other.x+0.01)
                let y = i < 2 ? min(p.y,other.y-0.01) : max(p.y,other.y+0.01)
                c = Contour(c.shape,rect:UnitRect(min(x,other.x),min(y,other.y),abs(x-other.x),abs(y-other.y)))
            } else { c.points[i] = p }
            shape = c
        }.onEnded { _ in original = nil }
    }

    @ViewBuilder private func tangent(_ i:Int,_ s:CGSize,incoming:Bool) -> some View {
        let p = shape.points[i]
        let tx = incoming ? p.inX : p.outX, ty = incoming ? p.inY : p.outY
        if abs(tx)+abs(ty) > 0.0001 {
            let v = CGPoint(x:(p.x+tx)*s.width,y:(p.y+ty)*s.height)
            Path { path in
                path.move(to:CGPoint(x:p.x*s.width,y:p.y*s.height))
                path.addLine(to:v)
            }.stroke(.white,lineWidth:1).allowsHitTesting(false)
            Circle().fill(.cyan).frame(width:8,height:8).frame(width:16,height:16).contentShape(Circle())
                .position(v)
                .gesture(DragGesture(minimumDistance:0,coordinateSpace:.named(space)).onChanged { pos in
                    guard shape.points.indices.contains(i) else { return }
                    let x = (pos.location.x/max(s.width,1)-p.x).clamped(to:-1...1)
                    let y = (pos.location.y/max(s.height,1)-p.y).clamped(to:-1...1)
                    if incoming { shape.points[i].inX = x; shape.points[i].inY = y }
                    else { shape.points[i].outX = x; shape.points[i].outY = y }
                })
        }
    }
}

struct StudioSlider: View {
    let label:String
    @Binding var value:Double
    let range:ClosedRange<Double>
    var step:Double
    var percent:Bool
    init(_ label:String,_ value:Binding<Double>,_ range:ClosedRange<Double>,step:Double = 0.01,percent:Bool = false) {
        self.label = label; self._value = value; self.range = range; self.step = step; self.percent = percent
    }
    var body:some View {
        HStack(spacing:7) {
            Text(label).font(.system(size:12)).frame(minWidth:46,alignment:.leading)
            Slider(value:$value,in:range,step:step).controlSize(.small)
            if percent {
                Text(value,format:.percent.precision(.fractionLength(0))).monospacedDigit().frame(width:48,alignment:.trailing)
            } else {
                TextField("",value:Binding(get:{value},set:{ if $0.isFinite { value = $0.clamped(to:range) } }),format:.number.precision(.fractionLength(0...3)))
                    .multilineTextAlignment(.trailing).monospacedDigit().frame(width:57).accessibilityLabel(label)
            }
        }
    }
}
