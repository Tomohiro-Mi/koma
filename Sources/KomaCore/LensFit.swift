import Foundation
import simd

public extension LensProfile {
    struct Guide:Identifiable,Equatable,Sendable {
        public var points:[SIMD2<Double>]
        public var id = UUID()
        public init(_ points:[SIMD2<Double>] = []) { self.points = points }
    }
    struct Estimate:Sendable {
        public var profile:LensProfile
        public var original,corrected:Double
        public var samples:Int
        public var residuals:[Double]
    }

    /// Plumb-line calibration. The guide need not have known world dimensions.
    /// At every iteration solve the orthogonal regression for each straight
    /// edge again and penalize the signed normal displacement, in pixels.
    func fit(_ guides:[Guide],time:Double,size:CGSize,order:Int = 1,tangential:Bool = false,
             recenter:Bool = false,record:Bool = false) throws -> Estimate {
        let rows = guides.map(\.points).filter { $0.count>=3 }
        let n = order.clamped(to:1...3),dims = n+(tangential ? 2:0)+(recenter ? 2:0)
        let total = rows.reduce(0) { $0+$1.count }
        guard size.width>0,size.height>0,total<=30000,rows.count>=max(1,dims-1),total-2*rows.count>=dims,
              rows.joined().allSatisfy({ abs($0.x)<=2 && abs($0.y)<=2 }) else {
            throw StudioError("同じ直線の両端と途中に 3 点以上置きます。係数を増やすときは別の直線も追加してください。")
        }
        let base = model(at:time,size:size)
        let unit = SIMD2<Double>(size.width,size.height)
        var params = Array([base.k1,base.k2,base.k3].prefix(n))
        if tangential { params.append(contentsOf:[base.p1,base.p2]) }
        if recenter { params.append(contentsOf:[base.center.x,base.center.y]) }
        func unpack(_ p:[Double])->Model {
            var m = base
            m.k1 = p[0];m.k2 = n>1 ? p[1]:0;m.k3 = n>2 ? p[2]:0
            if tangential { m.p1 = p[n];m.p2 = p[n+1] }
            if recenter { m.center = SIMD2(p[dims-2],p[dims-1]) }
            return m
        }
        func evaluate(_ model:Model?) -> [Double]? {
            var result = [Double]()
            result.reserveCapacity(total)
            for line in rows {
                var points = [SIMD2<Double>]()
                var mean = SIMD2<Double>.zero
                for pt in line {
                    let r:SIMD2<Double>
                    if let model {
                        guard let q = model.unwarp(pt) else { return nil }
                        r = q*unit
                    } else { r = pt*unit }
                    points.append(r);mean += r
                }
                mean /= Double(points.count)
                var xx = 0.0,xy = 0.0,yy = 0.0
                for q in points {
                    let d = q-mean
                    xx += d.x*d.x;xy += d.x*d.y;yy += d.y*d.y
                }
                if xx+yy<1e-6 { return nil }
                let angle = 0.5*atan2(2*xy,xx-yy)
                var axis = SIMD2(cos(angle),sin(angle))
                if simd_dot(axis,(line.last!-line.first!)*unit)<0 { axis = -axis }
                for q in points {
                    let d = q-mean
                    result.append(d.y*axis.x-d.x*axis.y)
                }
            }
            return result
        }
        func rms(_ v:[Double])->Double { sqrt(v.reduce(0.0) { $0+$1*$1 }/Double(max(1,v.count))) }
        let error = StudioError("補正量を求められません。画面の端に近い長い直線を選び、現在の係数と焦点距離を確認してください。")
        guard let raw = evaluate(nil),var values = evaluate(unpack(params)) else { throw error }
        let huber = max(0.5,min(size.width,size.height)*0.0018)
        func energy(_ x:[Double])->Double {
            x.reduce(0.0) { sum,v in sum+(abs(v)<huber ? v*v:2*huber*abs(v)-huber*huber) }
        }
        var best = energy(values),lambda = 0.001
        for iteration in 0..<50 {
            try Task.checkCancellation()
            var columns = [[Double]]()
            for j in 0..<dims {
                var next = params;next[j] += 1e-6
                guard let v = evaluate(unpack(next)) else { throw error }
                columns.append(zip(v,values).map { ($0-$1)*1e6 })
            }
            var matrix = Array(repeating:[Double](repeating:0,count:dims+1),count:dims)
            for i in values.indices {
                let w = min(1,huber/max(1e-10,abs(values[i])))
                for j in 0..<dims {
                    let k = w*columns[j][i]
                    for l in 0..<dims { matrix[j][l] += k*columns[l][i] }
                    matrix[j][dims] -= k*values[i]
                }
            }
            if iteration == 0 && matrix[0][0] < 0.01 { throw error }
            for j in 0..<dims { matrix[j][j] += lambda*max(matrix[j][j],1) }
            for j in 0..<dims {
                let pivot = matrix[j][j]
                if abs(pivot)<1e-18 { throw error }
                for k in j...dims { matrix[j][k] /= pivot }
                for r in 0..<dims where r != j {
                    let k = matrix[r][j]
                    for l in j...dims { matrix[r][l] -= k*matrix[j][l] }
                }
            }
            var next = params
            for i in 0..<dims {
                let limit:ClosedRange<Double> = i<n ? -3...3:(recenter && i>=dims-2 ? 0.18...0.82:-0.35...0.35)
                next[i] = (params[i]+matrix[i][dims]).clamped(to:limit)
            }
            if let trial = evaluate(unpack(next)),energy(trial) < best {
                let gain = best-energy(trial)
                values = trial;params = next;best = energy(trial)
                lambda = max(1e-10,lambda*0.35)
                if gain<1e-12 || best<1e-16 { break }
            } else {
                lambda *= 6
                if lambda>1e12 { break }
            }
        }
        let m = unpack(params)
        var q = self;q.reversed = false;q.enabled = true
        func update(_ k:WritableKeyPath<Self,ScalarCurve>,_ value:Double) {
            if record || !q[keyPath:k].keys.isEmpty { q[keyPath:k].set(time,value) }
            else { q[keyPath:k].value = value }
        }
        update(\.k1,m.k1);update(\.k2,m.k2);update(\.k3,m.k3)
        if tangential { update(\.p1,m.p1);update(\.p2,m.p2) }
        if recenter { update(\.centerX,m.center.x);update(\.centerY,m.center.y) }
        try q.validate()
        var start = 0,residuals = [Double]()
        for r in rows {
            let end = start+r.count
            residuals.append(rms(Array(values[start..<end])))
            start = end
        }
        return Estimate(profile:q,original:rms(raw),corrected:rms(values),samples:total,residuals:residuals)
    }
}
