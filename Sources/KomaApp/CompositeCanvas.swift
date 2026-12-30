import KomaCore
import SwiftUI

struct CompositeCanvas:View {
    typealias N = CompositeNode
    @Binding var graph:CompositeGraph
    @Binding var selected:UUID?
    var connect:(UUID?,UUID,N.Port)->Void
    @State private var wire:(id:UUID,point:CGPoint)?
    @State private var moving:(id:UUID,initial:CGPoint)?
    @State private var zoom = 1.0
    @State private var viewport = CGSize.zero
    private let space = "composite-ports"
    private let width = 118.0,height = 58.0
    private func color(_ p:N.Port) -> Color {
        switch p { case .a:Color(hex:0x88D1CE);case .b:Ink.mark;case .mask:Color(hex:0xB393EC) }
    }
    private func center(_ n:N) -> CGPoint { CGPoint(x:n.left+width/2+22,y:n.top+height/2+14) }
    private func socket(_ n:N,_ p:N.Port?) -> CGPoint {
        let c = center(n)
        guard let p else { return CGPoint(x:c.x+width/2,y:c.y) }
        let offset:Double = switch p { case .a:-17;case .b:0;case .mask:17 }
        return CGPoint(x:c.x-width/2,y:c.y+offset)
    }
    private func nearest(_ loc:CGPoint,excluding id:UUID) -> (UUID,N.Port)? {
        var hit:(UUID,N.Port)?,best = 20.0
        for n in graph.nodes where n.id != id {
            for p in n.ports {
                let q = socket(n,p)
                let d = hypot(q.x-loc.x,q.y-loc.y)
                if d < best { best = d;hit = (n.id,p) }
            }
        }
        return hit
    }
    var body:some View {
        VStack(spacing:5) {
            HStack(spacing:7) {
                Button("整列") { graph.layout();fit() }.buttonStyle(QuietButton())
                IconButton(symbol:"viewfinder",name:"全体を表示") { fit() }
                Image(systemName:"magnifyingglass").foregroundStyle(Ink.dim)
                Slider(value:$zoom,in:0.35...1.45,step:0.05).frame(maxWidth:88).controlSize(.small)
                Spacer(minLength:4)
                Text("A  下地").foregroundStyle(color(.a))
                Text("B  素材").foregroundStyle(color(.b))
                Text("M  マスク").foregroundStyle(color(.mask))
            }.font(.caption).lineLimit(1)
            GeometryReader { g in
                let w = max((graph.nodes.map(\.left).max() ?? 0)+width+46,g.size.width/zoom)
                let h = max((graph.nodes.map(\.top).max() ?? 0)+height+33,g.size.height/zoom)
                ScrollView([.vertical,.horizontal]) {
                    board.frame(width:w,height:h,alignment:.topLeading).coordinateSpace(name:space)
                        .scaleEffect(zoom,anchor:.topLeading).frame(width:w*zoom,height:h*zoom,alignment:.topLeading)
                }.background(Color.black.opacity(0.29),in:RoundedRectangle(cornerRadius:7))
                    .onChange(of:g.size,initial:true) { viewport = g.size;fit() }
                    .onChange(of:graph.nodes.count) { fit() }
            }
        }
    }
    private func fit() {
        let w = (graph.nodes.map(\.left).max() ?? 0)+width+46
        let h = (graph.nodes.map(\.top).max() ?? 0)+height+33
        zoom = max(0.45,min(1.0,(viewport.width-6)/w,(viewport.height-6)/h))
    }
    private var board:some View {
        ZStack(alignment:.topLeading) {
            Canvas { context,size in
                // Limit the number of grid marks when viewing imported wide graphs.
                let spacing = max(18.0,sqrt(size.width*size.height/2500))
                for x in stride(from:10.0,to:size.width,by:spacing) {
                    for y in stride(from:10.0,to:size.height,by:spacing) {
                        context.fill(Path(ellipseIn:CGRect(x:x,y:y,width:1.6,height:1.6)),with:.color(.white.opacity(0.105)))
                    }
                }
                let indexed = Dictionary(graph.nodes.map { ($0.id,$0) },uniquingKeysWith:{ x,_ in x })
                for n in graph.nodes {
                    for p in n.ports {
                        guard let id = n[p],let from = indexed[id] else { continue }
                        let line = cable(socket(from,nil),socket(n,p))
                        context.stroke(line,with:.color(color(p).opacity(selected == n.id || selected == id ? 1:0.58)),lineWidth:2)
                    }
                }
                if let wire,let n = indexed[wire.id] {
                    let to = nearest(wire.point,excluding:wire.id)
                    context.stroke(cable(socket(n,nil),wire.point),with:.color(to.map { color($0.1) } ?? .white),lineWidth:2.5)
                }
            }
            ForEach(graph.nodes) { n in card(n) }
        }
    }
    private func cable(_ a:CGPoint,_ b:CGPoint) -> Path {
        var p = Path()
        let offset = max(20,min(95,abs(a.x-b.x)*0.55))
        p.move(to:a)
        if abs(b.x-a.x) > 145 || b.x < a.x {
            // Run long wires clear of intervening cards. The gutter is
            // deliberately offset from the centerline of each 78 pt row.
            let gutter = max(4.0,min(a.y,b.y+17)-38)
            let start = CGPoint(x:a.x+13,y:gutter),end = CGPoint(x:b.x-13,y:gutter)
            p.addCurve(to:start,control1:.init(x:a.x+14,y:a.y),control2:.init(x:a.x+7,y:gutter))
            p.addLine(to:end)
            p.addCurve(to:b,control1:.init(x:b.x-6,y:gutter),control2:.init(x:b.x-15,y:b.y))
        } else {
            p.addCurve(to:b,control1:.init(x:a.x+offset,y:a.y),control2:.init(x:b.x-offset,y:b.y))
        }
        return p
    }
    @ViewBuilder private func card(_ n:N) -> some View {
        let active = selected == n.id,out = graph.output == n.id
        ZStack(alignment:.topLeading) {
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:4) {
                    Image(systemName:n.kind.symbol).foregroundStyle(active ? Ink.mark:Ink.dim)
                    Text(n.label).fontWeight(.medium)
                }
                HStack(spacing:5) {
                    Text(n.group.isEmpty ? n.kind.family.rawValue:n.group).foregroundStyle(Ink.dim)
                    Spacer(minLength:0)
                    if !n.enabled { Image(systemName:"eye.slash") }
                    if n.curves.values.contains(where:{ !$0.keys.isEmpty }) { Image(systemName:"diamond.fill").foregroundStyle(Ink.mark).font(.system(size:8)) }
                    if out { Text("出力").foregroundStyle(Ink.mark) }
                }.font(.system(size:10))
            }.lineLimit(1).font(.system(size:12)).padding(.horizontal,12)
                .frame(width:width,height:height).background(active ? Color(hex:0x413520):Ink.raised,in:RoundedRectangle(cornerRadius:6))
                .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(active ? Ink.mark:.white.opacity(0.19),lineWidth:active ? 1.5:1))
                .contentShape(Rectangle()).onTapGesture { selected = n.id }
                .gesture(move(n))
                .contextMenu {
                    Button("出力にする") { graph.output = n.id;selected = n.id }
                    Button(n.enabled ? "無効にする":"有効にする") { if let i = graph.index(n.id) { graph.nodes[i].enabled.toggle() } }
                    ForEach(n.ports,id:\.self) { p in
                        if n[p] != nil { Button(p.rawValue+" の線を外す") { connect(nil,n.id,p) } }
                    }
                }.position(center(n))
            ForEach(n.ports,id:\.self) { p in
                let to = wire.flatMap { nearest($0.point,excluding:$0.id) }
                let near = to?.0 == n.id && to?.1 == p
                Text(p.rawValue).font(.system(size:9,weight:.bold)).foregroundStyle(.black)
                    .frame(width:15,height:15).background(color(p),in:Circle())
                    .overlay(Circle().stroke(.white,lineWidth:near ? 2:0))
                    .position(socket(n,p)).help("入力 "+p.rawValue+" をダブルクリックで外す")
                    .onTapGesture(count:2) { connect(nil,n.id,p) }
            }
            Circle().fill(out ? Ink.mark:.white).frame(width:13,height:13)
                .frame(width:21,height:23).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:3,coordinateSpace:.named(space)).onChanged { e in
                    wire = (n.id,e.location)
                }.onEnded { e in
                    wire = nil
                    if let to = nearest(e.location,excluding:n.id) { connect(n.id,to.0,to.1) }
                }).help("別ノードの A・B・M へドラッグして接続")
                .position(socket(n,nil))
        }
    }
    private func move(_ n:N) -> some Gesture {
        DragGesture(minimumDistance:2,coordinateSpace:.named(space)).onChanged { e in
            guard let i = graph.index(n.id) else { return }
            if moving == nil { moving = (n.id,CGPoint(x:n.left,y:n.top));selected = n.id }
            if let move = moving,move.id == n.id {
                graph.nodes[i].left = (move.initial.x+e.translation.width).clamped(to:0...24000)
                graph.nodes[i].top = (move.initial.y+e.translation.height).clamped(to:0...24000)
            }
        }.onEnded { _ in moving = nil }
    }
}
