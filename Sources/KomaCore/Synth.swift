import Accelerate
import AVFoundation
import Foundation

// MARK: - 音の材料
//
// 外部の音源を使わずに BGM と効果音を合成する。生成物は自由に使える。

public struct StereoBuffer: Sendable {
    public var l: [Float]
    public var r: [Float]
    public static let rate = 44100.0
    public init(seconds: Double) {
        let n = max(1, Int(seconds * Self.rate))
        l = [Float](repeating: 0, count: n); r = l
    }
    public var count: Int { l.count }
    public var seconds: Double { Double(count) / Self.rate }

    mutating func mix(_ s: [Float], at time: Double, gain: Double, pan: Double = 0) {
        let start = Int(time * Self.rate)
        let skip = max(0, -start), at = max(0, start)
        let n = min(s.count - skip, count - at)
        guard n > 0 else { return }
        var gl = Float(gain * cos((pan + 1) * .pi / 4) * 1.2), gr = Float(gain * sin((pan + 1) * .pi / 4) * 1.2)
        s.withUnsafeBufferPointer { p in
            let src = p.baseAddress! + skip
            l.withUnsafeMutableBufferPointer { d in vDSP_vsma(src, 1, &gl, d.baseAddress! + at, 1, d.baseAddress! + at, 1, vDSP_Length(n)) }
            r.withUnsafeMutableBufferPointer { d in vDSP_vsma(src, 1, &gr, d.baseAddress! + at, 1, d.baseAddress! + at, 1, vDSP_Length(n)) }
        }
    }

    mutating func add(_ o: StereoBuffer, gain: Float = 1) {
        var g = gain
        let n = vDSP_Length(min(count, o.count))
        o.l.withUnsafeBufferPointer { s in l.withUnsafeMutableBufferPointer { d in vDSP_vsma(s.baseAddress!, 1, &g, d.baseAddress!, 1, d.baseAddress!, 1, n) } }
        o.r.withUnsafeBufferPointer { s in r.withUnsafeMutableBufferPointer { d in vDSP_vsma(s.baseAddress!, 1, &g, d.baseAddress!, 1, d.baseAddress!, 1, n) } }
    }

    /// 最大値をそろえ、軽く飽和させる
    mutating func master(peak: Float = 0.89, drive: Float = 1.25) {
        let m = max(l.map(abs).max() ?? 0, r.map(abs).max() ?? 0)
        guard m > 0 else { return }
        let g = drive / m, norm = peak / tanh(drive)
        for i in l.indices { l[i] = tanh(l[i] * g) * norm; r[i] = tanh(r[i] * g) * norm }
    }

    mutating func fade(in a: Double, out b: Double) {
        let n = count, fi = Int(a * Self.rate), fo = Int(b * Self.rate)
        for i in 0..<min(fi, n) { let g = Float(i) / Float(fi); l[i] *= g; r[i] *= g }
        for i in 0..<min(fo, n) { let g = Float(i) / Float(fo); l[n - 1 - i] *= g; r[n - 1 - i] *= g }
    }

    /// Apple Lossless で書き出す
    public func write(to url: URL, repetitions: Int = 1) throws {
        guard (1...32).contains(repetitions) else { throw CocoaError(.fileWriteUnknown) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 2,
            AVEncoderBitDepthHintKey: 16,
        ]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            let file = try AVAudioFile(forWriting: temp, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            defer { file.close() }
            var at = 0
            while at < count * repetitions {
                try Task.checkCancellation()
                let pos = at % count
                let n = min(65536, count - pos)
                guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n)) else { throw CocoaError(.fileWriteUnknown) }
                buf.frameLength = AVAudioFrameCount(n)
                l.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress! + pos, count: n) }
                r.withUnsafeBufferPointer { buf.floatChannelData![1].update(from: $0.baseAddress! + pos, count: n) }
                try file.write(from: buf)
                at += n
            }
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else { try FileManager.default.moveItem(at: temp, to: url) }
    }
}

enum Osc {
    static let rate = StereoBuffer.rate
    private static let size = 4096
    private static let table: [Float] = (0...size).map { sin(Float($0) / Float(size) * 2 * .pi) }

    /// 位相は 0…1 の周回
    @inline(__always) static func sine(_ phase: Double) -> Float {
        let p = (phase - phase.rounded(.down)) * Double(size)
        let i = Int(p)
        return table[i] + (table[min(i + 1, size)] - table[i]) * Float(p - Double(i))
    }

