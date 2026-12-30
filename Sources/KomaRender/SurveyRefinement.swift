import Foundation
import KomaCore
import simd

extension SurveyMath {
    static func pivot(_ ties:[Tie],tolerance:Double) -> Pose? {
        guard ties.count >= 4 else { return nil }
        var draw = Draw(),best = [Tie](),bestCost = Double.infinity
        func fit(_ s:[Tie])->M? {
            var m = M()
            for tie in s { m += outer(simd_normalize(tie.b),simd_normalize(tie.a)) }
            return proper(m)
        }
        for step in 0..<60 {
            let selection = step == 0 ? ties:draw.choose(3,from:ties)
            guard let next = fit(selection) else { continue }
            var keep = [Tie](),cost = 0.0
            for t in ties {
                let q = next*t.a
                if q.z<1e-6 { continue }
                let error = simd_distance(XY(q.x,q.y)/q.z,t.y)
                if error < tolerance*2.5 { keep.append(t);cost += error }
            }
            if keep.count>best.count || keep.count==best.count && cost < bestCost { best = keep;bestCost = cost }
            if best.count == ties.count { break }
        }
        guard best.count >= max(4,ties.count/3),let r = fit(best) else { return nil }
        return Pose(r:r,t:.zero)
    }

    /// One iteratively reweighted camera step. Points at or behind the focal
    /// plane cannot constrain a pose. Reduce the capture radius after seeding.
    static func localize(_ pose:Pose,world:[Int:V],row:[Sample],tolerance:Double,iterations:Int,
                         wide:Bool,pivot:Bool = false) -> Pose? {
        let pairs = row.compactMap { s -> (V,XY)? in world[s.id].map { ($0,s.point) } }
        let needed = pivot ? 4:6
        guard pairs.count >= needed else { return nil }
        var p = pose,lambda = 0.00005
        func measure(_ test:Pose,_ a:inout Normal,scale:Double,build:Bool) -> (Double,Int) {
            var cost = 0.0,inliers = 0
            let cutoff = scale*scale
            for (xyz,target) in pairs {
                let q = test.transform(xyz)
                guard q.z>0.00001 else { cost += cutoff;continue }
                let z = 1/q.z,u = q.x*z,v = q.y*z
                let dx = u-target.x,dy = v-target.y,r2 = dx*dx+dy*dy
                if r2 <= tolerance*tolerance*9 { inliers += 1 }
                let robust = cutoff/(cutoff+r2)
                cost += r2*robust
                if build && robust>1e-5 {
                    let h = V(z,0,-z*u),k = V(0,z,-z*v)
                    a.add(rotation:simd_cross(q,h),translation:pivot ? .zero:h,residual:dx,weight:robust*robust)
                    a.add(rotation:simd_cross(q,k),translation:pivot ? .zero:k,residual:dy,weight:robust*robust)
                }
            }
            return (cost,inliers)
        }
        var scratch = Normal()
        for i in 0..<iterations {
            let scale = max(tolerance*2,wide ? 0.1*pow(0.6,Double(i)):tolerance*3)
            var a = Normal()
            let (initial,_) = measure(p,&a,scale:scale,build:true)
            guard let delta = a.solution(lambda) else { break }
            if simd_length_squared(delta.angle)+simd_length_squared(delta.step)<1e-19 { break }
            let candidate = p.update(delta.angle,pivot ? .zero:delta.step)
            if measure(candidate,&scratch,scale:scale,build:false).0 < initial {
                p = candidate;lambda = max(1e-10,lambda/5)
            } else { lambda *= 8 }
        }
        let n = measure(p,&scratch,scale:tolerance,build:false).1
        return n >= max(needed,pairs.count/3) ? p:nil
    }
    struct View {
        var frame:Int
        var point:XY
    }
    static func pointUpdate(_ seed:V,views:[View],poses:[Pose?],limit:Double,tolerance:Double) -> V? {
        var a = M(),b = V.zero,n = 0
        for obs in views {
            guard let camera = poses[obs.frame] else { continue }
            let q = camera.transform(seed)
            if q.z <= 1e-5 { continue }
            let z = 1/q.z,u = q.x*z,v = q.y*z
            let err = XY(u,v)-obs.point
            let r2 = simd_length_squared(err)
            if r2 > limit*limit { continue }
            let wt = min(1,tolerance*tolerance/max(1e-20,r2))
            let j = camera.r.transpose*V(z,0,-u*z),k = camera.r.transpose*V(0,z,-v*z)
            a += (outer(j,j)+outer(k,k))*wt;b -= (j*err.x+k*err.y)*wt
            n += 1
        }
        guard n>=2 else { return nil }
        let delta = (a+M(diagonal:V(repeating:1e-12))).inverse*b
        guard simd_length(delta) <= 0.4*max(1e-4,simd_length(seed)) else { return nil }
        return seed+delta
    }

    static func refine(_ local:[Int:[View]],raw:[[Sample]],poses:inout [Pose?],world:inout [Int:V],
                       tolerance:Double,root:Int,iterations:Int,
                       check:() throws -> Void,progress:(Double)->Void) throws {
        var warm = world
        for round in 0..<iterations {
            try check()
            let gate = round == 0 ? 8.0:4.5
            var count = 0
            for (id,views) in local {
                count += 1
                if count%128 == 0 { try check() }
                guard var xyz = warm[id] else { continue }
                if let revised = pointUpdate(xyz,views:views,poses:poses,limit:gate*tolerance,tolerance:tolerance) { xyz = revised }
                else if round >= 2 { warm[id] = nil;continue }
                warm[id] = xyz
            }
            for i in raw.indices where i != root {
                if i%25 == 0 { try check() }
                guard let p = poses[i] else { continue }
                if let better = localize(p,world:warm,row:raw[i],tolerance:tolerance,iterations:3,wide:false) { poses[i] = better }
                else if round == iterations-1 { poses[i] = nil }
            }
            progress(Double(round+1)/Double(iterations))
        }
        world = warm
    }
}

