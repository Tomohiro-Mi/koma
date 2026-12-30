import Foundation

/// 空の 8 レーンから作る 4/4 拍子のパターン。各小節は 16 ステップ。
public struct BeatPattern: Codable, Equatable, Sendable {
    public enum Sound: String, CaseIterable, Codable, Sendable {
        case kick, snare, clap, hat, openHat, bass, piano, keys, pluck, bell, marimba, synth
        public var label: String {
            switch self {
            case .kick: "キック"
            case .snare: "スネア"
            case .clap: "クラップ"
            case .hat: "ハイハット"
            case .openHat: "オープン HH"
            case .bass: "ベース"
            case .piano: "ピアノ"
            case .keys: "エレピ"
            case .pluck: "プラック"
            case .bell: "ベル"
            case .marimba: "マリンバ"
            case .synth: "シンセ"
            }
        }
        var drum: Int? {
            switch self {
            case .kick: 36
            case .snare: 38
            case .clap: 39
            case .hat: 42
            case .openHat: 46
            default: nil
            }
        }
        public var pitched: Bool { drum == nil }
        var program: Int {
            switch self {
            case .bass: 33
            case .keys: 4
            case .pluck: 25
            case .bell: 10
            case .marimba: 12
            case .synth: 81
            default: 0
            }
        }
        func samples(note: Int, duration: Double) -> [Float] {
            let midi = Double(note)
            switch self {
            case .kick: return Instrument.kick()
            case .snare: return Instrument.snare()
            case .clap: return Instrument.clap()
            case .hat: return Instrument.hat()
            case .openHat: return Instrument.hat(open: true)
            case .bass: return Instrument.bass(midi, duration)
            case .piano: return Instrument.piano(midi, duration)
            case .keys: return Instrument.epiano(midi, duration)
            case .pluck: return Instrument.pluck(midi, duration)
            case .bell: return Instrument.bell(midi, duration)
            case .marimba: return Instrument.marimba(midi, duration)
            case .synth: return Instrument.saws(midi, duration)
            }
        }
    }

    public struct Lane: Codable, Equatable, Sendable {
        public var sound: Sound, pitch: Int
        public var steps = [UInt8](repeating: 0, count: 64)
        /// 0 は行の基本音。以前保存したパターンや打楽器だけの場合は配列を持たない。
        public private(set) var notes: [UInt8]?
        public func note(at step: Int) -> Int {
            guard let notes, notes.indices.contains(step), notes[step] != 0 else { return pitch }
            return Int(notes[step])
        }

        public mutating func setNote(_ note: Int?, strength: UInt8, at step: Int) {
            guard (0..<64).contains(step), steps.count == 64 else { return }
            steps[step] = min(strength, 127)
            if notes == nil && (note == nil || strength == 0) { return }
            var values = notes ?? Array(repeating: UInt8(0), count: 64)
            guard values.count == 64 else { return }
            values[step] = strength == 0 ? 0 : UInt8(note?.clamped(to: 24...96) ?? 0)
            notes = values.contains(where: { $0 != 0 }) ? values : nil
        }

        public var muted = false
        public var level = 0.8
        public init(_ s: Sound, _ note: Int = 60) { sound = s; pitch = note }
    }

    public var bpm = 120, bars = 1, loops = 1
    public var swing = 0.0
    public var lanes = [Lane(.kick), Lane(.snare), Lane(.hat), Lane(.clap),
                        Lane(.bass, 36), Lane(.keys, 60), Lane(.pluck, 64), Lane(.bell, 67)]
    public init() {}

    public var count: Int { 16 * bars.clamped(to: 1...4) }
    public var cycle: Double { 240 * Double(bars.clamped(to: 1...4)) / Double(bpm.clamped(to: 40...240)) }
    public var duration: Double { cycle * Double(loops.clamped(to: 1...32)) }
    public var isEmpty: Bool { !lanes.contains { !$0.muted && $0.level > 0 && $0.steps.prefix(count).contains { $0 > 0 } } }
    public var valid: Bool {
        (40...240).contains(bpm) && (1...4).contains(bars) && (1...32).contains(loops) && (0...0.48).contains(swing)
        && lanes.count == 8 && lanes.allSatisfy { (24...96).contains($0.pitch) && (0...1).contains($0.level) &&
            $0.steps.count == 64 && $0.steps.allSatisfy { $0 < 128 }
            && ($0.notes.map { notes in notes.count == 64 && notes.allSatisfy { $0 == 0 || (24...96).contains($0) } } ?? true) }
    }
    public func stepTime(_ step: Int) -> Double {
        (Double(step) + (step.isMultiple(of: 2) ? 0 : swing.clamped(to: 0...0.48))) * cycle / Double(count)
    }
    public func step(at seconds: Double) -> Int {
        let t = max(0, seconds).truncatingRemainder(dividingBy: cycle)
        let i = min(count - 1, Int(t / cycle * Double(count)))
        return t < stepTime(i) ? max(0, i-1) : i
    }
    public static func pitchName(_ midi: Int) -> String {
        let v = midi.clamped(to: 0...127)
        return ["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"][v % 12] + String(v / 12 - 1)
    }
    public mutating func copyBar(_ index: Int, to target: Int) {
        guard (0..<4).contains(index), (0..<4).contains(target), valid else { return }
        for i in lanes.indices {
            let source = lanes[i]
            for n in 0..<16 {
                let step = index*16+n
                let note = source.notes.map { Int($0[step]) } ?? 0
                lanes[i].setNote(note == 0 ? nil : note, strength: source.steps[step], at: target*16+n)
            }
        }
        bars = max(bars, target+1)
    }
    public mutating func clearBar(_ index: Int) {
        guard (0..<4).contains(index), valid else { return }
        for i in lanes.indices {
            for n in 0..<16 { lanes[i].setNote(nil, strength: 0, at: index*16+n) }
        }
    }

