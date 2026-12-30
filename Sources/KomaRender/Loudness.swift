import Foundation

/// 2次の音のフィルター（48kHz）
struct Biquad {
    let b0, b1, b2, a1, a2: Double
    var z1 = 0.0, z2 = 0.0
    init(_ b0: Double, _ b1: Double, _ b2: Double, _ a1: Double, _ a2: Double) { self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2 }
    mutating func run(_ x: Double) -> Double { let y = b0 * x + z1; z1 = b1 * x - a1 * y + z2; z2 = b2 * x - a2 * y; return y }

    static func highPass(_ f: Double, _ q: Double = 0.707) -> Biquad {
        let w = 2 * .pi * f / 48000, a = sin(w) / (2 * q), c = cos(w), n = 1 + a
        return Biquad((1 + c) / 2 / n, -(1 + c) / n, (1 + c) / 2 / n, -2 * c / n, (1 - a) / n)
    }
    static func peak(_ f: Double, _ db: Double, _ q: Double) -> Biquad {
        let g = pow(10, db / 40), w = 2 * .pi * f / 48000, a = sin(w) / (2 * q), c = cos(w), n = 1 + a / g
        return Biquad((1 + a * g) / n, -2 * c / n, (1 - a * g) / n, -2 * c / n, (1 - a / g) / n)
    }
}

/// 放送・配信で使われる K 特性の音の大きさ（LUFS）を測る（ITU-R BS.1770、48kHz ステレオ）
public struct LoudnessMeter {
    private var shelf = [Biquad](repeating: Biquad(1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585), count: 2)
    private var high = [Biquad](repeating: Biquad(1, -2, 1, -1.99004745483398, 0.99007225036621), count: 2)
    /// 100 ミリ秒ごとの二乗和
    private var parts: [Double] = []
    private var sum = 0.0, count = 0
    public private(set) var peak: Float = 0
    public init() {}

    public mutating func add(_ s: UnsafeBufferPointer<Float>) {
        var i = 0
        while i + 1 < s.count {
            for c in 0..<2 {
                let x = s[i + c]
                peak = max(peak, abs(x))
                let y = high[c].run(shelf[c].run(Double(x)))
                sum += y * y
            }
            count += 1
            if count == 4800 { parts.append(sum / 4800); sum = 0; count = 0 }
            i += 2
        }
    }

    /// 3 秒の窓を 100 ms ごとに進める。EBU Tech 3342 の絶対・相対ゲートと 10/95 百分位。
    public var rangeLU:Double? {
        guard parts.count >= 30 else { return nil }
        var sum = parts.prefix(29).reduce(0,+), energies = [Double]()
        for i in 29..<parts.count {
            sum += parts[i]
            let mean = sum/30
            if mean > 1.1724653e-7 { energies.append(mean) }
            sum -= parts[i-29]
        }
        guard !energies.isEmpty else { return nil }
        let threshold = energies.reduce(0,+)/Double(energies.count)/100
        let active = energies.filter { $0 >= threshold }.sorted()
        guard !active.isEmpty else { return nil }
        let last = active.count-1
        return 10*log10(active[Int((Double(last)*0.95).rounded())]/active[Int((Double(last)*0.1).rounded())])
    }
    /// One point for every completed 100 ms block. Partial windows are
    /// deliberately left empty so the graph cannot invent a level at the head.
    public var history:[LoudnessPoint] {
        var a = 0.0,b = 0.0
        func lu(_ s:Double)->Double? { s>1e-12 ? -0.691+10*log10(s):nil }
        return parts.indices.map { i in
            a += parts[i];b += parts[i]
            if i>=4 { a -= parts[i-4] }
            if i>=30 { b -= parts[i-30] }
            return LoudnessPoint(seconds:Double(i+1)/10,momentary:i>=3 ? lu(a/4):nil,shortTerm:i>=29 ? lu(b/30):nil)
        }
    }
    public var maxShortTerm:Double? {
        guard parts.count >= 30 else { return nil }
        var sum = parts.prefix(29).reduce(0,+), high = 0.0
        for i in 29..<parts.count {
            sum += parts[i]; high = max(high,sum/30); sum -= parts[i-29]
        }
        return high > 1.1724653e-7 ? -0.691 + 10*log10(high) : nil
    }

    public var integrated: Double {
        guard parts.count >= 4 else { return -70 }
        let blocks = (0...(parts.count - 4)).map { (parts[$0] + parts[$0 + 1] + parts[$0 + 2] + parts[$0 + 3]) / 4 }
        func level(_ p: Double) -> Double { -0.691 + 10 * log10(max(1e-12, p)) }
        func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(max(1, v.count)) }
        let loud = blocks.filter { level($0) > -70 }
        guard !loud.isEmpty else { return -70 }
        let gate = level(mean(loud)) - 10
        return level(mean(loud.filter { level($0) > gate }))
    }
}

/// 上限を超えそうな所だけを素早く抑える
struct Limiter {
    let ceiling: Float
    private var gain: Float = 1
    private let release: Float = 1 - exp(-1 / (0.09 * 48000))
    init(_ ceiling: Float = 0.89) { self.ceiling = ceiling }
    mutating func run(_ s: UnsafeMutableBufferPointer<Float>, amount: Float) {
        var i = 0
        while i + 1 < s.count {
            let l = s[i] * amount, r = s[i + 1] * amount
            let p = max(abs(l), abs(r))
            let need = p > ceiling ? ceiling / p : 1
            gain = need < gain ? need : gain + (1 - gain) * release
            gain = min(gain, need)
            s[i] = l * gain; s[i + 1] = r * gain
            i += 2
        }
    }
}
