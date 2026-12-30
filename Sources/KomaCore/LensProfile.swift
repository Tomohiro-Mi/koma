import Foundation
import simd

/// Sensor coordinates in the top-left convention. Focal length is a
/// fraction of half the diagonal, independent of proxy or delivery size.
public struct LensProfile:Codable,Sendable,Hashable {
    public enum Edge:String,CaseIterable,Codable,Sendable { case clear = "透明",extend = "引き延ばす",mirror = "反射" }
    public enum Preset:String,CaseIterable { case reset = "標準",small = "軽い樽型",wide = "広角",tight = "糸巻き型",fish = "等距離魚眼",action = "アクションカメラ風",prism = "色のずれ" }
    public var enabled = true
    public var reversed = false
    public var fisheye = false
    public var edge = Edge.clear
    public var focus = ScalarCurve(1)
    public var k1 = ScalarCurve(0)
    public var k2 = ScalarCurve(0)
    public var k3 = ScalarCurve(0)
    public var p1 = ScalarCurve(0)
    public var p2 = ScalarCurve(0)
    public var centerX = ScalarCurve(0.5)
    public var centerY = ScalarCurve(0.5)
    public var zoom = ScalarCurve(1)
    public var red = ScalarCurve(0)
    public var blue = ScalarCurve(0)
    public var falloff = ScalarCurve(0)
    public init() {}
    public static func preset(_ name:Preset)->Self {
        var q = Self()
        switch name {
        case .reset:break
        case .small:q.k1.value = -0.08
        case .wide:q.k1.value = -0.22;q.k2.value = 0.035
        case .tight:q.k1.value = 0.10;q.zoom.value = 1.1
        case .fish:q.fisheye = true;q.focus.value = 0.57
        case .action:q.fisheye = true;q.focus.value = 0.76;q.reversed = true;q.edge = .mirror
        case .prism:q.red.value = 0.014;q.blue.value = -0.012;q.zoom.value = 1.025;q.falloff.value = -0.7
        }
        return q
    }
    static var properties:[WritableKeyPath<Self,ScalarCurve>] {
        [\.focus,\.k1,\.k2,\.k3,\.p1,\.p2,\.centerX,\.centerY,\.zoom,\.red,\.blue,\.falloff]
    }
    public func timed(_ map:(Double)->Double)->Self {
        var q = self
        for k in Self.properties { q[keyPath:k] = q[keyPath:k].timed(map) }
        return q
    }
    public func validate() throws {
        guard focus.valid(0.1...8),k1.valid(-5...5),k2.valid(-5...5),k3.valid(-5...5),
              p1.valid(-1...1),p2.valid(-1...1),centerX.valid(-1...2),centerY.valid(-1...2),
              zoom.valid(0.05...50),red.valid(-0.35...0.35),blue.valid(-0.35...0.35),falloff.valid(-8...8) else {
            throw StudioError("レンズの補正値、画角、中心位置を確認してください。")
        }
    }
    public func archive() throws -> Data { try validate();return try JSONEncoder().encode(self) }
    public static func read(_ data:Data) throws -> Self {
        guard data.count <= 24*1024*1024 else { throw StudioError("レンズファイルは 24 MB 以内で読み込めます。") }
        let value = try JSONDecoder().decode(Self.self,from:data)
        try value.validate();return value
    }
    public struct Model:Sendable {
        public typealias V = SIMD2<Double>
        public var center,ratio:V
        public var k1,k2,k3,p1,p2:Double
        public var fish:Bool
        public func warp(_ x:V) -> V {
            var v = (x-center)*ratio
            if fish {
                let r = simd_length(v)
                if r>1e-10 { v *= atan(r)/r }
            }
            let d = simd_length_squared(v)
            let radial = 1+d*(k1+d*(k2+d*k3))
            let tx = 2*p1*v.x*v.y+p2*(d+2*v.x*v.x)
            let ty = p1*(d+2*v.y*v.y)+2*p2*v.x*v.y
            return center+(v*radial+V(tx,ty))/ratio
        }
        public func unwarp(_ point:V) -> V? {
            let q = (point-center)*ratio
            var v = q
            for _ in 0..<15 {
                let x = v.x,y = v.y,d = simd_length_squared(v)
                let r = 1+d*(k1+d*(k2+d*k3)),g = 2*(k1+2*k2*d+3*k3*d*d)
                let a = r+g*x*x+2*p1*y+6*p2*x,b = g*x*y+2*p1*x+2*p2*y
                let c = r+g*y*y+6*p1*y+2*p2*x
                let determinant = a*c-b*b
                guard determinant > 1e-9,a>0,c>0 else { return nil }
                let dx = x*r+2*p1*x*y+p2*(d+2*x*x)-q.x
                let dy = y*r+p1*(d+2*y*y)+2*p2*x*y-q.y
                let diff = V(c*dx-b*dy,a*dy-b*dx)/determinant
                v -= diff
                if simd_length_squared(diff)<1e-22 {
                    if fish {
                        let len = simd_length(v)
                        guard len<Double.pi*0.5-0.0001 else { return nil }
                        if len>1e-10 { v *= tan(len)/len }
                    }
                    return center+v/ratio
                }
            }
            return nil
        }
    }
    public func model(at t:Double,size:CGSize) -> Model {
        let d = max(0.01,0.5*hypot(size.width,size.height)*focus.sample(t))
        return Model(center:SIMD2(centerX.sample(t),centerY.sample(t)),ratio:SIMD2(size.width/d,size.height/d),
                     k1:k1.sample(t),k2:k2.sample(t),k3:k3.sample(t),p1:p1.sample(t),p2:p2.sample(t),fish:fisheye)
    }
    /// Test the complete perimeter and all three channel offsets, with a
    /// margin of one output pixel. Lens profiles with folds can have holes
    /// inside the frame and still need a visual check.
    public func fitting(at t:Double,size:CGSize) throws -> Double {
        let model = model(at:t,size:size)
        let lo = SIMD2(1/size.width,1/size.height),hi = SIMD2<Double>(repeating:1)-lo
        let shifts = [min(red.sample(t),blue.sample(t),0),max(red.sample(t),blue.sample(t),0)]
        func valid(_ z:Double) -> Bool {
            for j in 0...64 { for i in [0,1,2,3] {
                let r = Double(j)/64
                let uv = i<2 ? SIMD2(r,Double(i)):SIMD2(Double(i-2),r)
                let v = model.center+(uv-model.center)/z
                guard let p = reversed ? model.unwarp(v):model.warp(v) else { return false }
                for s in shifts {
                    let w = p+(p-model.center)*s
                    if w.x<lo.x || w.x>hi.x || w.y<lo.y || w.y>hi.y { return false }
                }
            } }
            return true
        }
        var a = 0.1,b = 1.0
        while !valid(b) && b<50 { b = min(50,b*1.5) }
        guard valid(b) else { throw StudioError("画面に収まる倍率を見つけられません。レンズの中心とゆがみを確認してください。") }
        for _ in 0..<14 {
            let mid = (a+b)*0.5
            if valid(mid) { b = mid } else { a = mid }
        }
        return b
    }
}
