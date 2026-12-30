import Foundation

// MARK: - コマどうしの動き

/// 前のコマからの画面全体の動き。長さは画面の幅を 1、向きは右と下を正とする。
public struct FrameMotion: Codable, Equatable, Sendable {
    public var dx = 0.0
    public var dy = 0.0
    /// 時計回りの角度（ラジアン）
    public var rotation = 0.0
    /// 拡大率の対数
    public var zoom = 0.0
    public init(dx: Double = 0, dy: Double = 0, rotation: Double = 0, zoom: Double = 0) { self.dx = dx; self.dy = dy; self.rotation = rotation; self.zoom = zoom }

    static func + (a: Self, b: Self) -> Self { .init(dx: a.dx + b.dx, dy: a.dy + b.dy, rotation: a.rotation + b.rotation, zoom: a.zoom + b.zoom) }
    static func - (a: Self, b: Self) -> Self { .init(dx: a.dx - b.dx, dy: a.dy - b.dy, rotation: a.rotation - b.rotation, zoom: a.zoom - b.zoom) }
    static func * (a: Self, k: Double) -> Self { .init(dx: a.dx * k, dy: a.dy * k, rotation: a.rotation * k, zoom: a.zoom * k) }
}

/// 明るさだけの絵を順に受け取り、画面全体の動きを求める。
/// 画面に散らした目印を追いかけ（ピラミッド型の Lucas–Kanade 法）、多数派の動きをカメラの動きとみなす。
/// 空や海のように目印の少ない絵では、画面全体を重ね合わせて求める。
public final class MotionTracker {
    public let width: Int, height: Int
    private struct Level { let w: Int, h: Int; var p: [Float] }
    private var previous: [Level]?
    private var random = SeededRandom(7)
    private static let radius = 4

    public init(width: Int, height: Int) { self.width = width; self.height = height }

    /// 直前に渡したコマからの動き。最初の1コマでは動きなしを返す。
    public func add(_ luma: UnsafePointer<UInt8>, rowBytes: Int) -> FrameMotion {
        let levels = pyramid(luma, rowBytes)
        defer { previous = levels }
        guard let previous else { return FrameMotion() }
        return estimate(previous, levels)
    }

    private func pyramid(_ luma: UnsafePointer<UInt8>, _ rowBytes: Int) -> [Level] {
        var base = [Float](repeating: 0, count: width * height)
        base.withUnsafeMutableBufferPointer { o in
            for y in 0..<height { let r = luma + y * rowBytes; for x in 0..<width { o[y * width + x] = Float(r[x]) } }
        }
        var out = [Level(w: width, h: height, p: base)]
        while out.count < 5, min(out.last!.w, out.last!.h) >= 40 {
            let a = out.last!, w = a.w / 2, h = a.h / 2
            var p = [Float](repeating: 0, count: w * h)
            a.p.withUnsafeBufferPointer { i in p.withUnsafeMutableBufferPointer { o in
                for y in 0..<h { for x in 0..<w { let k = 2 * y * a.w + 2 * x; o[y * w + x] = (i[k] + i[k + 1] + i[k + a.w] + i[k + a.w + 1]) * 0.25 } }
            } }
            out.append(Level(w: w, h: h, p: p))
        }
        return out
    }

    /// 縦横に区切ったます目ごとに、いちばん追いかけやすい角を選ぶ
    private func corners(_ l: Level) -> [(Float, Float)] {
        let columns = l.w >= l.h ? 16 : 10, rows = l.w >= l.h ? 10 : 16, edge = Self.radius + 4
        var out: [(Float, Float)] = []
        l.p.withUnsafeBufferPointer { p in
            for r in 0..<rows { for c in 0..<columns {
                let x0 = max(edge, c * l.w / columns), x1 = min(l.w - edge, (c + 1) * l.w / columns)
                let y0 = max(edge, r * l.h / rows), y1 = min(l.h - edge, (r + 1) * l.h / rows)
                var best: Float = 60, at: (Float, Float)?
                for y in stride(from: y0, to: y1, by: 4) { for x in stride(from: x0, to: x1, by: 4) {
                    var a: Float = 0, b: Float = 0, d: Float = 0
                    for v in stride(from: -4, through: 4, by: 2) { for u in stride(from: -4, through: 4, by: 2) {
                        let k = (y + v) * l.w + x + u
                        let gx = (p[k + 1] - p[k - 1]) * 0.5, gy = (p[k + l.w] - p[k - l.w]) * 0.5
                        a += gx * gx; b += gx * gy; d += gy * gy
                    } }
                    let small = (a + d) * 0.5 - (((a - d) * 0.5) * ((a - d) * 0.5) + b * b).squareRoot()
                    if small > best { best = small; at = (Float(x), Float(y)) }
                } }
                if let at { out.append(at) }
            } }
        }
        return out
    }

