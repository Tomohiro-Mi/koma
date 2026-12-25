import Accelerate
import Foundation

/// 音声から拍を求める。スペクトルの立ち上がりを取り、自己相関でテンポを、動的計画法で拍の位置を決める。
public enum BeatDetector {
    public static func detect(samples: [Float], sampleRate: Double) -> BeatMap? {
        let (env, low, rate) = onsetEnvelope(samples, sampleRate)
        guard env.count > Int(rate * 3), let peak = env.max(), peak > 0 else { return nil }
        let strength = gridStrength(env, low: low)
        let period = refineTempo(tempoPeriod(env, rate: rate), strength: strength, rate: rate)
        var frames = track(env, period: period)
        guard frames.count >= 4 else { return nil }
        // 端の無音にはみ出した拍を落とす
        let threshold = peak * 0.02
        while let f = frames.first, env[max(0, f - 3)...min(env.count - 1, f + 3)].max()! < threshold, frames.count > 4 { frames.removeFirst() }
        var beats = frames.map { Double($0) / rate }
        var bpm = 60 / (period / rate)

        // 一定テンポの曲は等間隔の格子で置き直す。途中で半拍ずれて戻るような揺れを防ぐ。
        if let grid = constantGrid(strength, period: period, frames: frames) {
            bpm = 60 / (grid.period / rate)
            beats = stride(from: grid.phase, to: Double(env.count), by: grid.period).map { $0 / rate }
        }

        // 低音がいちばん強く鳴る位相を小節の頭とみなす
        var accent = [Double](repeating: 0, count: 4)
        for (i, b) in beats.enumerated() {
            let c = Int(b * rate)
            let lo = max(0, c - 2), hi = min(low.count - 1, c + 3)
            if lo <= hi { accent[i % 4] += Double(low[lo...hi].max() ?? 0) }
        }
        let offset = accent.indices.max { accent[$0] < accent[$1] } ?? 0
        return BeatMap(bpm: (bpm * 100).rounded() / 100, beats: beats, downbeatOffset: offset)
    }

