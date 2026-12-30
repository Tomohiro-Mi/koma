import Foundation
import simd

extension SurveyMath {
    /// Normalize independently to prevent points clustered near the principal
    /// point from dominating the homogeneous least squares problem.
    private static func fundamental(_ row:[Tie]) -> M? {
        guard row.count >= 8 else { return nil }
        func normalize(_ rays:[V]) -> M {
            let mean = rays.reduce(V.zero,+)/Double(rays.count)
            let distance = rays.reduce(0.0) { $0+simd_distance(mean,$1) }
            let k = sqrt(2)*Double(rays.count)/max(1e-12,distance)
            return M(columns:(V(k,0,0),V(0,k,0),V(-k*mean.x,-k*mean.y,1)))
        }
        let src = normalize(row.map(\.a)),dst = normalize(row.map(\.b))
        var matrix = [Double]()
        matrix.reserveCapacity(9*row.count)
        for t in row {
            let a = src*t.a,b = dst*t.b
            for i in 0...2 {
                matrix.append(a.x*b[i]);matrix.append(a.y*b[i]);matrix.append(a.z*b[i])
            }
        }
        guard let m = nullVector(matrix,columns:9) else { return nil }
        let e = M(rows:[V(m[0],m[1],m[2]),V(m[3],m[4],m[5]),V(m[6],m[7],m[8])])
        let value = dst.transpose*e*src
        guard let d = svd(value),d.s.y > 0.02*d.s.x else { return nil }
        return d.u*M(diagonal:V(d.s.x,d.s.y,0))*d.vt
    }
    private static func cost(_ e:M,_ row:[Tie],threshold:Double) -> (Double,[Tie]) {
        let et = e.transpose,limit = threshold*threshold
        var quality = 0.0,matches = [Tie]()
        for t in row {
            let a = e*t.a,b = et*t.b
            let denom = a.x*a.x+a.y*a.y+b.x*b.x+b.y*b.y
            let err = simd_dot(t.b,a),squared = err*err/max(1e-20,denom)
            if squared < limit {
                quality += 1-squared/limit
                matches.append(t)
            }
        }
        return (quality,matches)
    }
    static func robustEssential(_ row:[Tie],tolerance:Double,draws:Int) -> (M,[Tie])? {
        guard row.count >= 8 else { return nil }
        var draw = Draw(),best = -1.0,mask = [Tie](),e:M?
        var target = draws
        for i in 0...draws {
            if i>target { break }
            let subset = i == 0 ? row:draw.choose(8,from:row)
            guard let m = fundamental(subset) else { continue }
            let (score,keep) = cost(m,row,threshold:tolerance)
            if score>best && keep.count >= 8 {
                mask = keep;best = score;e = m
                let fraction = Double(keep.count)/Double(row.count)
                let rec = log(0.001)/log(max(1e-12,1-pow(fraction,8)))
                if rec.isFinite && rec < Double(target) { target = max(24,Int(rec.rounded(.up))) }
            }
            if row.count == mask.count && score > Double(row.count)*0.999999 { break }
        }
        guard var bestE = e else { return nil }
        for scale in [1.7,1.25,1.0,1.0] {
            guard let m = fundamental(mask) else { break }
            let (_,keep) = cost(m,row,threshold:tolerance*scale)
            guard keep.count>=8 else { break }
            bestE = m;mask = keep
        }
        return (bestE,mask)
    }


    private static func refineDirection(_ seed:Pose,_ ties:[Tie],tolerance:Double) -> Pose {
        var pose = seed,lambda = 0.0001
        func measure(_ p:Pose,limit:Double,_ system:inout Normal,build:Bool) -> Double {
            var sum = 0.0
            for t in ties {
                let ray = p.r*t.a
                let l = simd_cross(p.t,ray),k = simd_cross(t.b,p.t)
                let other = p.r.transpose*k
                let scale = 1/sqrt(max(1e-18,l.x*l.x+l.y*l.y+other.x*other.x+other.y*other.y))
                let r = simd_dot(l,t.b)*scale
                let w = limit/max(limit,abs(r))
                if build {
                    system.add(rotation:simd_cross(ray,k)*scale,translation:simd_cross(ray,t.b)*scale,
                               residual:r,weight:w)
                }
                sum += abs(r)<limit ? r*r:limit*(2*abs(r)-limit)
            }
            return sum
        }
        for step in 0..<24 {
            let tol = tolerance*(step < 6 ? 4:1)
            var normal = Normal()
            let a = measure(pose,limit:tol,&normal,build:true)
            guard let (w,d) = normal.solution(lambda) else { break }
            if simd_length_squared(w)+simd_length_squared(d)<1e-20 { break }
            let next = Pose(r:rotation(w)*pose.r,t:simd_normalize(pose.t+d))
            if measure(next,limit:tol,&normal,build:false) < a {
                pose = next;lambda = max(1e-10,lambda/3)
            } else { lambda *= 8 }
        }
        return pose
    }
    struct Seed {
        var pose:Pose
        var points:[Int:V]
        var angle:Double
        var error:Double
    }
    static func seed(_ row:[Tie],tolerance:Double,draws:Int = 440) -> Seed? {
        guard let (e,keep) = robustEssential(row,tolerance:tolerance,draws:draws),
              keep.count >= max(8,row.count/3),var d = svd(e) else { return nil }
        if d.u.determinant<0 { d.u.columns.2 *= -1 }
        if d.vt.determinant<0 { d.vt = -1*d.vt }
        let w = M(columns:(V(0,1,0),V(-1,0,0),V(0,0,1)))
        var best:Seed?
        for m in [w,w.transpose] {
            let r = d.u*m*d.vt
            let initial = Pose(r:r,t:d.u.columns.2)
            let refined = refineDirection(initial,keep,tolerance:tolerance)
            for sign in [1.0,-1.0] {
                let q = Pose(r:refined.r,t:refined.t*sign)
                var world = [Int:V](),angles = [Double](),error = 0.0
                for t in keep {
                    guard let v = intersect(Pose(),t.x,q,t.y,minAngle:0.0018),
                          let a = Pose().project(v),let b = q.project(v) else { continue }
                    let err = simd_distance_squared(a,t.x)+simd_distance_squared(b,t.y)
                    if err > tolerance*tolerance*7 { continue }
                    world[t.id] = v;error += err
                    let ray = simd_normalize(t.a)
                    angles.append(acos(simd_dot(ray,q.ray(t.y)).clamped(to:-1...1)))
                }
                guard world.count >= max(8,keep.count/2) else { continue }
                angles.sort()
                let angle = angles[angles.count/2]
                let score = sqrt(error/Double(2*world.count))
                if let best,best.points.count > world.count || (best.points.count == world.count && best.error <= score) { continue }
                best = Seed(pose:q,points:world,angle:angle,error:score)
            }
        }
        return best
    }
}