    @inline(__always) private static func sample(_ p: UnsafeBufferPointer<Float>, _ w: Int, _ x: Float, _ y: Float) -> Float {
        let i = Int(x), j = Int(y), u = x - Float(i), v = y - Float(j), k = j * w + i
        return (p[k] * (1 - u) + p[k + 1] * u) * (1 - v) + (p[k + w] * (1 - u) + p[k + w + 1] * u) * v
    }

    private func track(_ a: [Level], _ b: [Level], _ x: Float, _ y: Float, maxLevel:Int = 4,
                       guess:SIMD2<Float> = .zero, cutoff:Float = 14) -> (Float, Float)? {
        let r = Self.radius, n = (2 * r + 1) * (2 * r + 1)
        var gx = [Float](repeating: 0, count: n), gy = gx, base = gx
        let top = min(maxLevel,a.count-1)
        var fx = guess.x/Float(2 << top),fy = guess.y/Float(2 << top)
        for l in stride(from:top, through: 0, by: -1) {
            let w = a[l].w, h = a[l].h, s = 1 / Float(1 << l)
            // 画素の中心どうしを合わせる
            let px = (x + 0.5) * s - 0.5, py = (y + 0.5) * s - 0.5
            fx *= 2; fy *= 2
            let m = Float(r) + 1.01
            guard px >= m, py >= m, px < Float(w - 1) - m, py < Float(h - 1) - m else { if l == 0 { return nil }; continue }
            var h11: Float = 0, h12: Float = 0, h22: Float = 0
            a[l].p.withUnsafeBufferPointer { p in
                var k = 0
                for v in -r...r { for u in -r...r {
                    let sx = px + Float(u), sy = py + Float(v)
                    base[k] = Self.sample(p, w, sx, sy)
                    let ix = (Self.sample(p, w, sx + 1, sy) - Self.sample(p, w, sx - 1, sy)) * 0.5, iy = (Self.sample(p, w, sx, sy + 1) - Self.sample(p, w, sx, sy - 1)) * 0.5
                    gx[k] = ix; gy[k] = iy; h11 += ix * ix; h12 += ix * iy; h22 += iy * iy
                    k += 1
                } }
            }
            let det = h11 * h22 - h12 * h12
            guard det > 1 else { if l == 0 { return nil }; continue }
            var error: Float = 0, isInside = true
            b[l].p.withUnsafeBufferPointer { q in
                for _ in 0..<12 {
                    let cx = px + fx, cy = py + fy, e = Float(r) + 0.01
                    guard cx >= e, cy >= e, cx < Float(w - 1) - e, cy < Float(h - 1) - e else { isInside = false; return }
                    var b1: Float = 0, b2: Float = 0, k = 0
                    error = 0
                    for v in -r...r { for u in -r...r {
                        let d = base[k] - Self.sample(q, w, cx + Float(u), cy + Float(v))
                        b1 += d * gx[k]; b2 += d * gy[k]; error += abs(d); k += 1
                    } }
                    let ux = (h22 * b1 - h12 * b2) / det, uy = (h11 * b2 - h12 * b1) / det
                    fx += ux; fy += uy
                    if ux * ux + uy * uy < 0.0004 { break }
                }
            }
            if !fx.isFinite || !fy.isFinite { return nil }
            if l == 0, !isInside || error / Float(n) > cutoff { return nil }
        }
        return (fx, fy)
    }