    static func hz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }
    static func samples(_ s: Double) -> Int { max(1, Int(s * rate)) }

    static func noise(_ n: Int, seed: UInt64) -> [Float] {
        var g = SeededRandom(seed)
        return (0..<n).map { _ in Float(g.unit() * 2 - 1) }
    }

    /// 1次のローパス。cutoff は時間で変えられる。
    static func lowpass(_ x: [Float], _ cutoff: (Double) -> Double) -> [Float] {
        var out = x, y: Float = 0, a: Float = 0
        for i in x.indices {
            if i % 64 == 0 { a = Float(1 - exp(-2 * .pi * min(cutoff(Double(i) / rate), rate * 0.45) / rate)) }
            y += a * (x[i] - y)
            out[i] = y
        }
        return out
    }
    static func highpass(_ x: [Float], _ cutoff: Double) -> [Float] {
        let low = lowpass(x) { _ in cutoff }
        return zip(x, low).map { $0 - $1 }
    }
}

// MARK: - 楽器

enum Instrument {
    static let rate = Osc.rate

    static func piano(_ midi: Double, _ dur: Double, bright: Double = 0.6) -> [Float] {
        let f = Osc.hz(midi), tail = min(3.5, dur + 1.1)
        let n = Osc.samples(tail)
        var out = [Float](repeating: 0, count: n)
        for k in 1...9 {
            let kf = Double(k)
            let freq = f * kf * (1 + 0.00035 * kf * kf)
            guard freq < 12000 else { break }
            let amp = pow(bright, kf - 1) / pow(kf, 0.6), decay = (0.75 + 0.42 * kf) * (0.55 + (midi - 36) / 60)
            var phase = Double(k) * 0.13
            let inc = freq / rate
            for i in 0..<n {
                let t = Double(i) / rate
                out[i] += Osc.sine(phase) * Float(amp * exp(-t * decay))
                phase += inc
            }
        }
        shape(&out, attack: 0.004, hold: dur, release: 0.55)
        let hammer = Osc.lowpass(Osc.noise(Osc.samples(0.02), seed: UInt64(midi))) { _ in 2200 }
        for i in hammer.indices where i < n { out[i] += hammer[i] * Float(exp(-Double(i) / rate * 180)) * 0.35 }
        return out.map { $0 * 0.4 }
    }

