import Foundation
@testable import KomaCore
import Testing

@Suite struct MotionTests {
    /// なめらかな模様を、指定の動きをつけて描く
    static func picture(_ w: Int, _ h: Int, _ m: FrameMotion, blob: (Double, Double)? = nil) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        let cx = Double(w) / 2 - 0.5, cy = Double(h) / 2 - 0.5, e = exp(-m.zoom), c = cos(m.rotation), s = sin(m.rotation)
        for y in 0..<h { for x in 0..<w {
            let u = Double(x) - cx - m.dx * Double(w), v = Double(y) - cy - m.dy * Double(w)
            let p = (c * u + s * v) * e, q = (c * v - s * u) * e
            var k = 128 + 34 * sin(p * 0.13 + 1.3 * sin(q * 0.041)) + 30 * cos(q * 0.11 + sin(p * 0.057)) + 22 * sin((p + q) * 0.31) * cos((p - q) * 0.023)
            if let b = blob, hypot(Double(x) - b.0, Double(y) - b.1) < Double(h) * 0.22 { k = 128 + 90 * sin((Double(x) - b.0) * 0.4) * cos((Double(y) - b.1) * 0.37) }
            out[y * w + x] = UInt8(k.clamped(to: 0...255))
        } }
        return out
    }
    static func measure(_ m: FrameMotion, blobs: Bool = false) -> FrameMotion {
        let t = MotionTracker(width: 480, height: 270)
        _ = picture(480, 270, .init(), blob: blobs ? (150, 130) : nil).withUnsafeBufferPointer { t.add($0.baseAddress!, rowBytes: 480) }
        return picture(480, 270, m, blob: blobs ? (165, 122) : nil).withUnsafeBufferPointer { t.add($0.baseAddress!, rowBytes: 480) }
    }

    @Test(arguments: [FrameMotion(dx: 0.01, dy: -0.006), .init(dx: -0.045, dy: 0.02), .init(rotation: 0.02), .init(zoom: 0.03), .init(dx: 0.012, dy: 0.008, rotation: -0.015, zoom: -0.012), .init()])
    func 画面全体の動きがわかる(_ m: FrameMotion) {
        for blobs in [false, true] {
            let r = Self.measure(m, blobs: blobs)
            #expect(abs(r.dx - m.dx) < 0.0006 && abs(r.dy - m.dy) < 0.0006, "\(m) → \(r) 動く物: \(blobs)")
            #expect(abs(r.rotation - m.rotation) < 0.0012 && abs(r.zoom - m.zoom) < 0.0012, "\(m) → \(r) 動く物: \(blobs)")
        }
    }

    /// 薄い雲と水平線だけの暗い海。角がないので、画面全体の重ね合わせで求める。
    @Test(arguments: [FrameMotion(dx: 0.006, dy: -0.005), .init(dx: -0.012, dy: 0.009), .init(dx: 0.004, dy: 0.003, rotation: 0.006), .init()])
    func 目印の少ない絵でも動きがわかる(_ m: FrameMotion) {
        func sea(_ m: FrameMotion, _ seed: UInt64) -> [UInt8] {
            var r = SeededRandom(seed), out = [UInt8](repeating: 0, count: 480 * 270)
            for y in 0..<270 { for x in 0..<480 {
                let a = Double(x) - 239.5 - m.dx * 480, b = Double(y) - 134.5 - m.dy * 480
                let u = cos(m.rotation) * a + sin(m.rotation) * b, v = cos(m.rotation) * b - sin(m.rotation) * a
                let cloud = 9 * sin(u * 0.021 + 1.2 * sin(v * 0.05)) * cos(v * 0.045), edge = 34 / (1 + exp((v - 70) * 0.8))
                out[y * 480 + x] = UInt8((30 + cloud + edge + r.range(-1, 1)).clamped(to: 0...255))
            } }
            return out
        }
        let t = MotionTracker(width: 480, height: 270)
        _ = sea(.init(), 1).withUnsafeBufferPointer { t.add($0.baseAddress!, rowBytes: 480) }
        let r = sea(m, 2).withUnsafeBufferPointer { t.add($0.baseAddress!, rowBytes: 480) }
        #expect(abs(r.dx - m.dx) < 0.0015 && abs(r.dy - m.dy) < 0.0008 && abs(r.rotation - m.rotation) < 0.0015 && abs(r.zoom - m.zoom) < 0.0025, "\(m) → \(r)")
    }

    @Test func 何も写っていなければ動かさない() {
        let t = MotionTracker(width: 480, height: 270), flat = [UInt8](repeating: 90, count: 480 * 270)
        for _ in 0..<3 { #expect(flat.withUnsafeBufferPointer { t.add($0.baseAddress!, rowBytes: 480) } == FrameMotion()) }
    }

    /// ゆっくりしたパンに細かい揺れを足した動き
    static func walk(_ n: Int, shake: Double, seed: UInt64 = 3) -> (times: [Double], motions: [FrameMotion], shaken: [Double]) {
        var r = SeededRandom(seed), path: [FrameMotion] = [], low = 0.0
        for i in 0..<n {
            low = low * 0.6 + r.range(-1, 1) * 0.4
            path.append(.init(dx: -0.0015 * Double(i) + low * shake, dy: r.range(-1, 1) * shake * 0.6, rotation: r.range(-1, 1) * shake * 0.4))
        }
        let m = path.indices.map { $0 == 0 ? FrameMotion() : path[$0] - path[$0 - 1] }
        return (path.indices.map { Double($0) / 30 }, m, path.map(\.dx))
    }
    /// 加速度の大きさ。揺れるほど大きい。
    static func jerk(_ v: [Double]) -> Double { (1..<(v.count - 1)).reduce(0) { $0 + abs(v[$1 + 1] - 2 * v[$1] + v[$1 - 1]) } / Double(v.count - 2) }

    @Test func 揺れが減ってパンは残る() {
        let w = Self.walk(240, shake: 0.01)
        let p = StabilizerPlan(times: w.times, motions: w.motions, aspect: 9.0 / 16, strength: 0.5)
        let fixed = zip(w.shaken, p.corrections).map { $0 + $1.dx }
        #expect(Self.jerk(fixed) < Self.jerk(w.shaken) * 0.05, "\(Self.jerk(fixed)) / \(Self.jerk(w.shaken))")
        #expect(abs((fixed.last! - fixed.first!) - (-0.0015 * 239)) < 0.03)
        #expect(p.zoom > 1.01 && p.zoom <= 1.153)
    }

    @Test func 強いほどよく止まり_拡大も増える() {
        let w = Self.walk(240, shake: 0.012)
        let p = [0.0, 0.3, 0.6, 1].map { StabilizerPlan(times: w.times, motions: w.motions, aspect: 0.5625, strength: $0) }
        #expect(p[0].zoom == 1 && p[0].corrections.allSatisfy { $0 == FrameMotion() })
        let j = p.map { q in Self.jerk(zip(w.shaken, q.corrections).map { $0 + $1.dx }) }
        #expect(j[0] > j[1] && j[1] >= j[2] * 0.98)
        #expect(p[1].zoom <= p[3].zoom)
    }

    /// どのコマでも、直したあとの絵が画面を覆いきる
    @Test func 端が見えない() {
        for shake in [0.005, 0.03, 0.12] { for k in [0.2, 0.5, 1.0] {
            var w = Self.walk(200, shake: shake)
            w.motions[90].dx += 0.4 // 急に振り向いたとき
            let p = StabilizerPlan(times: w.times, motions: w.motions, aspect: 0.5625, strength: k)
            #expect(p.zoom <= 1.05 + 0.2 * k + 0.0021)
            for c in p.corrections {
                for (x, y) in [(0.5, 0.28125), (-0.5, 0.28125), (0.5, -0.28125), (-0.5, -0.28125)] {
                    let a = x / p.zoom - c.dx, b = y / p.zoom - c.dy, e = exp(-c.zoom)
                    let u = (cos(c.rotation) * a + sin(c.rotation) * b) * e, v = (cos(c.rotation) * b - sin(c.rotation) * a) * e
                    #expect(abs(u) <= 0.5 + 1e-6 && abs(v) <= 0.28125 + 1e-6)
                }
            }
        } }
    }

    @Test func 時刻からコマを選ぶ() {
        let p = StabilizerPlan(times: [0, 0.1, 0.2, 0.3], motions: [.init(), .init(dx: 0.02), .init(dx: -0.02), .init(dx: 0.02)], aspect: 1, strength: 1)
        #expect(p.correction(at: 0.1001) == p.corrections[1] && p.correction(at: 0.1999) == p.corrections[1] && p.correction(at: 9) == p.corrections[3] && p.correction(at: -1) == p.corrections[0])
        #expect(abs(p.correction(at: 0.1501, steps: 2).dx - (p.corrections[1].dx + p.corrections[2].dx) / 2) < 1e-9)
        #expect(p.correction(at: 0.149, steps: 2) == p.corrections[1])
    }
}