    private struct Pair { let x, y, u, v: Double }

    private func estimate(_ a: [Level], _ b: [Level]) -> FrameMotion {
        let cx = Double(width) / 2 - 0.5, cy = Double(height) / 2 - 0.5
        let pairs = corners(a[0]).compactMap { p in track(a, b, p.0, p.1).map { Pair(x: Double(p.0) - cx, y: Double(p.1) - cy, u: Double(p.0 + $0.0) - cx, v: Double(p.1 + $0.1) - cy) } }
        guard pairs.count >= 12 else { return align(a, b) }
        /// u = a x − b y + tx、v = b x + a y + ty
        typealias Fit = (a: Double, b: Double, tx: Double, ty: Double)
        func solve(_ s: [Pair]) -> Fit? {
            let n = Double(s.count)
            let mx = s.reduce(0) { $0 + $1.x } / n, my = s.reduce(0) { $0 + $1.y } / n, mu = s.reduce(0) { $0 + $1.u } / n, mv = s.reduce(0) { $0 + $1.v } / n
            var d = 0.0, p = 0.0, q = 0.0
            for i in s { let x = i.x - mx, y = i.y - my, u = i.u - mu, v = i.v - mv; d += x * x + y * y; p += x * u + y * v; q += x * v - y * u }
            guard d > 1 else { return nil }
            let a = p / d, b = q / d
            return (a, b, mu - a * mx + b * my, mv - b * mx - a * my)
        }
        func inliers(_ f: Fit, _ limit: Double) -> [Pair] {
            pairs.filter { let x = f.a * $0.x - f.b * $0.y + f.tx - $0.u, y = f.b * $0.x + f.a * $0.y + f.ty - $0.v; return x * x + y * y < limit * limit }
        }
        var best: [Pair] = []
        for _ in 0..<80 {
            let i = Int(random.next() % UInt64(pairs.count)), j = Int(random.next() % UInt64(pairs.count))
            guard i != j, hypot(pairs[i].x - pairs[j].x, pairs[i].y - pairs[j].y) > Double(width) * 0.12, let f = solve([pairs[i], pairs[j]]), abs(f.a - 1) < 0.3, abs(f.b) < 0.3 else { continue }
            let s = inliers(f, 0.8)
            if s.count > best.count { best = s }
        }
        for _ in 0..<3 { if best.count >= 3, let f = solve(best) { best = inliers(f, 0.8) } }
        guard best.count >= max(6, pairs.count / 4), let f = solve(best) else { return align(a, b) }
        let w = Double(width)
        return FrameMotion(dx: f.tx / w, dy: f.ty / w, rotation: atan2(f.b, f.a), zoom: log(hypot(f.a, f.b)))
    }
}

