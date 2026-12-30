import CoreGraphics
import Foundation
import KomaCore
import simd

/// Calibrated planar pose in a pinhole camera. Assumes square pixels, a centred
/// principal point, no lens distortion and a measured rectangular reference.
public enum CameraMatch {
    public typealias Plane = StageFixture.Plane
    private typealias V = SIMD3<Double>
    private typealias XY = SIMD2<Double>
    private typealias Matrix = simd_double3x3
    public struct Report:Sendable {
        public let camera:StageFixture
        public let rms:Double
        public let worst:Double
        public let worstTime:Double
        public let count:Int
        public func applying(to scene:Scene3D) throws -> Scene3D {
            var s = scene
            var bank = s.stage.rig
            if let i = bank.items.firstIndex(where:{ $0.id == camera.id }) { bank.items[i] = camera }
            else { bank.items.append(camera) }
            bank.camera = camera.id
            s.stage.rig = bank
            if let plane = camera.plane,plane.placement == .floor { s.stage.floorY = plane.offset }
            try s.validate()
            return s
        }
    }
    private static let corners = [XY(0,0),XY(1,0),XY(1,1),XY(0,1)]
    private static let invalid = StudioError("長方形の左上・右上・右下・左下の順に四隅を合わせ、面の大きさと画角を確認してください。")
    private static func matrix(_ shape:Contour) throws -> Matrix {
        let points = shape.points.map { XY($0.x,$0.y) }
        guard points.count == 4,points.allSatisfy({ abs($0.x) <= 10 && abs($0.y) <= 10 }) else { throw invalid }
        for i in 0..<4 {
            let a = points[(i+1)%4]-points[i],b = points[(i+2)%4]-points[(i+1)%4]
            guard a.x*b.y-a.y*b.x > 1e-6 else { throw invalid }
        }
        let pairs = zip(corners,points).map { PlanarSolve.Pair(a:$0,b:$1) }
        guard let h = PlanarSolve.least(pairs) else { throw invalid }
        return h
    }
    private static func axes(_ h:Matrix,_ ref:Plane,_ aspect:Double) -> (V,V,V) {
        func ray(_ v:V) -> V { V((v.x*2-v.z)*aspect,v.z-2*v.y,-v.z) }
        let v = ray(h*V(0.5,0.5,1))
        return (ray(h.columns.0)/ref.width,ray(h.columns.1)/(-ref.height),v)
    }
    /// Estimate tan(yfov / 2)^2 from the two independent constraints on
    /// orthogonal unit axes. A fronto-parallel view has no focal information.
    public static func estimateAngle(_ ref:Plane,aspect:Double) throws -> Double {
        guard ref.width > 0,ref.height > 0,aspect > 0 else { throw invalid }
        var estimates = [Double]()
        let n = max(1,ref.path.keys.count)
        for i in stride(from:0,to:n,by:max(1,n/150)) {
            let shape = ref.path.keys.isEmpty ? ref.path.base : ref.path.keys[i].contour
            let (a,b,_) = axes(try matrix(shape),ref,aspect)
            let left = XY(a.x*b.x+a.y*b.y,a.x*a.x+a.y*a.y-b.x*b.x-b.y*b.y)
            let right = XY(-a.z*b.z,b.z*b.z-a.z*a.z)
            let scale = simd_length_squared(a)+simd_length_squared(b)
            guard simd_length(left) > scale*0.004,simd_length(right) > 1e-12 else { continue }
            let squared = simd_dot(left,right)/simd_length_squared(left)
            guard squared > 0,simd_length(left*squared-right) < 0.4*simd_length(right) else { continue }
            let value = atan(sqrt(squared))*360/Double.pi
            if (5...145).contains(value) { estimates.append(value) }
        }
        guard !estimates.isEmpty else { throw StudioError("正面に近い面や比率が合っていない面からは画角を推定できません。撮影したレンズの縦画角を指定してください。") }
        estimates.sort()
        return estimates[estimates.count/2]
    }

