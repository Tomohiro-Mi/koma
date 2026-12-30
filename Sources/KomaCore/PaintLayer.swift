import Foundation
import simd

/// A brush path is independent of output resolution. Pressure and elapsed
/// seconds are retained so both the stroke and the way it appears are editable.
public struct PaintLayer:Codable,Sendable,Hashable {
    public struct Stroke:Codable,Sendable,Hashable,Identifiable {
        public enum Mode:String,CaseIterable,Codable,Sendable {
            case brush = "ブラシ",clone = "スタンプ",restore = "筆跡を消す",hole = "透明にする",soften = "ぼかす",sharpen = "くっきり"
        }
        public enum Sample:String,CaseIterable,Codable,Sendable {
            case original = "この映像",other = "ほかの映像",still = "保存したコマ",current = "前の筆跡を含む"
        }
        public enum Timing:String,CaseIterable,Codable,Sendable {
            case all = "全体",frame = "1 コマ",hold = "ここから",range = "区間",write = "描く動き"
        }
        public var id = UUID()
        public var title = ""
        public var enabled = true
        public var mode = Mode.brush
        public var color = RGBA(1,0.68,0.08)
        public var sample = Sample.original
        public var aligned = true
        public var layer:UUID?
        public var follow:UUID?
        public var source = SIMD2<Double>(0.5,0.5)
        public var copyAngle = 0.0
        public var copyScale = 1.0
        public var flip = false
        public var blend = BlendMode.normal
        public var pressure = false
        public var diameter = 0.045
        public var softness = 0.24
        public var angle = 0.0
        public var roundness = 1.0
        public var taper = 0.0
        public var timing = Timing.all
        public var time = 0.0
        public var span = 1.0
        public var trimIn = ScalarCurve(0)
        public var trimOut = ScalarCurve(1)
        public var opacity = ScalarCurve(1)
        public var size = ScalarCurve(1)
        public var dx = ScalarCurve(0)
        public var dy = ScalarCurve(0)
        /// x, y, pressure (0...1), elapsed seconds from pen down.
        public var points = [SIMD4<Float>]()
        public init() {}
        public var name:String { title.isEmpty ? mode.rawValue:title }
        public var reference:UUID? { mode == .clone && sample == .other ? layer:nil }
        public var origin:SIMD2<Double> {
            guard let v = points.first else { return .zero }
            return SIMD2(Double(v.x),Double(v.y))
        }
        public func range(at t:Double) -> ClosedRange<Double>? {
            guard enabled,!points.isEmpty,opacity.sample(t)>0,size.sample(t)>0 else { return nil }
            var a = trimIn.sample(t), b = trimOut.sample(t)
            if timing != .all && t+0.0000001<time { return nil }
            if (timing == .frame || timing == .range) && t+0.0000001>=time+span { return nil }
            if timing == .write { b = min(b,((t-time)/max(span,1e-8)).clamped(to:0...1)) }
            a = a.clamped(to:0...1);b = b.clamped(to:0...1)
            return b>a || (timing == .write && a == 0 && b == 0 && trimOut.sample(t)>0) ? a...b:nil
        }
        public func offset(_ t:Double,regions:[RegionEffect]) -> SIMD2<Double> {
            var v = SIMD2(dx.sample(t),dy.sample(t))
            if let follow,let r = regions.first(where:{ $0.id == follow }) {
                func center(_ t:Double)->SIMD2<Double> {
                    let b = r.path.value(at:t).bounds
                    return SIMD2(b.x+b.w*0.5,b.y+b.h*0.5)
                }
                v += center(t)-center(time)
            }
            return v
        }
        /// Trim by elapsed gesture time and interpolate an endpoint even when
        /// there are only two pen samples.
        public func segment(_ portion:ClosedRange<Double>)->[SIMD4<Float>] {
            guard let last = points.last,points.count>1,portion != 0...1 else { return points }
            let count = Float(points.count-1)
            func fraction(_ i:Int)->Float { last.w>0 ? points[i].w/last.w:Float(i)/count }
            func index(_ value:Float)->Int {
                var a = 0,b = points.count-1
                while b-a>1 {
                    let i = a+(b-a)/2
                    if fraction(i)<=value { a = i } else { b = i }
                }
                return a
            }
            func point(_ i:Int,_ v:Float)->SIMD4<Float> {
                let a = fraction(i),b = fraction(i+1)
                let mix = b>a ? ((v-a)/(b-a)).clamped(to:0...1):1
                return points[i]+(points[i+1]-points[i])*mix
            }
            let a = Float(portion.lowerBound),b = Float(portion.upperBound)
            let left = index(a),right = index(b)
            var result = [point(left,a)]
            if right>left { result.append(contentsOf:points[(left+1)...right]) }
            if b>a { result.append(point(right,b)) }
            return result
        }
        public mutating func record(x:Double,y:Double,force:Double,elapsed:Double) {
            let t = max(Float(elapsed),points.last?.w ?? 0)
            let v = SIMD4(Float(x.clamped(to:-3...4)),Float(y.clamped(to:-3...4)),Float(force.clamped(to:0...1)),t)
            if let old = points.last,abs(v.x-old.x)+abs(v.y-old.y)<0.000002 { return }
            if points.count < 48000 { points.append(v) }
        }
        public func timed(_ map:(Double)->Double) -> Self {
            var v = self
            v.time = map(time);v.span = max(1e-6,map(time+span)-v.time)
            for key:WritableKeyPath<Self,ScalarCurve> in [\.trimIn,\.trimOut,\.opacity,\.size,\.dx,\.dy] {
                v[keyPath:key] = self[keyPath:key].timed(map)
            }
            return v
        }
        var valid:Bool {
            title.count<=140 && abs(time)<=1e9 && (1e-6...1e8).contains(span) && (0.00002...2).contains(diameter) &&
            (0...1).contains(softness) && (0.01...1).contains(roundness) && (0...1).contains(taper) &&
            abs(angle)<=3600 && abs(copyAngle)<=36000 && (0.01...100).contains(copyScale) &&
            abs(source.x)<=6 && abs(source.y)<=6 && [color.r,color.g,color.b,color.a].allSatisfy { (0...1).contains($0) } &&
            trimIn.valid(0...1) && trimOut.valid(0...1) && opacity.valid(0...1) && size.valid(0...12) && dx.valid(-5...5) && dy.valid(-5...5) &&
            (1...48000).contains(points.count) && points.allSatisfy { q in
                abs(q.x)<=4 && abs(q.y)<=4 && (0...1).contains(q.z) && (0...1e7).contains(q.w)
            } && zip(points,points.dropFirst()).allSatisfy { $0.w <= $1.w }
        }
    }
    public var strokes = [Stroke]()
    public var enabled = true
    public var transparent = false
    public var still:Data?
    public var stillTime:Double?
    public var links:[UUID] { Array(Set(strokes.compactMap(\.reference))) }
    public init() {}
    public mutating func remap(_ map:(UUID)->UUID) {
        for i in strokes.indices {
            if let id = strokes[i].layer { strokes[i].layer = map(id) }
        }
    }
    public func validate() throws {
        guard strokes.count<=2000,strokes.reduce(0,{ $0+$1.points.count })<=500000,
              Set(strokes.map(\.id)).count == strokes.count,strokes.allSatisfy(\.valid),
              (still?.count ?? 0)<=12*1024*1024,abs(stillTime ?? 0)<=1e9 else {
            throw StudioError("ブラシの値か記録量を確認してください。ひとつのクリップに 2,000 筆、合わせて 50 万点まで記録できます。")
        }
    }
    public func timed(_ map:(Double)->Double) -> Self {
        var v = self;v.strokes = strokes.map { $0.timed(map) }
        v.stillTime = stillTime.map(map);return v
    }
    public func archive() throws -> Data {
        var copy = self
        for i in copy.strokes.indices {
            copy.strokes[i].layer = nil;copy.strokes[i].follow = nil
        }
        try copy.validate()
        return try JSONEncoder().encode(copy)
    }
    public static func read(_ data:Data) throws -> Self {
        guard data.count<=84*1024*1024 else { throw StudioError("筆跡ファイルは 84 MB 以内で開けます。") }
        var v = try JSONDecoder().decode(Self.self,from:data)
        for i in v.strokes.indices { v.strokes[i].layer = nil;v.strokes[i].follow = nil }
        try v.validate();return v
    }
}