extension MotionTracker {
    /// 画面全体の明るさの差がいちばん小さくなる重ね方を、粗い絵から順に求める。
    /// 差の大きい所（動く物）は軽く見る。手がかりのない向きには動かさない。
    private func align(_ a: [Level], _ b: [Level]) -> FrameMotion {
        // 拡大と回転（座標は幅を 1 とする）、横と縦のずれ、全体の明るさの差
        var p = [0.0, 0.0, 0.0, 0.0, 0.0]
        var first = 0.0, last = 0.0
        for l in stride(from: a.count - 1, through: min(1, a.count - 1), by: -1) {
            let w = a[l].w, h = a[l].h, s = Double(w), cx = s / 2 - 0.5, cy = Double(h) / 2 - 0.5
            let margin = max(2, w / 20), skip = l == 1 ? 2 : 1
            a[l].p.withUnsafeBufferPointer { i0 in b[l].p.withUnsafeBufferPointer { i1 in
                var spread = 6.0
                for round in 0..<(l == 1 ? 8 : 12) {
                    var H = [Double](repeating: 0, count: 25), g = [Double](repeating: 0, count: 5)
                    var total = 0.0, still = 0.0, count = 0.0, small = 0.0
                    for y in stride(from: margin, to: h - margin, by: skip) { for x in stride(from: margin, to: w - margin, by: skip) {
                        let u = (Double(x) - cx) / s, v = (Double(y) - cy) / s
                        let tx = Double(x) + (p[0] * u - p[1] * v + p[2]) * s, ty = Double(y) + (p[1] * u + p[0] * v + p[3]) * s
                        guard tx >= 0, ty >= 0, tx < Double(w - 1), ty < Double(h - 1) else { continue }
                        let k = y * w + x, base = Double(i0[k])
                        let r = Double(Self.sample(i1, w, Float(tx), Float(ty))) - base - p[4]
                        let gx = Double(i0[k + 1] - i0[k - 1]) * 0.5 * s, gy = Double(i0[k + w] - i0[k - w]) * 0.5 * s
                        let q = r / (4.7 * spread), m = abs(q) < 1 ? (1 - q * q) * (1 - q * q) : 0
                        total += abs(r); still += abs(Double(i1[k]) - base); small += min(abs(r), 3 * spread); count += 1
                        let j = (gx * u + gy * v, gy * u - gx * v, gx, gy, -1.0)
                        withUnsafeBytes(of: j) { raw in
                            let j = raw.bindMemory(to: Double.self)
                            for c in 0..<5 { g[c] += m * j[c] * r; for d in c..<5 { H[c * 5 + d] += m * j[c] * j[d] } }
                        }
                    } }
                    guard count > 50 else { return }
                    spread = max(0.8, small / count * 1.4)
                    if l == a.count - 1, round == 0 { first = still / count }
                    if l == 1 || a.count == 1 { last = total / count; if round == 0 { first = still / count } }
                    for c in 0..<5 { for d in 0..<c { H[c * 5 + d] = H[d * 5 + c] } }
                    // 画素の値のざらつき程度の手がかりしかない向きは動かさない
                    let hold = count * s * s * 0.02
                    for c in 0..<4 { H[c * 5 + c] += hold * (c < 2 ? 0.1 : 1) }
                    guard let d = Self.solve(H, g) else { return }
                    for c in 0..<5 { p[c] -= d[c] }
                    if (abs(d[0]) + abs(d[1]) + abs(d[2]) + abs(d[3])) * s < 0.004 { break }
                }
            } }
        }
        guard last < first * 0.97, abs(p[0]) < 0.3, abs(p[1]) < 0.3, abs(p[2]) < 0.4, abs(p[3]) < 0.4 else { return FrameMotion() }
        return FrameMotion(dx: p[2], dy: p[3], rotation: atan2(p[1], 1 + p[0]), zoom: log(hypot(1 + p[0], p[1])))
    }

    /// 5元の連立方程式を掃き出し法で解く
    private static func solve(_ H: [Double], _ g: [Double]) -> [Double]? {
        var m = H, v = g
        for c in 0..<5 {
            guard let r = (c..<5).max(by: { abs(m[$0 * 5 + c]) < abs(m[$1 * 5 + c]) }), abs(m[r * 5 + c]) > 1e-9 else { return nil }
            if r != c { for d in 0..<5 { m.swapAt(r * 5 + d, c * 5 + d) }; v.swapAt(r, c) }
            for r in 0..<5 where r != c {
                let f = m[r * 5 + c] / m[c * 5 + c]
                for d in c..<5 { m[r * 5 + d] -= f * m[c * 5 + d] }
                v[r] -= f * v[c]
            }
        }
        return (0..<5).map { v[$0] / m[$0 * 6] }
    }
}

// MARK: - 手ぶれのならし方

/// 1コマごとの直し方と、端が見えないようにする拡大率
public struct StabilizerPlan: Sendable {
    /// 素材の時刻（秒、昇順）
    public let times: [Double]
    public let corrections: [FrameMotion]
    public let zoom: Double

