import Foundation
import KomaCore

struct LinkProgram {
    struct Binding {
        var link:PropertyLink
        var expression:MotionExpression?
    }
    let ports:[RigParameter:Binding]
    init(_ list:[PropertyLink]) {
        ports = Dictionary(list.filter(\.enabled).map { item in
            let fx = item.formula.isEmpty ? nil:try? MotionExpression(item.formula)
            return (item.target,Binding(link:item,expression:fx))
        },uniquingKeysWith:{ a,_ in a })
    }
}

extension LayerIndex {
    func driven(_ base:Clip,plan:RenderPlan,frame:Double) -> Clip {
        let input = motion(base,plan:plan,frame:frame)
        guard let program = programs[base.id] else { return input }
        var result = input
        let t = input.designTime(frame-Double(input.start),fps:plan.project.fps)
        for (port,binding) in program.ports {
            if let value = resolve(port,on:input,plan:plan,frame:frame,binding:binding,depth:0) {
                port.write(value,to:&result,seconds:t)
            }
        }
        return result
    }
    /// Each port has at most one upstream driver. Resolving only the requested
    /// port avoids exponential work with chains of multichannel controllers.
    private func resolve(_ port:RigParameter,on base:Clip,plan:RenderPlan,frame:Double,
                         binding:LinkProgram.Binding?,depth:Int) -> Double? {
        let rate = plan.project.fps,fps = Double(rate),now = frame/fps
        let pulse = plan.pulse(now),phase = plan.beatPhase(now)
        guard let initial = port.read(base,frame:frame,rate:rate,beat:pulse,phase:phase) else { return nil }
        guard let binding,depth < 16 else { return initial }
        let b = binding.link
        let shifted = frame-b.delay*fps
        var raw:Double?
        if let id = b.source {
            var src = clip(id,at:shifted)
            if src == nil && b.extend { src = nearest(id,at:shifted) }
            if let src {
                let f = shifted.clamped(to:Double(src.start)...Double(max(src.start,src.end-1)))
                let c = motion(src,plan:plan,frame:f)
                raw = resolve(b.input,on:c,plan:plan,frame:f,binding:programs[src.id]?.ports[b.input],depth:depth+1)
            }
        } else {
            // A local source is always read before links. This permits, for
            // example, mapping the horizontal curve to both X and opacity.
            let f = b.extend ? shifted.clamped(to:Double(base.start)...Double(max(base.start,base.end-1))):shifted
            if Double(base.start) <= f && f < Double(base.end) {
                let src = f == frame ? base:motion(original(base.id) ?? base,plan:plan,frame:f)
                raw = b.input.read(src,frame:f,rate:rate,beat:plan.pulse(f/fps),phase:plan.beatPhase(f/fps))
            }
        }
        guard var value = raw else { return initial }
        if let program = binding.expression {
            value = program.evaluate(value:value,time:base.designTime(frame-Double(base.start),fps:rate),
                                     fps:rate,duration:Double(base.signalDuration)/fps,beat:pulse,phase:phase,base:initial)
        }
        return b.result(initial,value)
    }
}

public extension RenderPlan {
    func evaluated(_ id:UUID,frame:Double) -> Clip? {
        guard let c = project.clip(id) else { return nil }
        return layers.driven(c,plan:self,frame:frame)
    }
}