    static func epiano(_ midi: Double, _ dur: Double) -> [Float] {
        let f = Osc.hz(midi), n = Osc.samples(dur + 0.6)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / rate
            let mod = Double(Osc.sine(f * 14 * t)) * 0.10 * exp(-t * 9) + Double(Osc.sine(f * t)) * 0.16 * exp(-t * 1.6)
            let trem = 1 + 0.12 * Double(Osc.sine(t * 4.6))
            out[i] = Osc.sine(f * t + mod) * Float(exp(-t * 1.25) * trem) * 0.62 + Osc.sine(f * 2 * t) * Float(exp(-t * 3)) * 0.08
        }
        shape(&out, attack: 0.005, hold: dur, release: 0.35)
        return out
    }

    /// 弦をはじく音（Karplus–Strong）
    static func pluck(_ midi: Double, _ dur: Double, damp: Double = 0.5, seed: UInt64 = 1) -> [Float] {
        let f = Osc.hz(midi), period = rate / f
        let len = max(2, Int(period)), n = Osc.samples(dur + 0.5)
        var line = Osc.lowpass(Osc.noise(len, seed: seed &+ UInt64(midi * 7))) { _ in 2500 + 6500 * damp }
        let mean = line.reduce(0, +) / Float(len)
        line = line.map { $0 - mean }
        var out = [Float](repeating: 0, count: n)
        var idx = 0, prev: Float = 0
        let loss = Float(pow(0.001, 1 / (f * (1.2 + dur * 1.4))))
        let frac = Float(period - Double(len))
        for i in 0..<n {
            let next = (idx + 1) % len
            let cur = line[idx] * (1 - frac * 0.5) + line[next] * frac * 0.5
            let y = (cur * 0.5 + prev * 0.5) * loss
            prev = cur
            out[i] = line[idx]
            line[idx] = y
            idx = next
        }
        shape(&out, attack: 0.001, hold: dur, release: 0.4)
        return out.map { $0 * 1.5 }
    }

    /// 重ねたのこぎり波。cutoff で柔らかい持続音から鋭いコードまで使い分ける。
    static func saws(_ midi: Double, _ dur: Double, voices: Int = 5, detune: Double = 0.12, cutoff: Double = 1800,
                     sweep: Double = 0, attack: Double = 0.3, release: Double = 0.6) -> [Float] {
        let n = Osc.samples(dur + release)
        var out = [Float](repeating: 0, count: n)
        for v in 0..<voices {
            let offset = voices == 1 ? 0 : (Double(v) / Double(voices - 1) - 0.5) * 2 * detune
            let inc = Osc.hz(midi + offset) / rate
            var phase = Double(v) * 0.37
            for i in 0..<n {
                phase += inc
                if phase >= 1 { phase -= 1 }
                // 折り返しを抑える補正つき
                var s = 2 * phase - 1
                if phase < inc { let t = phase / inc; s -= t + t - t * t - 1 } else if phase > 1 - inc { let t = (phase - 1) / inc; s -= t * t + t + t + 1 }
                out[i] += Float(s)
            }
        }
        let f: (Double) -> Double = { t in cutoff + sweep * exp(-t * 5) }
        out = Osc.lowpass(Osc.lowpass(out, f), f)
        shape(&out, attack: attack, hold: dur, release: release)
        let g = Float(0.5 / sqrt(Double(voices)))
        return out.map { $0 * g }
    }

    static func bell(_ midi: Double, _ dur: Double, box: Bool = false) -> [Float] {
        let f = Osc.hz(midi), n = Osc.samples(dur + 1.4)
        let partials: [(Double, Double, Double)] = box ? [(1, 1, 2.2), (2.01, 0.25, 4), (5.4, 0.22, 9), (8.9, 0.08, 16)]
                                                       : [(1, 1, 1.8), (2.76, 0.45, 3.2), (5.4, 0.25, 6), (3.0, 0.2, 2.6)]
        var out = [Float](repeating: 0, count: n)
        for (ratio, amp, decay) in partials where f * ratio < 16000 {
            for i in 0..<n { let t = Double(i) / rate; out[i] += Osc.sine(f * ratio * t) * Float(amp * exp(-t * decay)) }
        }
        shape(&out, attack: 0.002, hold: dur + 0.9, release: 0.5)
        return out.map { $0 * 0.38 }
    }

    static func marimba(_ midi: Double, _ dur: Double) -> [Float] {
        let f = Osc.hz(midi), n = Osc.samples(0.6)
        return (0..<n).map { i in
            let t = Double(i) / rate
            return Osc.sine(f * t) * Float(exp(-t * 7)) * 0.7 + Osc.sine(f * 3.93 * t) * Float(exp(-t * 22)) * 0.28 + Osc.sine(f * 9.5 * t) * Float(exp(-t * 60)) * 0.12
        }
    }

    static func bass(_ midi: Double, _ dur: Double, edge: Double = 0.3) -> [Float] {
        let f = Osc.hz(midi), n = Osc.samples(dur + 0.08)
        var saw = saws(midi, dur, voices: 1, detune: 0, cutoff: 300 + 900 * edge, sweep: 1600 * edge, attack: 0.004, release: 0.08)
        for i in 0..<min(n, saw.count) {
            let t = Double(i) / rate
            saw[i] = saw[i] * Float(edge) * 1.2 + Osc.sine(f * t) * 0.72 * Float(exp(-t * 0.8))
        }
        shape(&saw, attack: 0.004, hold: dur, release: 0.07)
        return saw
    }

    /// 息を含んだ笛のような旋律音
    static func flute(_ midi: Double, _ dur: Double, breath: Double = 0.12) -> [Float] {
        let f = Osc.hz(midi), n = Osc.samples(dur + 0.25)
        let air = Osc.lowpass(Osc.noise(n, seed: UInt64(midi * 3))) { _ in f * 2.2 }
        var phase = 0.0
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / rate
            let vib = 1 + 0.006 * Double(Osc.sine(t * 5.2)) * min(1, t * 2.2) - 0.03 * exp(-t * 28)
            phase += f * vib / rate
            out[i] = Osc.sine(phase) * 0.62 + Osc.sine(phase * 2) * 0.14 + Osc.sine(phase * 3) * 0.05 + air[i] * Float(breath)
        }
        shape(&out, attack: 0.06, hold: dur, release: 0.2)
        return out
    }

    // MARK: 打楽器

    static func kick(_ punch: Double = 1, decay: Double = 6) -> [Float] {
        var phase = 0.0
        return (0..<Osc.samples(0.5)).map { i in
            let t = Double(i) / rate
            phase += (46 + 120 * punch * exp(-t * 32)) / rate
            return Osc.sine(phase) * Float(exp(-t * decay)) + (i < 90 ? Float(1 - Double(i) / 90) * 0.18 * Float(punch) : 0)
        }
    }
    static func snare(_ tone: Double = 190, noise: Double = 1, decay: Double = 15) -> [Float] {
        let n = Osc.samples(0.35), air = Osc.highpass(Osc.noise(n, seed: 9), 1400)
        return (0..<n).map { i in
            let t = Double(i) / rate
            return air[i] * Float(exp(-t * decay) * 0.6 * noise) + Osc.sine(tone * t) * Float(exp(-t * 24)) * 0.55
        }
    }
    static func clap() -> [Float] {
        let n = Osc.samples(0.3), air = Osc.highpass(Osc.lowpass(Osc.noise(n, seed: 12)) { _ in 6500 }, 900)
        return (0..<n).map { i in
            let t = Double(i) / rate
            let burst = [0.0, 0.011, 0.023].map { d in t >= d ? exp(-(t - d) * 130) : 0 }.max()!
            return air[i] * Float(max(burst, t > 0.03 ? exp(-(t - 0.03) * 17) * 0.75 : 0)) * 1.1
        }
    }
    static func hat(open: Bool = false) -> [Float] {
        let n = Osc.samples(open ? 0.32 : 0.07), air = Osc.highpass(Osc.highpass(Osc.noise(n, seed: 5), 7500), 5500)
        return (0..<n).map { air[$0] * Float(exp(-Double($0) / rate * (open ? 11 : 65))) * 0.75 }
    }
    static func shaker() -> [Float] {
        let n = Osc.samples(0.11), air = Osc.highpass(Osc.noise(n, seed: 15), 4800)
        return (0..<n).map { let t = Double($0) / rate; return air[$0] * Float(min(1, t * 45) * exp(-max(0, t - 0.022) * 38)) * 0.5 }
    }
    static func crash() -> [Float] {
        let n = Osc.samples(2.4), air = Osc.highpass(Osc.noise(n, seed: 21), 3200)
        return (0..<n).map { air[$0] * Float(exp(-Double($0) / rate * 2.1)) * 0.5 }
    }
    static func tom(_ hz: Double, decay: Double = 6) -> [Float] {
        var phase = 0.0
        let n = Osc.samples(0.9), skin = Osc.lowpass(Osc.noise(n, seed: 33)) { _ in 900 }
        return (0..<n).map { i in
            let t = Double(i) / rate
            phase += hz * (1 + 0.6 * exp(-t * 26)) / rate
            return Osc.sine(phase) * Float(exp(-t * decay)) * 0.9 + skin[i] * Float(exp(-t * 34)) * 0.8
        }
    }
    static func sleigh() -> [Float] {
        let n = Osc.samples(0.22)
        var out = [Float](repeating: 0, count: n)
        for f in [5200.0, 6900, 8300, 9700] {
            for i in 0..<n { let t = Double(i) / rate; out[i] += Osc.sine(f * t + Double(Osc.sine(t * 31)) * 0.1) * Float(exp(-t * 19)) * 0.09 }
        }
        return out
    }
    static func riser(_ dur: Double) -> [Float] {
        let n = Osc.samples(dur)
        let air = Osc.lowpass(Osc.noise(n, seed: 77)) { t in 300 + 9000 * pow(t / dur, 2.2) }
        return (0..<n).map { let u = Double($0) / Double(n); return air[$0] * Float(pow(u, 2)) * 0.9 }
    }

    static func shape(_ x: inout [Float], attack: Double, hold: Double, release: Double) {
        let a = Osc.samples(attack), h = Osc.samples(hold), r = Osc.samples(release)
        for i in x.indices {
            if i < a { x[i] *= Float(i) / Float(a) }
            if i > h { x[i] *= max(0, 1 - Float(i - h) / Float(r)) }
        }
    }
}