    /// aspect は高さ ÷ 幅
    public init(times: [Double], motions: [FrameMotion], aspect: Double, strength: Double) {
        self.times = times
        let n = min(times.count, motions.count), k = strength.clamped(to: 0...1)
        guard n > 2, k > 0.001 else { corrections = Array(repeating: FrameMotion(), count: times.count); zoom = 1; return }
        // カメラの通り道
        var path: [FrameMotion] = [], at = FrameMotion()
        for i in 0..<n { if i > 0 { at = at + motions[i] }; path.append(at) }
        let step = max(0.001, (times[n - 1] - times[0]) / Double(n - 1))
        let smooth = Self.blurred(path, sigma: (0.12 + 1.15 * pow(k, 1.4)) / step)
        let limit = 1.05 + 0.2 * k
        let raw = zip(smooth, path).map { $0 - $1 }
        // 大きく動いたところだけ、拡大しすぎない程度まで補正を弱める
        let ease = raw.map { c -> Double in
            if Self.need(c, aspect) <= limit { return 1 }
            var lo = 0.0, hi = 1.0
            for _ in 0..<14 { let m = (lo + hi) / 2; if Self.need(c * m, aspect) <= limit { lo = m } else { hi = m } }
            return lo
        }
        let reach = max(1, Int(0.45 / step))
        let low = Self.minimum(ease, reach)
        let weights = (-reach...reach).map { exp(-pow(Double($0) / (Double(reach) * 0.45), 2) / 2) }, sum = weights.reduce(0, +)
        let fixed = raw.indices.map { i -> FrameMotion in
            var g = 0.0
            for (j, w) in weights.enumerated() { g += w * low[(i + j - reach).clamped(to: 0...(n - 1))] }
            return raw[i] * min(ease[i], g / sum)
        }
        corrections = fixed + Array(repeating: FrameMotion(), count: times.count - n)
        zoom = min(limit, fixed.map { Self.need($0, aspect) }.max() ?? 1) + 0.002
    }

    /// 映っているコマの時刻に対する直し方。コマの間を作っているときは steps で刻みを渡す。
    /// 後ろ向きに進む絵では、刻みを後のコマの側から数える。
    public func correction(at t: Double, steps: Int = 1, isBackwards: Bool = false) -> FrameMotion {
        guard let last = times.indices.last else { return FrameMotion() }
        let i = index(t)
        guard steps > 1, i < last, t > times[i] else { return corrections[i] }
        let at = (t - times[i]) / max(1e-6, times[i + 1] - times[i]) * Double(steps)
        let u = min(1, at.rounded(isBackwards ? .up : .down) / Double(steps))
        return corrections[i] * (1 - u) + corrections[i + 1] * u
    }
    /// t の時点で映っているコマ
    func index(_ t: Double) -> Int {
        var lo = 0, hi = times.count
        while lo < hi { let m = (lo + hi) / 2; if times[m] <= t { lo = m + 1 } else { hi = m } }
        return max(0, lo - 1)
    }

    /// 端は点対称に折り返し、パンの途中で始まる・終わる動きを保つ
    private static func blurred(_ p: [FrameMotion], sigma: Double) -> [FrameMotion] {
        let n = p.count, reach = max(1, Int((sigma * 2.6).rounded(.up)))
        let w = (0...reach).map { exp(-pow(Double($0) / sigma, 2) / 2) }, sum = w[0] + 2 * w.dropFirst().reduce(0, +)
        func at(_ i: Int) -> FrameMotion {
            if i < 0 { let j = min(n - 1, -i); return p[0] * 2 - p[j] }
            if i >= n { let j = max(0, 2 * (n - 1) - i); return p[n - 1] * 2 - p[j] }
            return p[i]
        }
        return p.indices.map { i in
            var s = p[i] * w[0]
            for j in 1...reach { s = s + (at(i - j) + at(i + j)) * w[j] }
            return s * (1 / sum)
        }
    }

    private static func minimum(_ v: [Double], _ r: Int) -> [Double] {
        v.indices.map { i in v[max(0, i - r)...min(v.count - 1, i + r)].min()! }
    }