    /// 帯域ごとの対数パワーの増加量。戻り値は（全体, 低音, 1秒あたりの点数）
    static func onsetEnvelope(_ x: [Float], _ sr: Double) -> ([Float], [Float], Double) {
        let n = 2048, log2n = vDSP_Length(11)
        let hop = max(1, Int(sr / 100))
        guard x.count > n * 2, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return ([], [], 100) }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        // 30Hz〜14kHz を対数で 32 帯域に分ける
        let bandCount = 32
        let edges = (0...bandCount).map { i -> Int in
            let f = 30 * pow(14000.0 / 30, Double(i) / Double(bandCount))
            return min(n / 2 - 1, max(1, Int(f / sr * Double(n))))
        }
        let frames = (x.count - n) / hop
        var previous = [Float](repeating: 0, count: bandCount)
        var env = [Float](repeating: 0, count: frames), low = env
        var re = [Float](repeating: 0, count: n / 2), im = re, mag = re
        var buf = [Float](repeating: 0, count: n)
        x.withUnsafeBufferPointer { src in
            for t in 0..<frames {
                vDSP_vmul(src.baseAddress! + t * hop, 1, window, 1, &buf, 1, vDSP_Length(n))
                re.withUnsafeMutableBufferPointer { rp in
                    im.withUnsafeMutableBufferPointer { ip in
                        var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                        buf.withUnsafeBytes { raw in
                            vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2))
                        }
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                        vDSP_zvmags(&split, 1, &mag, 1, vDSP_Length(n / 2))
                    }
                }
                var flux: Float = 0, bass: Float = 0
                for b in 0..<bandCount {
                    let lo = edges[b], hi = max(edges[b] + 1, edges[b + 1])
                    var sum: Float = 0
                    vDSP_sve(Array(mag[lo..<hi]), 1, &sum, vDSP_Length(hi - lo))
                    let v = log10(1 + sum / Float(hi - lo) * 0.02)
                    let d = max(0, v - previous[b])
                    previous[b] = v
                    if t > 0 { flux += d; if b < 7 { bass += d } }
                }
                env[t] = flux; low[t] = bass
            }
        }
        // 局所平均を引いて盛り上がりの差をならす
        let w = 40
        var prefix = [Float](repeating: 0, count: frames + 1)
        for i in 0..<frames { prefix[i + 1] = prefix[i] + env[i] }
        let out = (0..<frames).map { i -> Float in
            let a = max(0, i - w), b = min(frames, i + w)
            return max(0, env[i] - (prefix[b] - prefix[a]) / Float(b - a))
        }
        // 窓の中心の時刻に合わせる
        let shift = n / 2 / hop
        let pad = [Float](repeating: 0, count: shift)
        return (pad + out, pad + low, sr / Double(hop))
    }

    static func tempoPeriod(_ env: [Float], rate: Double) -> Double {
        let minLag = Int(rate * 60 / 200), maxLag = Int(rate * 60 / 55)
        func ac(_ lag: Int) -> Double {
            guard lag > 0, lag < env.count else { return 0 }
            var r: Float = 0
            env.withUnsafeBufferPointer { p in vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &r, vDSP_Length(env.count - lag)) }
            return Double(r) / Double(env.count - lag)
        }
        let table = (0...(maxLag * 4 + 4)).map(ac)
        var best = (score: -1.0, lag: Double(minLag))
        for lag in minLag...maxLag {
            let l = Double(lag)
            func at(_ x: Double) -> Double {
                let i = Int(x.rounded())
                return i + 1 < table.count && i > 0 ? max(table[i - 1], table[i], table[i + 1]) : 0
            }
            let prior = exp(-0.5 * pow(log2((60 * rate / l) / 115) / 0.75, 2))
            let score = (at(l) + 0.5 * at(l * 2) + 0.25 * at(l * 4)) * prior
            if score > best.score { best = (score, l) }
        }
        // 4拍先の相関で細かく合わせる
        let base = Int((best.lag * 4).rounded())
        if base > 4, base + 4 < table.count, let k = ((base - 4)...(base + 4)).max(by: { table[$0] < table[$1] }) {
            let (a, b, c) = (table[k - 1], table[k], table[min(k + 1, table.count - 1)])
            let d = a - 2 * b + c
            return (Double(k) + (d != 0 ? 0.5 * (a - c) / d : 0)) / 4
        }
        return best.lag
    }

    /// 格子との照合に使う強さ。突出した一打に引きずられないよう上位 5% で頭打ちにし、低音を少し足して表拍を選びやすくする。
    static func gridStrength(_ env: [Float], low: [Float]) -> [Float] {
        func limit(_ x: [Float]) -> Float { max(1e-6, x.sorted()[min(x.count - 1, x.count * 95 / 100)]) }
        let a = limit(env), b = limit(low)
        let mixed = env.indices.map { min(1.5, env[$0] / a) + 0.35 * min(1.5, low[$0] / b) }
        // 1 点のずれを許すため前後の最大を取る
        return mixed.indices.map { i in max(mixed[max(0, i - 1)], mixed[i], mixed[min(mixed.count - 1, i + 1)]) }
    }

    /// range（比率）の中で最もよく合う間隔と位相
    static func fitGrid(_ s: [Float], around period: Double, range: Double, coarse: Int = 1) -> (score: Double, period: Double, phase: Double) {
        let n = Double(s.count)
        let step = max(0.002, 1.5 * period / n) * Double(coarse)
        var best = (score: -1.0, period: period, phase: 0.0)
        s.withUnsafeBufferPointer { p in
            var gap = period * (1 - range)
            while gap <= period * (1 + range) {
                var phase = 0.0
                while phase < gap {
                    var sum: Float = 0, t = phase, hits = 0
                    while t < n { sum += p[Int(t)]; t += gap; hits += 1 }
                    let score = Double(sum) / Double(max(1, hits))
                    if score > best.score { best = (score, gap, phase) }
                    phase += 1
                }
                gap += step
            }
        }
        return best
    }

    /// 3連や付点に引っかかった推定を、格子の合い具合で直す
    static func refineTempo(_ period: Double, strength: [Float], rate: Double) -> Double {
        // 冒頭 60 秒で十分に見分けられる
        let part = Array(strength.prefix(Int(rate * 60)))
        var best = (value: -1.0, period: period)
        for ratio in [1, 4.0 / 3, 3.0 / 4, 3.0 / 2, 2.0 / 3] {
            let p = period * ratio
            let bpm = 60 * rate / p
            guard bpm > 55, bpm < 200 else { continue }
            let fit = fitGrid(part, around: p, range: 0.012, coarse: 1)
            let prior = exp(-0.5 * pow(log2(bpm / 115) / 1.1, 2))
            let value = fit.score * prior * (ratio == 1 ? 1.08 : 1)
            if value > best.value { best = (value, fit.period) }
        }
        return best.period
    }

    /// 全体に最もよく合う等間隔の格子。合いが悪い（テンポが揺れる）曲では nil。
    static func constantGrid(_ strength: [Float], period: Double, frames: [Int]) -> (period: Double, phase: Double)? {
        let best = fitGrid(strength, around: period, range: 0.008)
        let tracked = frames.reduce(0.0) { $0 + Double(strength[min(strength.count - 1, $1)]) } / Double(frames.count)
        return best.score > tracked * 0.72 ? (best.period, best.phase) : nil
    }

    static func track(_ env: [Float], period: Double) -> [Int] {
        var mean: Float = 0, std: Float = 0
        vDSP_normalize(env, 1, nil, 1, &mean, &std, vDSP_Length(env.count))
        let e = env.map { Double(std > 0 ? $0 / std : 0) }
        let tightness = 120.0
        var score = e
        var back = [Int](repeating: -1, count: e.count)
        let lo = Int(period / 2), hi = Int(period * 2)
        let penalty = (0...hi).map { $0 < 1 ? 0 : -tightness * pow(log(Double($0) / period), 2) }
        for t in e.indices {
            var best = -Double.infinity, arg = -1
            for d in lo...hi where t - d >= 0 && d > 0 {
                let s = score[t - d] + penalty[d]
                if s > best { best = s; arg = t - d }
            }
            if arg >= 0, best > 0 { score[t] = e[t] + best; back[t] = arg }
        }
        let tail = max(0, e.count - hi)
        guard var t = (tail..<e.count).max(by: { score[$0] < score[$1] }) else { return [] }
        var beats: [Int] = []
        while t >= 0 { beats.append(t); t = back[t] }
        return beats.reversed()
    }
}

