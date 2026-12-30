import CoreGraphics
import Foundation

/// Open and closed subpaths are stored in frame coordinates. SVG import and
/// manual editing share the same anchors and relative cubic tangents.
public struct VectorSubpath: Hashable, Codable, Sendable {
    public var contour: Contour
    public var closed: Bool
    public init(_ knots:[CurveKnot],closed:Bool = false) {
        contour = Contour(.bezier); contour.points = knots; self.closed = closed
    }
    public static let wave:Self = {
        var p = Self([CurveKnot(0.12,0.61),CurveKnot(0.36,0.32),CurveKnot(0.64,0.68),CurveKnot(0.88,0.39)])
        p.contour.points[0].outX = 0.085
        p.contour.points[3].inX = -0.085
        for i in [1,2] { p.contour.points[i].inX = -0.115; p.contour.points[i].outX = 0.115 }
        return p
    }()
    public static func circle(aspect:Double) -> Self {
        let w = 0.34*min(1,1/aspect), h = 0.34*min(1,aspect), k = 0.5522847498307936
        var p = [CurveKnot(0.5,0.5-h),CurveKnot(0.5+w,0.5),CurveKnot(0.5,0.5+h),CurveKnot(0.5-w,0.5)]
        p[0].outX = k*w; p[1].outY = k*h; p[2].outX = -k*w; p[3].outY = -k*h
        for i in p.indices { p[i].inX = -p[i].outX; p[i].inY = -p[i].outY }
        return Self(p,closed:true)
    }
    public var valid:Bool {
        (2...8192).contains(contour.points.count) && contour.shape == .bezier && contour.points.allSatisfy {
            [abs($0.x),abs($0.y),abs($0.inX),abs($0.inY),abs($0.outX),abs($0.outY)].allSatisfy { $0 <= 64 }
        }
    }
    public func route(in size:CGSize) -> MeasuredRoute { MeasuredRoute(self,size) }
    public func reversed() -> Self {
        var p = contour.points.reversed().map { a -> CurveKnot in
            var b = a; b.inX = a.outX; b.inY = a.outY; b.outX = a.inX; b.outY = a.inY
            return b
        }
        if closed,let last = p.popLast() { p.insert(last,at:0) }
        return Self(p,closed:closed)
    }
}

public struct MeasuredRoute: Sendable {
    public let positions:[CGPoint]
    public let distances:[Double]
    public var length:Double { distances.last ?? 0 }
    public struct Sample:Sendable { public let point:CGPoint; public let angle:Double }
    /// Recursive subdivision keeps even very eccentric curves smooth at 4K.
    /// A hard vertex limit bounds memory for malformed or extremely large paths.
    public init(_ line:VectorSubpath,_ size:CGSize) {
        var points = [CGPoint](), lengths = [Double]()
        func point(_ x:Double,_ y:Double) -> CGPoint { .init(x:x*size.width,y:y*size.height) }
        func distance(_ a:CGPoint,_ b:CGPoint) -> Double { hypot(a.x-b.x,a.y-b.y) }
        func mid(_ a:CGPoint,_ b:CGPoint) -> CGPoint { .init(x:(a.x+b.x)/2,y:(a.y+b.y)/2) }
        func append(_ p:CGPoint) {
            if let last = points.last {
                let d = distance(last,p)
                if d <= 1e-8 { return }
                lengths.append((lengths.last ?? 0)+d)
            } else { lengths.append(0) }
            points.append(p)
        }
        func cubic(_ p:CGPoint,_ a:CGPoint,_ b:CGPoint,_ q:CGPoint,_ n:Int) {
            let chord = distance(p,q), hull = distance(p,a)+distance(a,b)+distance(b,q)
            if hull-chord < 0.008 || n >= 12 || points.count >= 131072 { append(q); return }
            let x = mid(p,a),y = mid(a,b),z = mid(b,q),u = mid(x,y),v = mid(y,z),m = mid(u,v)
            cubic(p,x,u,m,n+1); cubic(m,v,z,q,n+1)
        }
        let knots = line.contour.points
        if let first = knots.first,knots.count > 1 {
            append(point(first.x,first.y))
            for i in 0..<(line.closed ? knots.count : knots.count-1) {
                let a = knots[i],b = knots[(i+1)%knots.count]
                cubic(point(a.x,a.y),point(a.x+a.outX,a.y+a.outY),point(b.x+b.inX,b.y+b.inY),point(b.x,b.y),0)
            }
        }
        positions = points; distances = lengths
    }
    private func edge(_ d:Double) -> Int {
        var lo = 0, hi = positions.count-1
        while hi > lo+1 {
            let m = (lo+hi)/2
            if distances[m] <= d { lo = m } else { hi = m }
        }
        return lo
    }
    public func sample(_ fraction:Double) -> Sample {
        guard positions.count >= 2 else { return Sample(point:positions.first ?? .zero,angle:0) }
        let d = fraction.clamped(to:0...1)*length
        let i = edge(d), a = positions[i], b = positions[i+1]
        let k = (d-distances[i]) / max(1e-8,distances[i+1]-distances[i])
        return Sample(point:.init(x:a.x+(b.x-a.x)*k,y:a.y+(b.y-a.y)*k),angle:atan2(b.y-a.y,b.x-a.x))
    }
    public func append(to path:CGMutablePath,from:Double,to:Double) {
        guard positions.count >= 2, from < to else { return }
        path.move(to:sample(from).point)
        let start = edge(from*length)+1, last = edge(to*length)
        if start <= last { for i in start...last { path.addLine(to:positions[i]) } }
        path.addLine(to:sample(to).point)
    }
}