    /// この直し方で端が見えなくなる、いちばん小さい拡大率
    static func need(_ c: FrameMotion, _ aspect: Double) -> Double {
        let e = exp(-c.zoom), cs = cos(c.rotation), sn = sin(c.rotation)
        func back(_ x: Double, _ y: Double) -> (Double, Double) { ((cs * x + sn * y) * e, (cs * y - sn * x) * e) }
        let d = back(c.dx, c.dy)
        var u = 1.0
        for (x, y) in [(0.5, 0.5), (-0.5, 0.5), (0.5, -0.5), (-0.5, -0.5)] {
            let a = back(x, y * aspect)
            for (p, q, half) in [(a.0, d.0, 0.5), (a.1, d.1, 0.5 * aspect)] where abs(p) > 1e-9 { u = min(u, ((p > 0 ? half : -half) + q) / p) }
        }
        return u > 0.05 ? 1 / u : 20
    }
}

extension MotionTracker {
    /// Reuse the stabilization pyramid, retaining identities and checking each
    /// match in reverse. For a multi-view solve do not fit a single global 2D
    /// transform, as that would reject points with useful depth parallax.
    public final class Features {
        private struct Key {
            var id:Int
            var p,velocity:SIMD2<Float>
        }
        private let tracker:MotionTracker
        private var keys = [Key]()
        private var counter = 0
        private var frame = 0
        public let limit:Int
        public init(width:Int,height:Int,limit:Int = 130) {
            self.tracker = MotionTracker(width:width,height:height);self.limit = limit.clamped(to:12...160)
        }
        public func advance(_ gray:[UInt8],excluding:UnitRect? = nil,detail:Bool = false) -> [FeatureTracks.Dot] {
            let w = tracker.width,h = tracker.height
            guard w>=16,h>=16,w<=16384,h<=16384,gray.count == w*h else { return [] }
            let levels = gray.withUnsafeBufferPointer { tracker.pyramid($0.baseAddress!,w) }
            var found = [Key]()
            let margin:Float = 6
            func inside(_ p:SIMD2<Float>)->Bool {
                guard p.x>=margin,p.y>=margin,p.x<Float(w)-margin-1,p.y<Float(h)-margin-1 else { return false }
                if let r = excluding {
                    let x = (Double(p.x)+0.5)/Double(w),y = (Double(p.y)+0.5)/Double(h)
                    if x>=r.x && x<=r.x+r.w && y>=r.y && y<=r.y+r.h { return false }
                }
                return true
            }
            if let before = tracker.previous {
                for key in keys {
                    let top = frame <= 1 ? 3:(detail ? 2:1)
                    guard let (x,y) = tracker.track(before,levels,key.p.x,key.p.y,maxLevel:top,guess:key.velocity,cutoff:19) else { continue }
                    let offset = SIMD2<Float>(x,y),p = key.p+offset
                    guard inside(p),let (a,b) = tracker.track(levels,before,p.x,p.y,maxLevel:0,guess:-offset,cutoff:19),
                          hypot(x+a,y+b) <= (detail ? 0.65:0.93) else { continue }
                    found.append(Key(id:key.id,p:p,velocity:offset))
                }
            }
            if found.count<limit && (found.count<limit*4/5 || frame%9 == 0) {
                let candidates = tracker.corners(levels[0])
                // Co-prime iteration spreads even a small quota across the frame.
                var jump = max(1,candidates.count/2)
                func gcd(_ a:Int,_ b:Int)->Int { b == 0 ? a:gcd(b,a%b) }
                while gcd(jump,candidates.count)>1 { jump += 1 }
                let spacing = Float(max(8,min(w,h)/24))
                for j in candidates.indices where found.count<limit {
                    let pair = candidates[j*jump%candidates.count]
                    let pt = SIMD2<Float>(pair.0,pair.1)
                    if !inside(pt) || found.contains(where:{ k in
                        let v = k.p-pt
                        return v.x*v.x+v.y*v.y < spacing*spacing
                    }) { continue }
                    found.append(Key(id:counter,p:pt,velocity:.zero))
                    counter += 1
                }
            }
            tracker.previous = levels;keys = found;frame += 1
            return found.map { FeatureTracks.Dot($0.id,Double($0.p.x)+0.5,Double($0.p.y)+0.5) }
        }
    }
}
