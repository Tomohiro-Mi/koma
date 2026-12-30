import SwiftUI
import KomaCore

/// Strip sampling is independent of the number of files on the tape.
struct ReelStrip:View {
    var tape:SourceReel
    var media:[UUID:MediaItem]
    var player:Playback
    @Binding var marks:CutSelection
    let focus:()->Void
    private enum Grab { case left,right,head }
    @State private var grip:Grab?
    private var range:Range<Int>? { marks.range(duration:tape.duration) }
    var body:some View {
        GeometryReader { g in
            let w = g.size.width,h = g.size.height
            let scale = w/Double(max(1,tape.duration))
            let n = min(24,max(4,Int(w/64)))
            ZStack(alignment:.topLeading) {
                HStack(spacing:0) {
                    ForEach(0..<n,id:\.self) { i in
                        let f = min(tape.duration-1,Int((Double(i)+0.5)*Double(tape.duration)/Double(n)))
                        if let k = tape.index(at:f),let item = media[tape.slices[k].media] {
                            let s = tape.slices[k]
                            let time = item.kind == .photo ? 0:s.first+Double(f-s.start)/Double(tape.fps)
                            MediaThumb(item:item,time:time).frame(width:w/Double(n),height:h)
                        }
                    }
                }
                if tape.slices.count <= 512 {
                    Canvas { ctx,size in
                        var lines = Path()
                        for s in tape.slices.dropFirst() {
                            let x = Double(s.start)*scale
                            lines.move(to:CGPoint(x:x,y:0));lines.addLine(to:CGPoint(x:x,y:size.height))
                        }
                        ctx.stroke(lines,with:.color(.black.opacity(0.8)),lineWidth:2)
                    }
                }
                if let range {
                    let a = Double(range.lowerBound)*scale,b = Double(range.upperBound)*scale
                    Color.black.opacity(0.64).frame(width:a)
                    Color.black.opacity(0.64).frame(width:max(w-b,0)).offset(x:b)
                    Rectangle().strokeBorder(Ink.mark,lineWidth:2).frame(width:max(2,b-a)).offset(x:a)
                    Rectangle().fill(Ink.mark).frame(width:6).offset(x:a)
                    Rectangle().fill(Ink.mark).frame(width:6).offset(x:max(0,b-6))
                }
                Rectangle().fill(.white).frame(width:2).shadow(radius:1)
                    .offset(x:min(w-2,Double(player.frame)*scale))
            }.clipShape(RoundedRectangle(cornerRadius:4))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { e in
                    guard tape.duration > 0,scale > 0 else { return }
                    if grip == nil {
                        focus();grip = .head
                        if let r = range {
                            let x = e.startLocation.x
                            let a = abs(x-Double(r.lowerBound)*scale),b = abs(x-Double(r.upperBound)*scale)
                            if min(a,b) < 7 { grip = a < b ? .left:.right }
                        }
                    }
                    var f = Int(e.location.x/scale).clamped(to:0...(tape.duration-1))
                    if grip == .left { f = min(f,marks.last ?? f);marks.markIn(f) }
                    if grip == .right { f = max(f,marks.start ?? f);marks.markOut(f) }
                    player.pause();player.seek(f)
                }.onEnded { _ in grip = nil })
        }.accessibilityLabel("素材テープの下見と範囲選択")
    }
}

struct ReelBasket:View {
    @Binding var list:[SourceReel.Slice]
    var fps:FrameRate
    var media:[UUID:MediaItem]
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("選んだ順に配置").fontWeight(.medium)
                Spacer()
                Text("\(list.count) カット　"+Timecode.smpte(list.reduce(0) { $0+$1.frames },fps:fps)).monospacedDigit()
            }
            ScrollView {
                LazyVStack(spacing:3) {
                    ForEach(Array(list.enumerated()),id:\.element.id) { i,s in
                        HStack(spacing:9) {
                            if let item = media[s.media] {
                                MediaThumb(item:item,time:item.kind == .photo ? 0:s.first).frame(width:56,height:32)
                                    .clipShape(RoundedRectangle(cornerRadius:3))
                            }
                            VStack(alignment:.leading,spacing:1) {
                                Text(s.name).lineLimit(1).truncationMode(.middle)
                                let a = media[s.media]?.kind == .photo ? 0:Int((s.first*Double(fps)).rounded())
                                Text(Timecode.smpte(a,fps:fps)+" → "+Timecode.smpte(a+s.frames-1,fps:fps))
                                    .font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
                            }
                            Spacer()
                            IconButton(symbol:"arrow.up",name:"前に") { move(s.id,-1) }.disabled(i == 0)
                            IconButton(symbol:"arrow.down",name:"後に") { move(s.id,1) }.disabled(i+1 == list.count)
                            IconButton(symbol:"minus.circle",name:"選択から外す") { list.removeAll { $0.id == s.id } }
                        }.padding(6).background(Ink.raised,in:RoundedRectangle(cornerRadius:6))
                    }
                }
            }.frame(minHeight:44,maxHeight:146)
        }.padding(10).frame(width:386).background(Ink.panel)
    }
    private func move(_ id:UUID,_ n:Int) {
        guard let k = list.firstIndex(where:{ $0.id == id }),list.indices.contains(k+n) else { return }
        list.swapAt(k,k+n)
    }
}