// MARK: - 残響

struct Reverb {
    static func process(_ input: StereoBuffer, room: Float = 0.82, damp: Float = 0.35) -> StereoBuffer {
        var out = input
        out.l = channel(input.l, offset: 0, room: room, damp: damp)
        out.r = channel(input.r, offset: 23, room: room, damp: damp)
        return out
    }

    private static func channel(_ x: [Float], offset: Int, room: Float, damp: Float) -> [Float] {
        var out = [Float](repeating: 0, count: x.count)
        for size in [1557, 1617, 1491, 1422, 1277, 1356] {
            var buf = [Float](repeating: 0, count: size + offset), idx = 0, store: Float = 0
            buf.withUnsafeMutableBufferPointer { b in
                for i in x.indices {
                    let y = b[idx]
                    store = y * (1 - damp) + store * damp
                    b[idx] = x[i] * 0.03 + store * room
                    idx += 1; if idx == b.count { idx = 0 }
                    out[i] += y
                }
            }
        }
        for size in [225, 556, 441] {
            var buf = [Float](repeating: 0, count: size + offset), idx = 0
            buf.withUnsafeMutableBufferPointer { b in
                for i in out.indices {
                    let y = b[idx], v = out[i]
                    b[idx] = v + y * 0.5
                    out[i] = y - v
                    idx += 1; if idx == b.count { idx = 0 }
                }
            }
        }
        return out
    }
}
