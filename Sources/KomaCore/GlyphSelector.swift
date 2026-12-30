import Foundation

public struct GlyphSelector:Sendable {
    private var rule:GlyphAnimation
    private var curve:MotionExpression?
    private var ranks:[Int] = []
    private var left:Double,right:Double
    private var gain:Double
    private var time:Double
    private var count:Int
    private var length:Double
    private var fps:FrameRate
    private var beat:Double
    private var phase:Double
    private func noise(_ n:Double) -> Double {
        let v = sin(n*71.23+Double(rule.seed)*0.37)*42731.5
        return v-floor(v)
    }
    public init(_ effect:GlyphAnimation,count:Int,time:Double,duration:Double,fps:FrameRate,beat:Double = 0,phase:Double = 0) {
        self.rule = effect;self.count = max(0,count);self.time = time
        self.fps = fps;self.length = duration;self.beat = beat;self.phase = phase
        let k = effect.key(at:time)
        gain = k.amount;left = Double(effect.first)-1+k.offset
        right = (effect.last == 0 ? Double(count) : Double(effect.last))+k.offset
        if effect.mode == .formula { curve = try? MotionExpression(effect.formula) }
        if effect.order == .random,count > 1,count <= 1_000_000 {
            let n = max(1,min(count,Int((right-left).clamped(to:1...1_000_000).rounded())))
            ranks = Array(0..<n)
            var generator = UInt32(truncatingIfNeeded:effect.seed)
            for i in stride(from:n-1,through:1,by:-1) {
                generator = generator &* 1664525 &+ 1013904223
                ranks.swapAt(i,Int(generator)%Int(i+1))
            }
        }
    }
    public func strength(_ index:Int,line:Int = 0,word:Int = 0) -> Double {
        guard rule.enabled,index >= 0,index < count else { return 0 }
        let x = Double(index)
        let coverage = max(0,min(x+1,right)-max(x,left))
        guard coverage > 0 else { return 0 }
        let end = max(0,right-left-1)
        let position = (x-left).clamped(to:0...end)
        let unit = end > 0 ? (position+0.5)/(end+1):0.5
        let order:Double
        switch rule.order {
        case .forward: order = position
        case .reverse: order = end-position
        case .middle: order = floor(abs(position-end*0.5))
        case .edges: order = min(position,end-position)
        case .random:
            order = ranks.isEmpty ? 0:Double(ranks[min(ranks.count-1,Int(position))])
        }
        let t = time-rule.start-rule.stagger*order
        let u = t/max(0.001,rule.duration)
        let f:Double
        switch rule.mode {
        case .fixed: f = 1
        case .enter: f = 1-rule.interpolation(u)
        case .exit: f = rule.interpolation(u)
        case .pass: f = rule.interpolation(1-abs(u*2-1))
        case .wave: f = 0.5-0.5*cos(t*2*Double.pi*rule.frequency)
        case .noise:
            let sample = t*rule.frequency+Double(index)*279.937
            let a = floor(sample),k = sample-a
            f = noise(a)+(noise(a+1)-noise(a))*k*k*(3-2*k)
        case .beat: f = time >= rule.start ? beat : 0
        case .formula:
            f = curve?.evaluate(value:1,time:t,fps:fps,duration:length,beat:beat,phase:phase,index:index+1,count:count,line:line+1,word:word+1) ?? 0
        }
        let weight = gain*coverage*rule.shape.strength(unit)*f
        return weight.isFinite ? weight.clamped(to:-10...10):0
    }
}
