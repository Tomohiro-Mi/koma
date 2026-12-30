import Foundation

/// Source seconds against output time. The play window lies in the original
/// curve's time domain. Slicing the window preserves the exact curve, including
/// the shape of both Bezier handles and holds straddling an edit.
public struct TimeMap:Codable,Equatable,Hashable,Sendable {
    public struct Knot:Codable,Equatable,Hashable,Sendable,Identifiable {
        public enum Interpolation:String,Codable,CaseIterable,Sendable { case linear = "一定", bezier = "ベジェ", hold = "停止・ジャンプ" }
        public var id = UUID()
        public var position:Double
        public var source:Double
        public var mode:Interpolation
        public var timing:BezierTiming
        public init(_ u:Double,_ seconds:Double,_ mode:Interpolation = .linear,_ timing:BezierTiming = BezierTiming()) {
            self.position = u;self.source = seconds;self.mode = mode;self.timing = timing
        }
    }
    public enum Preset:String,CaseIterable,Sendable {
        case linear = "一定",accelerate = "緩急",freeze = "中央で停止",repeatPart = "リプレイ",bounce = "往復",backtrack = "戻って進む",reverse = "逆再生"
        public func keys(_ seconds:Double) -> [Knot] {
            let d = max(0,seconds)
            switch self {
            case .linear:return [Knot(0,0),Knot(1,d)]
            case .accelerate:return [Knot(0,0,.bezier,BezierTiming(0.4,0.95,0.45,0.99)),Knot(0.5,0.5*d,.bezier,BezierTiming(0.55,0.01,0.6,0.05)),Knot(1,d)]
            case .freeze:return [Knot(0,0),Knot(0.33,d/2),Knot(0.67,d/2),Knot(1,d)]
            case .repeatPart:return [Knot(0,0),Knot(0.42,d*0.6,.hold),Knot(0.45,d*0.3),Knot(1,d)]
            case .bounce:return [Knot(0,0),Knot(0.5,d),Knot(1,0)]
            case .backtrack:return [Knot(0,0),Knot(0.4,d*0.7,.bezier),Knot(0.6,d*0.3),Knot(1,d)]
            case .reverse:return [Knot(0,d),Knot(1,0)]
            }
        }
    }
    public private(set) var keys:[Knot]
    public private(set) var preset:SpeedCurve?
    public private(set) var start = 0.0
    public private(set) var end = 1.0
    public private(set) var minimum = 0.0
    public private(set) var maximum = 0.0
    public private(set) var descends = false
    public private(set) var ascends = false
    public var span:Double { maximum-minimum }
    public var reverseSound = true
    /// When a reverse pass begins at a source Out point, sample the picture
    /// immediately before that exclusive boundary, without moving the audio.
    public var exclusiveOut:Bool?
    public init(_ keys:[Knot]) throws {
        self.keys = keys
        try checkKeys()
        measure()
    }
    public init(curve:SpeedCurve,length:Double) {
        keys = [Knot(0,0),Knot(1,max(0,length))]
        preset = curve;measure()
    }
    public func validate() throws {
        try checkKeys()
        var copy = self
        copy.measure()
        guard abs(copy.minimum-minimum) < 1e-7,abs(copy.maximum-maximum) < 1e-7,
              copy.descends == descends,copy.ascends == ascends else { throw StudioError("時間カーブを再計算できません。") }
    }
    private func checkKeys() throws {
        guard (2...25000).contains(keys.count),start < end,abs(start) <= 1e8,abs(end) <= 1e8,
              keys.first?.position == 0,keys.last?.position == 1,Set(keys.map(\.id)).count == keys.count,
              (preset == nil || (keys.count == 2 && keys.first?.source == 0)),
              zip(keys,keys.dropFirst()).allSatisfy({ $0.position < $1.position }),
              keys.allSatisfy({ k in
                  let b = k.timing
                  return abs(k.source) <= 1e8 && k.source.isFinite && k.position.isFinite &&
                    (0...1).contains(b.x1) && (0...1).contains(b.x2) && (0...1).contains(b.y1) && (0...1).contains(b.y2)
              }) else { throw StudioError("時間カーブには先頭と末尾を含め、出力位置の異なる 2〜25,000 点を指定してください。") }
    }
    public func position(_ local:Double) -> Double { start+(end-start)*local }
    public func local(_ position:Double) -> Double { (position-start)/(end-start) }
    private func interval(_ x:Double) -> Int {
        var a = 0,b = keys.count-1
        while b > a+1 {
            let mid = (a+b)/2
            if keys[mid].position <= x+1e-12 { a = mid } else { b = mid }
        }
        return a
    }
    /// Continuous media time, in seconds relative to the original source In.
    public func raw(_ x:Double) -> Double {
        guard let first = keys.first,let last = keys.last,keys.count > 1 else { return 0 }
        if let preset {
            return last.source*((0...1).contains(x) ? preset.progress(x):x)
        }
        if x <= 0 { return first.source }
        if x >= 1-1e-12 { return last.source }
        let i = interval(x),a = keys[i],b = keys[i+1]
        let u = ((x-a.position)/(b.position-a.position)).clamped(to:0...1)
        let v:Double
        switch a.mode {
        case .linear:v = u
        case .bezier:v = a.timing.value(u)
        case .hold:v = 0
        }
        return a.source+(b.source-a.source)*v
    }
    public func offset(_ u:Double,mirrored:Bool = false) -> Double {
        let v = raw(position(u))
        return mirrored ? maximum-v : v-minimum
    }
    public func isHold(_ u:Double) -> Bool {
        guard preset == nil,keys.count >= 2 else { return false }
        let x = position(u)
        if x < 0 || x >= 1 { return true }
        return keys[interval(x)].mode == .hold
    }
    public var breaks:[Double] {
        if preset != nil { return [] }
        return keys.map { local($0.position) }.filter { $0 >= 0 && $0 <= 1 }
    }
    /// Normalized progress of a preset, or exact key values for a custom curve.
    public func cropped(from a:Double,to b:Double) -> Self {
        guard b > a else { return self }
        var copy = self
        copy.start = position(a);copy.end = position(b)
        copy.measure()
        return copy
    }
    private mutating func measure() {
        var previous = raw(start),last = start
        minimum = previous;maximum = previous;descends = false;ascends = false
        func include(_ x:Double,_ y:Double) {
            if !isHold(local((last+x)*0.5)) {
                if y < previous-1e-10 { descends = true }
                if y > previous+1e-10 { ascends = true }
            }
            minimum = min(minimum,y);maximum = max(maximum,y);previous = y;last = x
        }
        for key in keys where key.position > start && key.position < end { include(key.position,key.source) }
        include(end,raw(end))
    }
    public func speed(at u:Double,duration:Double) -> Double {
        let d = 0.00001
        let lo = max(0,u-d),hi = min(1,u+d)
        guard hi > lo,duration > 0,!isHold(u) else { return 0 }
        return (offset(hi)-offset(lo))/((hi-lo)*duration)
    }

