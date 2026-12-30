import SwiftUI
import KomaCore

/// Two independently paged banks. A cable may be pulled from either end.
/// Both pin names are also buttons so that a drag is never required.
struct LinkSockets:View {
    let source:Clip
    let destination:Clip
    @Binding var input:RigParameter
    @Binding var port:RigParameter
    var connect:(RigParameter,RigParameter)->Void
    @State private var a = 0
    @State private var b = 0
    @State private var pull:(left:Bool,start:Int,point:CGPoint)?
    private let space = "link-sockets"
    private let count = 5, row = 25.0
    private var upstream:[RigParameter] { RigParameter.available(source,inputs:true) }
    private var downstream:[RigParameter] { RigParameter.available(destination,inputs:false) }
    private func focus(_ left:Bool) {
        let list = left ? upstream:downstream
        let index = max(0,min((list.firstIndex(of:left ? input:port) ?? 0)-count/2,list.count-count))
        if left { a = index } else { b = index }
    }
    private func title(_ left:Bool) -> String {
        let key = left ? input:port
        return "\(key.category)   \(key.name(left ? source:destination))"
    }
    var body:some View {
        let x = upstream,y = downstream
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:5) {
                jump(true,x,$a)
                Image(systemName:"arrow.right").font(.caption).foregroundStyle(Ink.dim)
                jump(false,y,$b)
            }
            GeometryReader { g in
                let mid = g.size.width/2
                ZStack(alignment:.topLeading) {
                    Color.black.opacity(0.18)
                    Canvas { ctx,size in
                        let point:(Bool,Int)->CGPoint = { left,i in
                            .init(x:mid+(left ? -22:22),y:row*(Double(i)+0.5))
                        }
                        let i = (x.firstIndex(of:input) ?? -1)-a,j = (y.firstIndex(of:port) ?? -1)-b
                        let begin:CGPoint,end:CGPoint
                        if let p = pull {
                            begin = p.left ? point(true,p.start):p.point
                            end = p.left ? p.point:point(false,p.start)
                        } else {
                            guard (0..<count).contains(i),(0..<count).contains(j) else { return }
                            begin = point(true,i);end = point(false,j)
                        }
                        var path = Path()
                        path.move(to:begin)
                        path.addCurve(to:end,control1:CGPoint(x:mid+18,y:begin.y),control2:CGPoint(x:mid-18,y:end.y))
                        ctx.stroke(path,with:.color(Ink.mark),lineWidth:1.5)
                    }
                    ForEach(0..<count,id:\.self) { i in
                        if x.indices.contains(i+a) {
                            pin(true,i,key:x[i+a],width:mid,other:y).offset(y:Double(i)*row)
                        }
                        if y.indices.contains(i+b) {
                            pin(false,i,key:y[i+b],width:mid,other:x).offset(x:mid+14,y:Double(i)*row)
                        }
                    }
                }.coordinateSpace(name:space).clipShape(RoundedRectangle(cornerRadius:6))
            }.frame(height:row*Double(count))
        }
        .onChange(of:input,initial:true) { focus(true) }
        .onChange(of:source.id) { focus(true) }
        .onChange(of:port,initial:true) { focus(false) }
        .onChange(of:x) { focus(true) }
        .onChange(of:y) { focus(false) }
    }
    private func jump(_ left:Bool,_ list:[RigParameter],_ offset:Binding<Int>) -> some View {
        let groups = Dictionary(grouping:list,by:\.category)
        let categories = list.map(\.category).reduce(into:[String]()) { if $0.last != $1 { $0.append($1) } }
        return HStack(spacing:3) {
            Menu(left ? "入力":"出力") {
                ForEach(categories,id:\.self) { label in
                    Menu(label) {
                        ForEach(groups[label] ?? [],id:\.self) { item in
                            Button(item.name(left ? source:destination)) {
                                if left { input = item } else { port = item }
                                focus(left)
                            }
                        }
                    }
                }
            }.help(title(left))
            Button { offset.wrappedValue = max(0,offset.wrappedValue-count) } label:{ Image(systemName:"chevron.up") }
                .disabled(offset.wrappedValue == 0).help("前の項目")
            Button { offset.wrappedValue = max(0,min(list.count-count,offset.wrappedValue+count)) } label:{ Image(systemName:"chevron.down") }
                .disabled(offset.wrappedValue+count >= list.count).help("次の項目")
        }.controlSize(.small).buttonStyle(.borderless).frame(maxWidth:.infinity)
    }
    private func pin(_ left:Bool,_ i:Int,key:RigParameter,width:Double,other:[RigParameter]) -> some View {
        let picked = key == (left ? input:port)
        let highlight = pull.map { p in p.left != left && (p.point.x >= width) != left && Int(floor(p.point.y/row)) == i } ?? false
        let dot = Circle().fill(highlight || picked ? Ink.mark:Ink.dim).frame(width:9,height:9).frame(width:16)
        let name = key.name(left ? source:destination)
        return HStack(spacing:1) {
            if !left { dot }
            Text(name).lineLimit(1).font(.system(size:11.5)).foregroundStyle(picked || highlight ? Ink.mark:Ink.text)
                .frame(maxWidth:.infinity,alignment:left ? .trailing:.leading)
            if left { dot }
        }.frame(width:max(1,width-14),height:row)
            .background(highlight ? Ink.mark.opacity(0.15):Color.clear,in:RoundedRectangle(cornerRadius:4))
            .contentShape(Rectangle()).help(key.category+" › "+name)
            .gesture(DragGesture(minimumDistance:2,coordinateSpace:.named(space)).onChanged { v in
                pull = (left,i,v.location)
            }.onEnded { v in
                pull = nil
                let idx = Int(floor(v.location.y/row))
                guard (v.location.x >= width) == left,v.location.x >= 0,v.location.x <= width*2,
                      (0..<count).contains(idx),other.indices.contains(idx+(left ? b:a)) else { return }
                if left { connect(key,other[idx+b]) } else { connect(other[idx+a],key) }
            }).onTapGesture { if left { input = key } else { port = key } }
            .accessibilityElement().accessibilityLabel(key.category+" "+name).accessibilityAddTraits(.isButton)
            .accessibilityAction { if left { input = key } else { port = key } }
    }
}

