import Foundation

/// A time curve in design seconds. Split clips keep their design offset, so
/// non-linear motion is identical on either side of an arbitrary cut.
public struct ScalarCurve:Codable,Hashable,Sendable {
    public struct Point:Identifiable,Codable,Hashable,Sendable {
        public var time:Double
        public var value:Double
        public var ease:Easing
        public var id:Double { time }
        public init(_ time:Double,_ value:Double,_ ease:Easing = .linear) {
            self.time = time;self.value = value;self.ease = ease
        }
    }
    public var value:Double
    public var keys:[Point]
    public init(_ value:Double,keys:[Point] = []) { self.value = value;self.keys = keys }
    public func sample(_ t:Double) -> Double {
        guard let a = keys.first,let b = keys.last else { return value }
        if t <= a.time { return a.value }
        if t >= b.time { return b.value }
        var i = 0,j = keys.count-1
        while j-i > 1 {
            let m = (i+j)/2
            if keys[m].time <= t { i = m } else { j = m }
        }
        let x = keys[i],y = keys[j]
        let f = y.ease((t-x.time)/max(1e-12,y.time-x.time))
        return x.value+(y.value-x.value)*f
    }
    private func lowerBound(_ t:Double) -> Int {
        var lo = 0,hi = keys.count
        while lo < hi {
            let m = lo+(hi-lo)/2
            if keys[m].time < t { lo = m+1 } else { hi = m }
        }
        return lo
    }
    public func index(at t:Double) -> Int? {
        let i = lowerBound(t)
        if i > 0 && abs(keys[i-1].time-t) < 1e-6 { return i-1 }
        return i < keys.count && abs(keys[i].time-t) < 1e-6 ? i:nil
    }
    public mutating func set(_ t:Double,_ v:Double,ease:Easing? = nil) {
        if let i = index(at:t) {
            keys[i].value = v
            if let ease { keys[i].ease = ease }
        } else {
            let pt = Point(t,v,ease ?? .linear)
            keys.insert(pt,at:lowerBound(t))
        }
    }
    public mutating func remove(_ t:Double) {
        if let i = index(at:t) {
            let last = keys.remove(at:i)
            if keys.isEmpty { value = last.value }
        }
    }
    public func valid(_ limits:ClosedRange<Double> = -1e7...1e7) -> Bool {
        limits.contains(value) && keys.count <= 120000 && keys.allSatisfy { limits.contains($0.value) && abs($0.time) <= 1e10 } &&
            zip(keys,keys.dropFirst()).allSatisfy { $0.time < $1.time }
    }
    public func timed(_ map:(Double)->Double) -> Self {
        var r = self
        for i in r.keys.indices { r.keys[i].time = map(r.keys[i].time) }
        return r
    }
}