/// 音量から無音でない区間を求める
public enum SilenceDetector {
    /// levels は一定間隔の音量（0…1）。戻り値は声のある区間（秒）
    public static func voicedRanges(levels: [Float], rate: Double, threshold: Double = 0.035, minSilence: Double = 0.45,
                                    padding: Double = 0.12) -> [ClosedRange<Double>] {
        let peak = Double(levels.max() ?? 0)
        guard peak > 0.001 else { return [] }
        let gate = Float(max(0.004, peak * threshold * 2))
        var out: [ClosedRange<Double>] = []
        var begin: Int?
        var quiet = 0
        for (i, v) in levels.enumerated() {
            if v >= gate { if begin == nil { begin = i }; quiet = 0 } else if let b = begin {
                quiet += 1
                if Double(quiet) / rate >= minSilence {
                    out.append(Double(b) / rate...Double(i - quiet + 1) / rate); begin = nil; quiet = 0
                }
            }
        }
        if let b = begin { out.append(Double(b) / rate...Double(levels.count) / rate) }
        let total = Double(levels.count) / rate
        var merged: [ClosedRange<Double>] = []
        for r in out where r.upperBound - r.lowerBound > 0.08 {
            let p = max(0, r.lowerBound - padding)...min(total, r.upperBound + padding)
            if let last = merged.last, p.lowerBound <= last.upperBound { merged[merged.count - 1] = last.lowerBound...p.upperBound } else { merged.append(p) }
        }
        return merged
    }
}
