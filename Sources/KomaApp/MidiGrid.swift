import SwiftUI
import KomaCore

struct MidiGrid:View {
    @Bindable var desk:MidiDesk
    private struct Grab {
        var selection:Set<UUID>
        var tick:Int
        var key:Int
        var resizing:Bool
        var empty:Bool
    }
    @State private var grab:Grab?
    @State private var dt = 0
    @State private var dk = 0
    private let label = 52.0, ruler = 20.0, rows = 16
    private var notes:[MidiScore.Note] {
        let low = desk.low, high = low+rows, span = desk.ticks
        return desk.track.notes.filter { ($0.tick < span.upperBound && $0.end > span.lowerBound && (low..<high).contains($0.key)) || desk.selected.contains($0.id) }
    }
    var body:some View {
        GeometryReader { proxy in
            let size = proxy.size
            let sy = max(1,(size.height-ruler)/CGFloat(rows))
            let sx = max(1,size.width-label)/CGFloat(desk.span)
            let start = desk.ticks.lowerBound, q = desk.quantum
            let visible = notes
            let render = { (n:MidiScore.Note) -> CGRect in
                let moving = grab?.selection.contains(n.id) == true
                let resize = grab?.resizing == true
                let x = CGFloat(n.tick - start + (moving && !resize ? dt : 0))*sx+label
                let y = CGFloat(desk.low+rows-1-n.key-(moving && !resize ? dk : 0))*sy+ruler
                return CGRect(x:x+0.5,y:y+1,width:max(2,CGFloat(n.length+(moving && resize ? dt : 0))*sx-1),height:max(3,sy-2))
            }
            Canvas { context,_ in
                let frame = CGRect(origin:.zero,size:size)
                context.fill(Path(frame),with:.color(Ink.canvas))
                for i in 0..<rows {
                    let pitch = desk.low+rows-1-i,y = ruler+CGFloat(i)*sy
                    let black = [1,3,6,8,10].contains(pitch%12)
                    context.fill(Path(CGRect(x:label,y:y,width:size.width-label,height:sy-0.5)),with:.color(black ? Ink.canvas : Ink.panel))
                    context.fill(Path(CGRect(x:0,y:y,width:label-1,height:sy-0.6)),with:.color(black ? Ink.line : Ink.text.opacity(0.93)))
                    let key = BeatPattern.pitchName(pitch)
                    context.draw(Text(key).font(.system(size:10,weight:.medium)).foregroundColor(black ? Ink.text : Ink.canvas),at:CGPoint(x:label/2,y:y+sy/2))
                }
                let div = desk.score.division
                let steps = desk.steps
                for j in 0...(desk.bars*steps*4) {
                    let t = start+Int((Double(j*div)/Double(steps)).rounded())
                    let x = label+CGFloat(t-start)*sx
                    let main = j%steps == 0
                    context.fill(Path(CGRect(x:x,y:ruler,width:main ? 1.1 : 0.5,height:size.height-ruler)),with:.color(main ? Ink.faint.opacity(0.62) : Ink.line))
                    if main && t < desk.ticks.upperBound {
                        context.draw(Text("\(1+t/div)").font(.system(size:10).monospacedDigit()).foregroundColor(Ink.dim),at:.init(x:x+4,y:10),anchor:.leading)
                    }
                }
                var plot = context
                plot.clip(to:Path(CGRect(x:label,y:ruler,width:size.width-label,height:size.height-ruler)))
                for n in visible {
                    let rect = render(n), selected = desk.selected.contains(n.id)
                    let color = selected ? Ink.mark : Color(hex:0x65D3C1).opacity(0.35+Double(n.velocity)/195)
                    plot.fill(Path(roundedRect:rect,cornerRadius:2),with:.color(color))
                    if rect.width > 14 {
                        plot.fill(Path(CGRect(x:rect.maxX-4,y:rect.minY+2,width:1,height:max(1,rect.height-4))),with:.color(Ink.canvas.opacity(0.5)))
                    }
                }
                if let g = grab,g.empty {
                    let pos = label+CGFloat(g.tick-start)*sx,y = ruler+CGFloat(desk.low+rows-1-g.key)*sy
                    let w = CGFloat(max(q*desk.newLength,dt+q))*sx
                    plot.fill(Path(CGRect(x:pos,y:y+1,width:w,height:sy-2)),with:.color(Ink.mark.opacity(0.65)))
                }
                for marker in desk.score.markers where desk.ticks.contains(marker.tick) {
                    let x = label+CGFloat(marker.tick-start)*sx
                    context.fill(Path(CGRect(x:x,y:14,width:5,height:5)),with:.color(.cyan))
                }
                if desk.ticks.contains(desk.cursor) {
                    let x = label+CGFloat(desk.cursor-start)*sx
                    context.fill(Path(CGRect(x:x,y:0,width:1.5,height:size.height)),with:.color(.white.opacity(0.85)))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { move in
                let a = move.startLocation
                let tick = max(0,start+Int(floor((a.x-label)/sx/Double(q)))*q)
                let key = (desk.low+rows-1-Int(floor((a.y-ruler)/sy))).clamped(to:0...127)
                if a.y < ruler {
                    if a.x >= label {
                        desk.haltAudio()
                        desk.cursor = max(0,start+Int(((move.location.x-label)/sx/Double(q)).rounded())*q)
                    }
                    return
                }
                guard !desk.recording else { return }
                if grab == nil {
                    if a.x < label {
                        desk.audition(key,velocity:desk.velocity)
                        grab = .init(selection:[],tick:-1,key:key,resizing:false,empty:false)
                        return
                    }
                    if let n = visible.last(where: { render($0).insetBy(dx:-1,dy:-1).contains(a) }) {
                        if desk.erase {
                            desk.revise { $0.notes.removeAll { $0.id == n.id } };desk.selected.remove(n.id)
                            grab = .init(selection:[],tick:-1,key:key,resizing:false,empty:false);return
                        }
                        if desk.extend {
                            if desk.selected.contains(n.id) { desk.selected.remove(n.id) } else { desk.selected.insert(n.id) }
                        } else if !desk.selected.contains(n.id) { desk.selected = [n.id] }
                        let rect = render(n)
                        let stretch = rect.maxX-a.x < min(7,rect.width*0.32)
                        desk.cursor = n.tick
                        grab = .init(selection:desk.selected,tick:n.tick,key:n.key,resizing:stretch,empty:false)
                        desk.audition(n.key,velocity:n.velocity)
                    } else {
                        guard !desk.erase else { return }
                        if desk.extend { desk.selected = []; return }
                        grab = .init(selection:[],tick:tick,key:key,resizing:false,empty:true)
                    }
                }
                dt = Int((move.translation.width/sx/Double(q)).rounded())*q
                dk = -Int((move.translation.height/sy).rounded())
            }.onEnded { _ in
                defer { grab = nil;dt=0;dk=0 }
                guard let g = grab,g.tick >= 0 else { return }
                if g.empty { desk.add(at:g.tick,key:g.key,length:max(q*desk.newLength,dt+q));return }
                if dt != 0 || dk != 0 {
                    if g.resizing {
                        desk.updateNotes("length") { $0.length = ($0.length+dt).clamped(to:1...max(1,MidiScore.maxTick-$0.tick)) }
                    } else {
                        desk.revise { $0.move(g.selection,ticks:dt,keys:dk) }
                        desk.cursor = (g.tick+dt).clamped(to:0...MidiScore.maxTick)
                    }
                }
            })
            .accessibilityLabel("ピアノロール、\(desk.track.name)、\(visible.count) 音")
        }
        .clipShape(RoundedRectangle(cornerRadius:5)).overlay(RoundedRectangle(cornerRadius:5).strokeBorder(Ink.line))
    }
}