    private struct Pose {
        var r:Matrix,t:V
        func transform(_ p:V) -> V { r*p+t }
    }
    private struct Measurement {
        var points:[V]
        var pixels:[XY]
        var focal:Double
        func error(_ pose:Pose) -> Double {
            var e = 0.0
            for i in 0..<4 {
                let v = pose.transform(points[i])
                guard v.z < -0.04,v.z > -100 else { return .infinity }
                let p = XY(v.x,-v.y)*(focal/(-v.z))
                e += simd_length_squared(p-pixels[i])
            }
            return e
        }
        /// Refine the orthonormal pose in SE(3) using pixel residuals, with
        /// damping near a straight-on view. Reject all steps behind the camera.
        func refine(_ initial:Pose) throws -> (Pose,Double) {
            var pose = initial,e = error(initial),damping = 1e-4
            guard e.isFinite else { throw StudioError("推定距離が 3D の描画範囲外です。基準面の縦と横を同じ倍率で調整してください。") }
            if e < 1e-12 { return (pose,e) }
            for _ in 0..<10 {
                var h = [Double](repeating:0,count:42)
                func add(_ q:V,_ g:V,_ residual:Double) {
                    let c = simd_cross(q,g)
                    let a = [c.x,c.y,c.z,g.x,g.y,g.z]
                    for i in 0..<6 {
                        for j in 0..<6 { h[i*7+j] += a[i]*a[j] }
                        h[i*7+6] += a[i]*residual
                    }
                }
                for i in 0..<4 {
                    let v = pose.transform(points[i])
                    let d = -v.z,k = focal/d
                    add(v,V(k,0,k*v.x/d),pixels[i].x-k*v.x)
                    add(v,V(0,-k,-k*v.y/d),pixels[i].y+k*v.y)
                }
                for i in 0..<6 { h[i*7+i] += damping*(1+h[i*7+i]) }
                guard let solution = CameraMatch.solve(&h) else { break }
                let a = V(solution[0],solution[1],solution[2])
                let s = V(solution[3],solution[4],solution[5])
                let length = simd_length(a)
                let rotation = length > 1e-12 ? Matrix(simd_quatd(angle:length,axis:a/length)) : matrix_identity_double3x3
                let next = Pose(r:rotation*pose.r,t:rotation*pose.t+s)
                let value = error(next)
                if value < e {
                    let change = e-value
                    pose = next;e = value;damping = max(1e-8,damping*0.2)
                    if change < 1e-8 { break }
                } else { damping *= 10 }
            }
            return (pose,e)
        }
    }
    private static func solve(_ a:inout [Double]) -> [Double]? {
        for i in 0..<6 {
            var pivot = i
            for k in i..<6 where abs(a[7*k+i]) > abs(a[7*pivot+i]) { pivot = k }
            if abs(a[7*pivot+i]) < 1e-14 { return nil }
            if pivot != i { for j in i..<7 { a.swapAt(i*7+j,pivot*7+j) } }
            let w = a[i*7+i]
            for j in i..<7 { a[i*7+j] /= w }
            for k in 0..<6 where i != k {
                let factor = a[k*7+i]
                for j in i..<7 { a[7*k+j] -= factor*a[7*i+j] }
            }
        }
        return (0..<6).map { a[$0*7+6] }
    }
    private static func pose(_ shape:Contour,ref:Plane,size:CGSize) throws -> (StageFixture.Pose,Double) {
        let (a,b,c) = axes(try matrix(shape),ref,Double(size.width/size.height))
        let k = tan(ref.angle*Double.pi/360)
        let lens = V(k,k,1)
        let u = a*lens,v = b*lens
        let sum = simd_normalize(u+v),difference = simd_normalize(u-v)
        let right = simd_normalize(sum+difference),up = simd_normalize(sum-difference)
        let scale = 2/(simd_length(u)+simd_length(v))
        let initial = Pose(r:Matrix(columns:(right,up,simd_cross(right,up))),t:(c*lens)*scale)
        let pts = corners.map { V(($0.x-0.5)*ref.width,(0.5-$0.y)*ref.height,0) }
        let obs = shape.points.map { XY(($0.x-0.5)*size.width,($0.y-0.5)*size.height) }
        let measured = Measurement(points:pts,pixels:obs,focal:size.height/(2*k))
        let (fitted,e) = try measured.refine(initial)
        let floor = ref.placement == .floor
        let placement = floor ? Matrix(columns:(V(1,0,0),V(0,0,-1),V(0,1,0))) : matrix_identity_double3x3
        let origin = floor ? V(0,ref.offset,0) : V(0,0,ref.offset)
        let orientation = placement*fitted.r.transpose
        let position = origin-orientation*fitted.t
        let q = simd_quatd(orientation)
        var result = StageFixture.Pose()
        result.set(SIMD3<Float>(position),rotation:simd_quatf(vector:SIMD4<Float>(q.vector)))
        result.angle = ref.angle;result.focus = -fitted.t.z
        return (result,e)
    }

    public static func fit(_ plane:Plane,size:CGSize,replacing:UUID? = nil,
                           progress:@escaping @Sendable (Double)->Void = { _ in }) throws -> Report {
        guard size.width > 0,size.height > 0,(0.001...1e5).contains(plane.width),
              (0.001...1e5).contains(plane.height),(1...179).contains(plane.angle) else { throw invalid }
        var times = Set(plane.path.keys.map(\.seconds))
        if let track = plane.path.track { times.formUnion(track.points.map(\.seconds)) }
        if times.isEmpty { times.insert(0) }
        guard times.count <= 100000 else { throw StudioError("基準面のキーを 10 万点以内にしてください。") }
        var camera = StageFixture(.perspective,name:"平面からのカメラ")
        if let replacing { camera.id = replacing }
        camera.plane = plane;camera.smooth = false
        var total = 0.0,worst = -1.0,worstTime = 0.0
        for (i,t) in times.sorted().enumerated() {
            try Task.checkCancellation()
            var (key,squared) = try pose(plane.path.value(at:t),ref:plane,size:size)
            key.seconds = t
            if let last = camera.keys.last { key.unwrap(after:last) }
            camera.keys.append(key)
            if squared > worst { worst = squared;worstTime = t }
            total += squared
            if i.isMultiple(of:128) { progress(Double(i)/Double(times.count)) }
        }
        camera.pose = camera.keys[0]
        if times.count == 1 { camera.keys = [] }
        progress(1)
        return Report(camera:camera,rms:sqrt(total/(Double(times.count)*4)),worst:sqrt(worst/4),worstTime:worstTime,count:times.count)
    }
}
