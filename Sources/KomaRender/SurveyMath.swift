import Foundation
import KomaCore
import Accelerate
import simd

/// Small dense systems for the shot solver. The normalized eight-point fit
/// uses an SVD of the design matrix itself, never of its normal equations.
enum SurveyMath {
    typealias V = SIMD3<Double>
    typealias XY = SIMD2<Double>
    typealias M = simd_double3x3
    private struct SVD {
        var data:[Double],u:[Double],vt:[Double],s:[Double]
        init?(_ rows:[Double],cols:Int,vectors:Bool) {
            let lines = rows.count/cols
            guard lines > 0,cols > 0,lines <= 4096,rows.count == lines*cols else { return nil }
            data = [Double](repeating:0,count:rows.count)
            for j in 0..<cols { for i in 0..<lines { data[j*lines+i] = rows[i*cols+j] } }
            var m = Int32(lines),n = Int32(cols),lda = m,ldu = vectors ? m:1,ldvt = n
            var jobu:Int8 = vectors ? 65:78,jobvt:Int8 = 65
            u = [Double](repeating:0,count:vectors ? lines*lines:1)
            vt = [Double](repeating:0,count:cols*cols)
            s = [Double](repeating:0,count:min(lines,cols))
            var scratch = [Double](repeating:0,count:512+max(lines,cols)*10)
            var length = Int32(scratch.count),info:Int32 = 0
            dgesvd_(&jobu,&jobvt,&m,&n,&data,&lda,&s,&u,&ldu,&vt,&ldvt,&scratch,&length,&info)
            if info != 0 { return nil }
        }
    }
    static func nullVector(_ a:[Double],columns:Int) -> [Double]? {
        guard let result = SVD(a,cols:columns,vectors:false),result.s.count >= columns-1,
              result.s[columns-2] > 1e-9*result.s[0] else { return nil }
        return (0..<columns).map { result.vt[$0*columns+columns-1] }
    }
    static func svd(_ m:M) -> (u:M,vt:M,s:V)? {
        let a = (0..<9).map { m[$0%3][$0/3] }
        guard let res = SVD(a,cols:3,vectors:true) else { return nil }
        func matrix(_ a:[Double])->M { M(columns:(V(a[0],a[1],a[2]),V(a[3],a[4],a[5]),V(a[6],a[7],a[8]))) }
        return (matrix(res.u),matrix(res.vt),V(res.s[0],res.s[1],res.s[2]))
    }
    static func proper(_ a:M) -> M? {
        guard var dec = svd(a) else { return nil }
        if simd_determinant(dec.u)*simd_determinant(dec.vt)<0 { dec.u.columns.2 *= -1 }
        return dec.u*dec.vt
    }
    static func outer(_ a:V,_ b:V) -> M { M(columns:(a*b.x,a*b.y,a*b.z)) }
    static func rotation(_ delta:V)->M {
        let angle = simd_length(delta)
        if angle < 1e-16 { return matrix_identity_double3x3 }
        return M(simd_quatd(angle:angle,axis:delta/angle))
    }
    struct Normal {
        var a = M(),cross = M(),c = M(),d = V(),e = V()
        mutating func add(rotation g:V,translation h:V,residual:Double,weight:Double) {
            a += outer(g,g)*weight;cross += outer(g,h)*weight;c += outer(h,h)*weight
            d -= g*(residual*weight);e -= h*(residual*weight)
        }
        /// Block Gaussian elimination, damping both the angular and the
        /// translational entries relative to their local information.
        func solution(_ lambda:Double)->(angle:V,step:V)? {
            func damp(_ m:M) -> M {
                let v = V(m.columns.0.x,m.columns.1.y,m.columns.2.z)
                return m+M(diagonal:(v+V(repeating:1e-10))*lambda)
            }
            let at = damp(a).inverse
            let bt = cross.transpose*at
            let step = (damp(c)-bt*cross).inverse*(e-bt*d)
            let rot = at*(d-cross*step)
            return simd_length_squared(step)+simd_length_squared(rot)<1e12 ? (rot,step):nil
        }
    }
    struct Pose:Sendable {
        /// Calibration space, +x to the right, +y downward, +z forward.
        var r = matrix_identity_double3x3
        var t = V.zero
        func transform(_ x:V)->V { r*x+t }
        var center:V { -(r.transpose*t) }
        func ray(_ point:XY)->V { simd_normalize(r.transpose*V(point.x,point.y,1)) }
        func project(_ x:V) -> XY? {
            let v = transform(x)
            return v.z>1e-8 ? XY(v.x/v.z,v.y/v.z):nil
        }
        func update(_ rotation:V,_ shift:V)->Self {
            let q = SurveyMath.rotation(rotation)
            return Self(r:q*r,t:q*t+shift)
        }
        func interpolated(_ next:Pose,_ f:Double)->Pose {
            let q = simd_slerp(simd_quatd(r),simd_quatd(next.r),f)
            let position = center+(next.center-center)*f
            return Pose(r:M(q),t:-(M(q)*position))
        }
    }
    static func intersect(_ p:Pose,_ x:XY,_ q:Pose,_ y:XY,minAngle:Double) -> V? {
        let a = p.ray(x),b = q.ray(y),delta = q.center-p.center
        let ab = simd_dot(a,b),det = 1-ab*ab
        guard det > minAngle*minAngle else { return nil }
        let ax = simd_dot(a,delta),bx = simd_dot(b,delta)
        let t = (ax-ab*bx)/det,u = (ab*ax-bx)/det
        guard min(t,u)>1e-6,max(t,u)<1e6 else { return nil }
        return 0.5*(p.center+a*t+q.center+b*u)
    }

    struct Sample:Sendable {
        var id:Int
        var point:XY
        var ray:V { V(point.x,point.y,1) }
    }
    struct Tie {
        let id:Int
        let a,b:V
        var x:XY { XY(a.x,a.y) }
        var y:XY { XY(b.x,b.y) }
    }
    static func pairs(_ a:[Sample],_ b:[Sample]) -> [Tie] {
        let ids = Dictionary(uniqueKeysWithValues:b.map { ($0.id,$0.ray) })
        return a.compactMap { s in ids[s.id].map { Tie(id:s.id,a:s.ray,b:$0) } }
    }
    /// Fixed seed makes outlier rejection repeatable for the same frames.
    struct Draw {
        var state:UInt64 = 0x1f35479b384d7
        mutating func choose(_ n:Int,from pool:[Tie]) -> [Tie] {
            guard pool.count > n else { return pool }
            var result = [Tie]()
            while result.count < n {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let pick = pool[Int(state>>32)%pool.count]
                if !result.contains(where:{ $0.id == pick.id }) { result.append(pick) }
            }
            return result
        }
    }
}