public struct MotionRoute: Hashable, Codable, Sendable {
    public enum Mode:String,CaseIterable,Codable,Sendable { case move = "位置を動かす", letters = "文字を並べる" }
    public enum Loop:String,CaseIterable,Codable,Sendable { case once = "1 回", repeatPath = "繰り返し", alternate = "往復" }
    public var mode:Mode = .move
    public var path = VectorSubpath.wave
    public var loop:Loop = .once
    public var oriented = true, ease = true
    public var start = 0.0, duration = 2.0
    public var from = 0.0, to = 1.0
    public var spread = 1.0
    public init() {}
    public func position(at seconds:Double) -> Double {
        var t = max(0,seconds-start)/max(0.001,duration)
        switch loop {
        case .once:t = min(1,t)
        case .repeatPath:t -= floor(t)
        case .alternate:t = 1-abs(1-t.truncatingRemainder(dividingBy:2))
        }
        if ease { t = t*t*(3-2*t) }
        return from+(to-from)*t
    }
    var valid:Bool {
        path.valid && abs(start) <= 1e9 && (0.001...1e8).contains(duration) && abs(from) <= 4 && abs(to) <= 4 && (0.01...8).contains(spread)
    }
}

public struct VectorGradient: Hashable,Codable,Sendable {
    public var x1 = 0.0, y1 = 0.0, x2 = 1.0, y2 = 0.0
    public var colors = [RGBA(hex:"#71E3CD"),RGBA(hex:"#9475FF")]
    public var stops = [0.0,1.0]
    public init() {}
    var valid:Bool {
        colors.count == stops.count && (2...128).contains(stops.count) && stops.allSatisfy { (0...1).contains($0) }
        && stops == stops.sorted() && [x1,y1,x2,y2].allSatisfy { abs($0) <= 32 }
    }
}
public struct VectorShape: Hashable, Codable, Sendable, Identifiable {
    public var id = UUID()
    public var label = ""
    public var paths:[VectorSubpath]
    public var gradient:VectorGradient?
    public var fill = RGBA.clear
    public var stroke = RGBA(hex:"#71E3CD")
    public var width = 0.012
    public var dash = 0.0
    public var opacity = 1.0
    public var evenOdd = false
    public var round = true
    public init(_ paths:[VectorSubpath] = [.wave]) { self.paths = paths }
}
public struct VectorArtwork: Hashable, Codable, Sendable {
    public var shapes:[VectorShape] = [VectorShape()]
    public var trimStart = 0.0
    public var trimLength = 1.0
    public var sequential = false
    public var drawFill = true
    public var march = 0.0
    public init() {}
    public func validate() throws {
        guard (1...1024).contains(shapes.count),Set(shapes.map(\.id)).count == shapes.count,
              (0...1).contains(trimStart),(0.001...1).contains(trimLength),abs(march) <= 5 else {
            throw StudioError("図形数、線の範囲、または破線の速度を確認してください。")
        }
        var count = 0
        for s in shapes {
            guard s.gradient?.valid != false,!s.paths.isEmpty,s.paths.allSatisfy(\.valid),(0...2).contains(s.width),(0...2).contains(s.dash),
                  (0...1).contains(s.opacity),s.label.count <= 1024 else { throw StudioError("図形の線や制御点を確認してください。") }
            for path in s.paths {
                count += path.contour.points.count
                if count > 32768 { throw StudioError("1 枚の図形の頂点は 32,768 点までです。") }
            }
        }
    }
    public func clip(start:Int,duration:Int,fps:FrameRate) -> Clip {
        var g = GraphicSpec(.path); g.art = self
        var c = g.clip(start:start,duration:duration,fps:fps)
        c.name = "ベクター図形"
        return c
    }
}