    /// Exact slice of a custom graph. Split cubic handles with de Casteljau
    /// subdivision, preserving timing on both sides of the new edit point.
    public func editableKeys(inserting position:Double? = nil) -> [Knot] {
        if preset != nil {
            return (0...80).map { k in
                let u = Double(k)/80
                return Knot(u,offset(u))
            }
        }
        if start == 0 && end == 1 && minimum == 0 && position == nil { return keys }
        var knots = keys
        func insert(_ x:Double) {
            guard !knots.contains(where:{ abs(x-$0.position) < 1e-11 }) else { return }
            if x < 0 { knots.insert(Knot(x,keys[0].source),at:0);return }
            if x > 1 { knots.append(Knot(x,keys[keys.count-1].source));return }
            guard let i = knots.lastIndex(where:{ $0.position < x }),i+1 < knots.count else { return }
            let a = knots[i],b = knots[i+1]
            var k = Knot(x,raw(x),a.mode)
            if a.mode == .bezier {
                let (head,tail) = a.timing.subdivide((x-a.position)/(b.position-a.position))
                knots[i].timing = head;k.timing = tail
            }
            knots.insert(k,at:i+1)
        }
        insert(start);insert(end)
        if let u = position,u > 0,u < 1 { insert(self.position(u)) }
        var output = knots.filter { $0.position >= start-1e-11 && $0.position <= end+1e-11 }.map { knot -> Knot in
            var k = knot;k.position = local(knot.position);k.source -= minimum;return k
        }
        if output.count < 2 { return [Knot(0,offset(0)),Knot(1,offset(1))] }
        output[0].position = 0;output[output.count-1].position = 1
        return output
    }
}

private extension BezierTiming {
    func subdivide(_ x:Double) -> (Self,Self) {
        typealias V = SIMD2<Double>
        let a = V(x1,y1),b = V(x2,y2),last = V(repeating:1)
        func mix(_ a:V,_ b:V,_ t:Double) -> V { a+(b-a)*t }
        var lo = 0.0,hi = 1.0
        for _ in 0..<44 {
            let t = (lo+hi)/2,u = 1-t
            let current = 3*t*u*(u*x1+t*x2)+t*t*t
            if current < x { lo = t } else { hi = t }
        }
        let t = (lo+hi)/2
        let p = a*t,q = mix(a,b,t),r = mix(b,last,t)
        let d = mix(p,q,t),e = mix(q,r,t),s = mix(d,e,t)
        func normalized(_ p:V,_ q:V,_ a:V,_ b:V) -> BezierTiming {
            let delta = b-a
            if delta.x <= 1e-14 || delta.y <= 1e-14 { return BezierTiming() }
            let u = (p-a)/delta,v = (q-a)/delta
            return BezierTiming(u.x.clamped(to:0...1),u.y.clamped(to:0...1),v.x.clamped(to:0...1),v.y.clamped(to:0...1))
        }
        return (normalized(p,d,.zero,s),normalized(e,r,s,last))
    }
}
