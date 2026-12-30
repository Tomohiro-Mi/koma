import CoreImage
import KomaCore
import simd

/// Fit a plane in normalized top-left coordinates. An outlier-resistant seed
/// is followed by a least-squares fit over the agreeing feature tracks.
struct PlanarSolve {
    typealias XY = SIMD2<Double>
    struct Pair { let a,b:XY }
    struct Fit {
        let transform:simd_double3x3
        let inliers:Int
        let error:Double
        func point(_ p:XY) -> XY? { project(transform,p) }
    }
    static func project(_ h:simd_double3x3,_ p:XY) -> XY? {
        let q = h*SIMD3(p.x,p.y,1)
        guard abs(q.z) > 0.00000001 else { return nil }
        let v = XY(q.x,q.y)/q.z
        return abs(v.x) <= 12 && abs(v.y) <= 12 ? v : nil
    }

    static func least(_ pairs:[Pair]) -> simd_double3x3? {
        // h[2,2] = 1. Recenter to improve conditioning for narrow screen inserts.
        let k = XY(repeating:0.5)
        var g = [Double](repeating:0,count:72)
        func add(_ row:[Double]) {
            for i in 0..<8 where row[i] != 0 {
                for j in i..<9 { g[i*9+j] += row[i]*row[j] }
            }
        }
        for p in pairs {
            let a = p.a-k,b = p.b-k
            add([a.x,a.y,1,0,0,0,-b.x*a.x,-b.x*a.y,b.x])
            add([0,0,0,a.x,a.y,1,-b.y*a.x,-b.y*a.y,b.y])
        }
        for i in 0..<8 { for j in 0..<i { g[i*9+j] = g[j*9+i] } }
        for i in 0..<8 {
            var pivot = i
            for j in i..<8 where abs(g[j*9+i]) > abs(g[pivot*9+i]) { pivot = j }
            if abs(g[pivot*9+i]) < 1e-11 { return nil }
            if pivot != i { for k in i..<9 { g.swapAt(i*9+k,pivot*9+k) } }
            let v = g[i*9+i]
            for j in i..<9 { g[i*9+j] /= v }
            for n in 0..<8 where n != i {
                let factor = g[n*9+i]
                for j in i..<9 { g[n*9+j] -= factor*g[i*9+j] }
            }
        }
        let m = simd_double3x3(rows:[SIMD3(g[8],g[17],g[26]),SIMD3(g[35],g[44],g[53]),SIMD3(g[62],g[71],1)])
        var offset = matrix_identity_double3x3
        offset.columns.2 = SIMD3(0.5,0.5,1)
        return offset*m*offset.inverse
    }

    static func solve(_ pairs:[Pair],size:XY,tolerance:Double = 2) -> Fit? {
        guard pairs.count >= 6, pairs.count < 10000 else { return nil }
        var seed = UInt32(pairs.count)+3701
        func nextIndex() -> Int {
            seed = seed &* 1664525 &+ 1013904223
            return Int(seed >> 8)%pairs.count
        }
        func verify(_ h:simd_double3x3) -> ([Pair],Double) {
            var chosen = [Pair](),total = 0.0
            for pair in pairs {
                guard let p = project(h,pair.a) else { continue }
                let error = simd_length((p-pair.b)*size)
                if error <= tolerance { chosen.append(pair);total += error }
            }
            return (chosen,total)
        }
        var best = [Pair](), residual = Double.infinity
        for iteration in 0..<88 {
            var sample = [Pair]()
            if iteration == 0 { sample = pairs }
            else {
                var selected = Set<Int>()
                while sample.count < 4 {
                    let i = nextIndex()
                    if selected.insert(i).inserted { sample.append(pairs[i]) }
                }
            }
            guard let guess = least(sample) else { continue }
            let (accepted,cost) = verify(guess)
            if accepted.count > best.count || (accepted.count == best.count && cost < residual) {
                residual = cost;best = accepted
            }
            if best.count == pairs.count { break }
        }
        guard best.count >= max(6,pairs.count/3),let h = least(best) else { return nil }
        let (checked,_) = verify(h)
        guard let refit = least(checked),checked.count >= 6 else { return nil }
        let (visible,error) = verify(refit)
        guard visible.count >= 6 else { return nil }
        // A camera pan need not introduce perspective jitter. If the robust fit
        // gains less than a quarter pixel, prefer the simpler translation.
        let moves = visible.map { ($0.b-$0.a)*size }
        func median(_ values:[Double]) -> Double {
            let sorted = values.sorted(), n = values.count
            let m = (sorted[(n-1)/2]+sorted[n/2])*0.5
            return abs(m-m.rounded()) < 0.08 ? m.rounded() : m
        }
        let shift = XY(median(moves.map(\.x)),median(moves.map(\.y)))/size
        var pan = matrix_identity_double3x3
        pan.columns.2 = SIMD3(shift.x,shift.y,1)
        let (same,panError) = verify(pan)
        if same.count >= max(6,visible.count*9/10),panError/Double(same.count) <= min(0.79,error/Double(visible.count)+0.22) {
            return Fit(transform:pan,inliers:same.count,error:panError/Double(same.count))
        }
        return Fit(transform:refit,inliers:visible.count,error:error/Double(visible.count))
    }
}