    /// 1 周だけを合成。反復は音声ファイルへのストリーム書き込みで行う。
    public func renderCycle() throws -> StereoBuffer {
        guard valid else { throw CocoaError(.fileReadCorruptFile) }
        var buffer = StereoBuffer(seconds: cycle)
        for lane in lanes where !lane.muted && lane.level > 0 && lane.steps.prefix(count).contains(where: { $0 > 0 }) {
            try Task.checkCancellation()
            var cache: [Int: [Float]] = [:]
            for step in 0..<count where lane.steps[step] > 0 {
                let note = lane.sound.pitched ? lane.note(at: step) : lane.pitch
                let samples = cache[note] ?? lane.sound.samples(note: note, duration: min(0.6, cycle / Double(count) * 1.45))
                cache[note] = samples
                let strength = Double(lane.steps[step]) / 127
                let gain = lane.level * strength * (lane.sound == .hat || lane.sound == .openHat ? 0.30 : 0.66)
                buffer.mix(samples, at: stepTime(step), gain: gain)
            }
        }
        // 小さな音だけのときにも指定した強弱を維持する。
        for i in buffer.l.indices {
            buffer.l[i] = tanh(buffer.l[i]); buffer.r[i] = tanh(buffer.r[i])
        }
        buffer.fade(in: 0.0005, out: 0.009)
        return buffer
    }

    /// SMF 0。打楽器はチャンネル 10、各音程レーンは独立チャンネル。音色は GM の近い楽器へ割り当てる。
    public func midi() throws -> Data {
        guard valid else { throw CocoaError(.fileWriteUnknown) }
        var track = Data()
        let tempo = Int((60_000_000 / Double(bpm)).rounded())
        track.append(contentsOf: [0, 0xFF, 0x51, 3, UInt8(tempo>>16), UInt8((tempo>>8)&255), UInt8(tempo&255)])
        track.append(contentsOf: [0, 0xFF, 0x58, 4, 4, 2, 24, 8])
        for (i, lane) in lanes.enumerated() where lane.sound.pitched {
            track.append(contentsOf: [0, 0xC0 | UInt8(i), UInt8(lane.sound.program)])
        }
        func delta(_ n: Int) {
            var n = n
            var bytes: [UInt8] = [UInt8(n & 127)]
            while n > 127 { n >>= 7; bytes.append(UInt8(n & 127) | 128) }
            track.append(contentsOf: bytes.reversed())
        }
        var tick = 0
        for j in 0..<(count*loops) {
            let start = j*120 + (j.isMultiple(of: 2) ? 0 : Int((swing*120).rounded()))
            let next = (j+1)*120 + (j.isMultiple(of: 2) ? Int((swing*120).rounded()) : 0)
            let off = start + max(1, (next-start)*4/5)
            for opcode in [0x90, 0x80] {
                let t = opcode == 0x90 ? start : off
                for (i, lane) in lanes.enumerated() where !lane.muted && lane.level > 0 && lane.steps[j%count] > 0 {
                    let status = opcode | (lane.sound.pitched ? i : 9)
                    let velocity = max(1, Int((Double(lane.steps[j%count])*lane.level).rounded()))
                    delta(t-tick); tick = t
                    track.append(contentsOf: [UInt8(status), UInt8(lane.sound.drum ?? lane.note(at: j%count)), opcode == 0x90 ? UInt8(velocity) : 0])
                }
            }
        }
        delta(count*loops*120-tick); track.append(contentsOf: [0xFF, 0x2F, 0])
        var result = Data("MThd".utf8)
        result.append(contentsOf: [0,0,0,6, 0,0, 0,1, 1,0xE0])
        result.append(Data("MTrk".utf8))
        var n = UInt32(track.count).bigEndian
        withUnsafeBytes(of: &n) { result.append(contentsOf: $0) }
        result.append(track)
        return result
    }
}
