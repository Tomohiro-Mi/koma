import Foundation

// MARK: - 内蔵 BGM
//
// 動画の長さに合わせて毎回作る。拍の位置が最初から分かっているので、カットをぴったり合わせられる。

public struct MusicStyle: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let mood: String
    public let bpm: Double
}

public struct MusicPlan: Sendable {
    public let bpm: Double
    public let bars: Int
    /// 小節ごとの盛り上がり（0…3）
    public let energy: [Int]
    public var beat: Double { 60 / bpm }
    public var bar: Double { beat * 4 }
    /// 最後の和音が鳴る時刻
    public var finale: Double { Double(bars) * bar }

    public static let tail = 4.2

    public init(bpm: Double, duration: Double) {
        self.bpm = bpm
        let bar = 240 / bpm
        let n = max(2, Int(((duration - Self.tail) / bar).rounded()))
        bars = n
        let intro = n < 10 ? 1 : (n < 28 ? 2 : 4)
        let outro = n < 10 ? 1 : 2
        let middle = max(0, n - intro - outro)
        let block = middle >= 40 ? 8 : 4
        let count = max(1, Int((Double(middle) / Double(block)).rounded(.up)))
        var e = [Int](repeating: 0, count: min(intro, n))
        let cycle = [2, 3, 1, 3]
        for i in 0..<middle {
            // 最後のまとまりは必ずサビにする
            let k = i / block
            e.append(k == count - 1 ? 3 : cycle[k % 4])
        }
        while e.count < n { e.append(1) }
        energy = Array(e.prefix(n))
    }

    /// 盛り上がりが切り替わる時刻（秒）
    public var changes: [Double] {
        (1..<max(1, energy.count)).filter { energy[$0] != energy[$0 - 1] }.map { Double($0) * bar }
    }
}

public enum Music {
    public static let styles: [MusicStyle] = [
        .init(id: "bright", name: "ひだまり", mood: "明るい・軽やか", bpm: 120),
        .init(id: "roadtrip", name: "海沿いの道", mood: "爽快・旅", bpm: 112),
        .init(id: "festival", name: "フェス前夜", mood: "高揚・ダンス", bpm: 126),
        .init(id: "funk", name: "週末グルーヴ", mood: "ノリよく・おしゃれ", bpm: 108),
        .init(id: "city", name: "ネオンの帰り道", mood: "夜・シンセ", bpm: 100),
        .init(id: "lofi", name: "午後のカフェ", mood: "ゆるい・日常", bpm: 82),
        .init(id: "acoustic", name: "つま弾く朝", mood: "素朴・あたたかい", bpm: 96),
        .init(id: "piano", name: "手紙", mood: "しっとり・感動", bpm: 76),
        .init(id: "cinematic", name: "大地", mood: "壮大・映画", bpm: 90),
        .init(id: "ballad", name: "エンドロール", mood: "余韻・締めくくり", bpm: 72),
        .init(id: "snow", name: "雪あかり", mood: "オルゴール・冬", bpm: 88),
        .init(id: "wa", name: "初春", mood: "和風・お正月", bpm: 104),
    ]
    public static func style(_ id: String?) -> MusicStyle? { id.flatMap { id in styles.first { $0.id == id } } }

    public static func beatMap(style: MusicStyle, duration: Double) -> BeatMap { .regular(bpm: style.bpm, duration: duration) }

    public static func render(_ style: MusicStyle, duration: Double, seed: UInt64 = 1) -> StereoBuffer {
        let band = Band(plan: MusicPlan(bpm: style.bpm, duration: duration), duration: duration, seed: seed &* 31 &+ UInt64(style.id.unicodeScalars.reduce(0) { $0 + Int($1.value) }))
        switch style.id {
        case "bright": bright(band)
        case "roadtrip": roadtrip(band)
        case "festival": festival(band)
        case "funk": funk(band)
        case "city": city(band)
        case "lofi": lofi(band)
        case "acoustic": acoustic(band)
        case "piano": piano(band)
        case "cinematic": cinematic(band)
        case "ballad": ballad(band)
        case "snow": snow(band)
        default: wa(band)
        }
        return band.finish()
    }

    // MARK: 各曲

    private static func bright(_ b: Band) {
        let ch = b.chords(key: 60, [(0, .maj), (7, .maj), (9, .min), (5, .maj)])
        let melody = b.melody(key: 72, scale: .major, chords: ch, density: 0.62)
        for bar in b.bars {
            let c = ch[bar.i % 4], e = bar.energy
            for (k, at) in [0.0, 1, 1.5, 2.5, 3, 3.5].enumerated() {
                for (j, n) in c.voicing(around: 64).enumerated() {
                    b.play(.pluck(0.6), n, bar, at + Double(j) * 0.018, 0.7, k == 0 ? 0.34 : 0.24, pan: -0.25, send: 0.15)
                }
            }
            if e >= 1 { b.play(.bass(0.2), c.root - 24, bar, 0, 1.4, 0.5); b.play(.bass(0.2), c.root - 24 + (bar.i % 2 == 0 ? 7 : 0), bar, 2.5, 1.2, 0.42) }
            if e >= 2 {
                b.drum(.kick, bar, [0, 2, 2.5], 0.62); b.drum(.clap, bar, [1, 3], 0.42, send: 0.2)
                b.drum(.shaker, bar, stride(from: 0, to: 4, by: 0.5).map { $0 }, 0.35, pan: 0.3)
            }
            if e >= 3 {
                b.drum(.hat, bar, [0.5, 1.5, 2.5, 3.5], 0.3, pan: -0.2)
                b.line(.bell, melody, bar, 0.36, send: 0.35)
                b.line(.flute, melody, bar, 0.13, octave: 0, send: 0.4)
                for n in c.voicing(around: 60) { b.play(.pad(1500), n, bar, 0, 4, 0.05, send: 0.3) }
            } else if e == 1 { b.line(.bell, melody, bar, 0.2, send: 0.4) }
            b.fills(bar, crash: 0.28)
        }
        b.ending(ch[0], [(.pluck(0.6), 0.32), (.bell, 0.2)], bass: .bass(0.2))
    }

    private static func roadtrip(_ b: Band) {
        let ch = b.chords(key: 62, [(5, .maj), (7, .maj), (9, .min), (0, .maj)])
        let melody = b.melody(key: 74, scale: .pentatonic, chords: ch, density: 0.55)
        for bar in b.bars {
            let c = ch[bar.i % 4], e = bar.energy, v = c.voicing(around: 66)
            let pattern = [0, 0.75, 1.5, 2, 2.75, 3.5]
            for (k, at) in pattern.enumerated() {
                for n in v { b.play(.marimba, n + (k % 2 == 1 ? 12 : 0), bar, at, 0.4, 0.2, pan: k % 2 == 0 ? -0.3 : 0.3, send: 0.25, pump: true) }
            }
            if e >= 1 { for n in v { b.play(.pad(900 + Double(e) * 500), n - 12, bar, 0, 4, 0.09, send: 0.3, pump: true) } }
            if e >= 2 {
                b.drum(.kick, bar, [0, 1, 2, 3], 0.66); b.drum(.clap, bar, [1, 3], 0.34, send: 0.25)
                b.drum(.openHat, bar, [0.5, 1.5, 2.5, 3.5], 0.2, pan: 0.15)
                for at in [0.5, 1.5, 2.5, 3.25] { b.play(.bass(0.35), c.root - 24, bar, at, 0.42, 0.5, pump: true) }
            }
            if e >= 3 {
                b.drum(.shaker, bar, stride(from: 0, to: 4, by: 0.25).map { $0 }, 0.22, pan: -0.3)
                b.line(.flute, melody, bar, 0.3, send: 0.45); b.line(.marimba, melody, bar, 0.3, send: 0.3)
            }
            b.fills(bar, crash: 0.3)
        }
        b.ending(ch[3], [(.marimba, 0.4), (.pad(1800), 0.12)], bass: .bass(0.3))
    }

    private static func festival(_ b: Band) {
        let ch = b.chords(key: 57, [(0, .min), (8, .maj), (3, .maj), (10, .maj)])
        let melody = b.melody(key: 69, scale: .minor, chords: ch, density: 0.7)
        for bar in b.bars {
            let c = ch[bar.i % 4], e = bar.energy, v = c.voicing(around: 62)
            for n in v { b.play(.pad(e == 0 ? 700 : 1300), n, bar, 0, 4, 0.1, send: 0.35, pump: e >= 2) }
            if e == 0 || e == 1 { b.line(.saw(2600), melody, bar, 0.17, send: 0.5) }
            if e >= 2 {
                b.drum(.kick, bar, [0, 1, 2, 3], 0.8)
                b.drum(.clap, bar, [1, 3], 0.4, send: 0.2); b.drum(.openHat, bar, [0.5, 1.5, 2.5, 3.5], 0.26)
                for at in stride(from: 0.0, to: 4, by: 0.5) where at.truncatingRemainder(dividingBy: 1) != 0 { b.play(.bass(0.8), c.root - 24, bar, at, 0.4, 0.5, pump: true) }
            }
            if e >= 3 {
                for at in [0, 0.75, 1.5, 2.5, 3.25] { for n in v + [v[0] + 12] { b.play(.stab(5200), n, bar, at, 0.45, 0.17, send: 0.25, pump: true) } }
                b.line(.saw(4200), melody, bar, 0.16, octave: 1, send: 0.35)
                b.drum(.hat, bar, stride(from: 0, to: 4, by: 0.25).map { $0 }, 0.16, pan: 0.2)
            }
            b.fills(bar, crash: 0.42, riser: true)
        }
        b.ending(ch[0], [(.stab(4500), 0.2), (.pad(1500), 0.14)], bass: .bass(0.8))
    }

    private static func funk(_ b: Band) {
        let ch = b.chords(key: 62, [(0, .min7), (5, .dom7), (0, .min7), (5, .dom7), (8, .maj7), (7, .min7), (3, .maj7), (5, .dom7)])
        let melody = b.melody(key: 74, scale: .minorPentatonic, chords: ch, density: 0.5)
        for bar in b.bars {
            let c = ch[bar.i % ch.count], e = bar.energy, v = c.voicing(around: 65)
            for (at, len) in [(0.0, 0.2), (0.75, 0.15), (1.5, 0.3), (2.75, 0.15), (3.5, 0.2)] { for n in v { b.play(.epiano, n, bar, at, len, 0.16, pan: 0.2, send: 0.12) } }
            if e >= 1 {
                for (at, off, len) in [(0.0, 0.0, 0.4), (0.75, 0, 0.15), (1.25, 12, 0.15), (1.75, 10, 0.2), (2.5, 0, 0.3), (3.25, 7, 0.2), (3.5, 10, 0.3)] {
                    b.play(.bass(0.6), c.root - 24 + off, bar, at, len, 0.56)
                }
            }
            if e >= 2 {
                b.drum(.kick, bar, [0, 0.75, 2.5], 0.68); b.drum(.snare, bar, [1, 3], 0.42, send: 0.1); b.drum(.snare, bar, [1.75, 3.75], 0.09)
                b.drum(.hat, bar, stride(from: 0, to: 4, by: 0.25).map { $0 }, 0.2, pan: -0.2)
            }
            if e >= 3 { b.drum(.clap, bar, [1, 3], 0.3, send: 0.2); b.line(.stab(3000), melody, bar, 0.17, send: 0.3); for at in [1.0, 3.0] { for n in v { b.play(.pluck(0.9), n + 12, bar, at + 0.5, 0.12, 0.13, pan: -0.4) } } }
            b.fills(bar, crash: 0.26)
        }
        b.ending(ch[0], [(.epiano, 0.26)], bass: .bass(0.5))
    }

    private static func city(_ b: Band) {
        let ch = b.chords(key: 64, [(8, .maj7), (10, .maj), (0, .min7), (3, .maj)])
        let melody = b.melody(key: 76, scale: .minor, chords: ch, density: 0.45)
        for bar in b.bars {
            let c = ch[bar.i % 4], e = bar.energy, v = c.voicing(around: 62)
            for n in v { b.play(.pad(1100 + Double(e) * 350), n, bar, 0, 4, 0.1, send: 0.35) }
            let arp = (v + [v[0] + 12, v[1] + 12]).sorted()
            for k in 0..<16 { b.play(.stab(1600 + Double(e) * 500), arp[[0, 2, 4, 2, 1, 3, 4, 3][k % 8] % arp.count] + 12, bar, Double(k) * 0.25, 0.18, 0.09, pan: k % 2 == 0 ? -0.5 : 0.5, send: 0.3) }
            if e >= 1 { for k in 0..<8 { b.play(.bass(0.7), c.root - 24 + (k == 7 ? 12 : 0), bar, Double(k) * 0.5, 0.4, 0.46) } }
            if e >= 2 { b.drum(.kick, bar, [0, 2], 0.74); b.drum(.snare, bar, [1, 3], 0.52, send: 0.45); b.drum(.hat, bar, [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5], 0.22, pan: 0.2) }
            if e >= 3 { b.line(.saw(3200), melody, bar, 0.2, send: 0.5); b.drum(.kick, bar, [2.5], 0.5) }
            b.fills(bar, crash: 0.3, toms: true)
        }
        b.ending(ch[2], [(.pad(1600), 0.16), (.stab(2500), 0.12)], bass: .bass(0.6))
    }

    private static func lofi(_ b: Band) {
        b.swing = 0.16
        let ch = b.chords(key: 65, [(2, .min7), (7, .dom7), (0, .maj7), (9, .min7)])
        let melody = b.melody(key: 77, scale: .pentatonic, chords: ch, density: 0.38)
        for bar in b.bars {
            let c = ch[bar.i % 4], e = bar.energy, v = c.voicing(around: 62)
            for (j, n) in v.enumerated() {
                b.play(.epiano, n, bar, Double(j) * 0.03, 1.8, 0.24, pan: -0.15, send: 0.25)
                b.play(.epiano, n, bar, 2.5 + Double(j) * 0.02, 1.1, 0.17, pan: -0.15, send: 0.25)
            }
            if e >= 1 { b.play(.bass(0.08), c.root - 24, bar, 0, 1.6, 0.6); b.play(.bass(0.08), c.root - 24 + 7, bar, 2.5, 1, 0.48) }
            if e >= 2 { b.drum(.softKick, bar, bar.i % 2 == 0 ? [0, 2.5] : [0, 1.5, 2.5], 0.66); b.drum(.rim, bar, [1, 3], 0.34, send: 0.12); b.drum(.hat, bar, stride(from: 0, to: 4, by: 0.5).map { $0 }, 0.13, pan: 0.25) }
            if e >= 3 || e == 1 { b.line(.pianoSoft, melody, bar, e == 3 ? 0.36 : 0.22, send: 0.4) }
        }
        b.vinyl(0.02)
        b.ending(ch[2], [(.epiano, 0.3)], bass: .bass(0.08))
    }

    private static func acoustic(_ b: Band) {
        let ch = b.chords(key: 55, [(0, .maj), (9, .min), (5, .add9), (7, .maj)])
        let melody = b.melody(key: 79, scale: .major, chords: ch, density: 0.42)
        for bar in b.bars {
            let c = ch[bar.i % 4], e = bar.energy
            let v = c.voicing(around: 62) + [c.voicing(around: 62)[0] + 12]
            b.play(.pluck(0.35), c.root - 12, bar, 0, 1.8, 0.42, send: 0.12); b.play(.pluck(0.35), c.root - 12 + 7, bar, 2, 1.8, 0.34, send: 0.12)
            for (k, at) in [0.5, 1, 1.5, 2.5, 3, 3.5].enumerated() { b.play(.pluck(0.45), v[[1, 2, 3, 1, 3, 2][k] % v.count], bar, at, 1.2, 0.3, pan: k % 2 == 0 ? -0.3 : 0.25, send: 0.18) }
            if e >= 2 { b.drum(.shaker, bar, stride(from: 0, to: 4, by: 0.5).map { $0 }, 0.28, pan: 0.3); b.drum(.softKick, bar, [0, 2], 0.46); b.play(.bass(0.1), c.root - 12, bar, 0, 3.4, 0.3) }
            if e >= 3 {
                b.drum(.rim, bar, [1, 3], 0.26, send: 0.2); b.line(.flute, melody, bar, 0.26, send: 0.4)
                for n in c.voicing(around: 60) { b.play(.pad(1200), n, bar, 0, 4, 0.06, send: 0.3) }
            } else if e == 1 { b.line(.bell, melody, bar, 0.16, send: 0.5) }
        }
        b.ending(ch[0], [(.pluck(0.45), 0.34)], bass: .pluck(0.35))
    }

    private static func piano(_ b: Band) {
        let ch = b.chords(key: 60, [(5, .maj7), (7, .maj), (4, .min7), (9, .min), (5, .maj7), (7, .maj), (0, .maj), (0, .maj)])
        let melody = b.melody(key: 76, scale: .major, chords: ch, density: 0.42)
        for bar in b.bars {
            let c = ch[bar.i % 8], e = bar.energy, v = c.voicing(around: 59)
            b.play(.piano, c.root - 24, bar, 0, 3.8, 0.4, send: 0.25)
            let arp = [c.root - 12, v[1], v[2], v[1] + 12, v[2], v[1], v[2], v[1]]
            for k in 0..<(e == 0 ? 4 : 8) { b.play(.piano, arp[k], bar, Double(k) * (e == 0 ? 1 : 0.5), 1, 0.23, pan: -0.15, send: 0.3) }
            b.line(.piano, melody, bar, 0.42 + Double(e) * 0.04, pan: 0.12, send: 0.4)
            if e >= 2 { for n in v { b.play(.pad(900), n, bar, 0, 4, 0.07, send: 0.5) } }
            if e >= 3 { b.line(.strings, melody, bar, 0.1, send: 0.5); b.play(.pad(600), c.root - 12, bar, 0, 4, 0.12, send: 0.4) }
        }
        b.ending(ch[6], [(.piano, 0.36)], bass: .piano)
    }

    private static func cinematic(_ b: Band) {
        let ch = b.chords(key: 62, [(0, .min), (8, .maj), (3, .maj), (10, .maj)])
        let melody = b.melody(key: 74, scale: .minor, chords: ch, density: 0.32)
        for bar in b.bars {
            let c = ch[bar.i % 4], e = bar.energy, v = c.voicing(around: 60)
            for n in v { b.play(.strings, n, bar, 0, 4, 0.09 + Double(e) * 0.02, send: 0.45) }
            b.play(.pad(500), c.root - 24, bar, 0, 4, 0.2, send: 0.2)
            if e >= 1 { for k in 0..<8 { b.play(.staccato, v[[0, 2, 1, 2, 0, 2, 1, 2][k]] + (e >= 3 ? 12 : 0), bar, Double(k) * 0.5, 0.2, 0.17, pan: 0.3, send: 0.3) } }
            if e >= 2 { b.drum(.taiko, bar, [0, 1.5, 2, 3], 0.6, send: 0.3); for k in 0..<16 { b.play(.staccato, c.root - 12, bar, Double(k) * 0.25, 0.12, k % 4 == 0 ? 0.2 : 0.11, pan: -0.35, send: 0.2) } }
            if e >= 3 { b.drum(.taiko, bar, [0.5, 2.5, 3.5], 0.42, send: 0.3); b.line(.horn, melody, bar, 0.3, octave: -1, send: 0.45); b.line(.strings, melody, bar, 0.2, send: 0.45) } else { b.line(.piano, melody, bar, 0.34, send: 0.5) }
            b.fills(bar, crash: 0.4, riser: true)
        }
        b.drumHit(.taiko, at: b.plan.finale, 0.9, send: 0.5)
        b.ending(ch[0], [(.strings, 0.22), (.horn, 0.14)], bass: .pad(500))
    }

    private static func ballad(_ b: Band) {
        let ch = b.chords(key: 58, [(0, .maj), (4, .min7), (9, .min7), (5, .maj7), (2, .min7), (7, .dom7), (0, .maj), (7, .maj)])
        let melody = b.melody(key: 74, scale: .major, chords: ch, density: 0.4)
        for bar in b.bars {
            let c = ch[bar.i % 8], e = bar.energy, v = c.voicing(around: 60)
            for (k, at) in [0.0, 1, 2, 3].enumerated() { for n in v { b.play(.piano, n, bar, at, 0.95, k == 0 ? 0.2 : 0.14, send: 0.3) } }
            b.play(.piano, c.root - 24, bar, 0, 3.6, 0.32, send: 0.2)
            if e >= 1 { b.line(e >= 3 ? .strings : .piano, melody, bar, e >= 3 ? 0.22 : 0.38, send: 0.45) }
            if e >= 2 { b.drum(.softKick, bar, [0, 2, 2.5], 0.55); b.drum(.snare, bar, [1, 3], 0.24, send: 0.45); b.drum(.hat, bar, stride(from: 0, to: 4, by: 0.5).map { $0 }, 0.12); b.play(.bass(0.15), c.root - 24, bar, 0, 3.8, 0.42) }
            if e >= 3 { for n in v { b.play(.pad(1500), n, bar, 0, 4, 0.08, send: 0.4) }; b.line(.piano, melody, bar, 0.3, octave: 1, send: 0.45) }
            b.fills(bar, crash: 0.24)
        }
        b.ending(ch[0], [(.piano, 0.32), (.pad(1200), 0.1)], bass: .piano)
    }

    private static func snow(_ b: Band) {
        let ch = b.chords(key: 67, [(0, .maj7), (9, .min7), (5, .maj7), (7, .maj)])
        let melody = b.melody(key: 79, scale: .major, chords: ch, density: 0.55)
        for bar in b.bars {
            let c = ch[bar.i % 4], e = bar.energy, v = c.voicing(around: 67)
            for k in 0..<8 { b.play(.musicBox, v[[0, 1, 2, 1, 2, 1, 2, 1][k] % v.count] + 12, bar, Double(k) * 0.5, 0.5, 0.17, pan: k % 2 == 0 ? -0.35 : 0.35, send: 0.45) }
            b.line(.musicBox, melody, bar, 0.36, octave: 1, send: 0.45)
            for n in v { b.play(.pad(900), n - 12, bar, 0, 4, 0.07, send: 0.45) }
            if e >= 2 { b.drum(.sleigh, bar, [0, 1, 2, 3], 0.6, send: 0.25); b.drum(.sleigh, bar, [0.5, 1.5, 2.5, 3.5], 0.3, send: 0.2); b.play(.bass(0.05), c.root - 24, bar, 0, 3.5, 0.4) }
            if e >= 3 { b.line(.flute, melody, bar, 0.14, send: 0.5); b.drum(.softKick, bar, [0, 2], 0.42) }
        }
        b.ending(ch[0], [(.musicBox, 0.36), (.pad(900), 0.1)], bass: .bass(0.05))
    }

    private static func wa(_ b: Band) {
        let ch = b.chords(key: 62, [(0, .sus), (5, .sus), (7, .sus), (0, .sus)])
        let melody = b.melody(key: 74, scale: .yo, chords: ch, density: 0.6)
        for bar in b.bars {
            let c = ch[bar.i % 4], e = bar.energy, v = c.voicing(around: 62)
            b.line(.koto, melody, bar, 0.44, pan: 0.1, send: 0.3)
            for (k, at) in [0.0, 1.5, 2, 3.5].enumerated() { b.play(.koto, v[k % v.count], bar, at, 1.4, 0.26, pan: -0.3, send: 0.25) }
            if e >= 1 { b.play(.koto, c.root - 12, bar, 0, 3, 0.36, send: 0.2) }
            if e >= 2 { b.drum(.taiko, bar, bar.i % 4 == 3 ? [0, 1, 2, 2.5, 3, 3.25, 3.5, 3.75] : [0, 1.5, 2, 3], 0.55, send: 0.3); b.drum(.rim, bar, [0.5, 1, 2.5, 3.5], 0.22, pan: 0.4, send: 0.2) }
            if e >= 3 { b.line(.flute, melody, bar, 0.26, octave: 1, send: 0.5); for n in v { b.play(.pad(800), n - 12, bar, 0, 4, 0.06, send: 0.4) } }
        }
        b.drumHit(.taiko, at: b.plan.finale, 0.85, send: 0.5)
        b.ending(ch[0], [(.koto, 0.4)], bass: .koto)
    }
}

// MARK: - 演奏

private struct Chord {
    enum Quality { case maj, min, maj7, min7, dom7, add9, sus }
    let root: Double
    let quality: Quality
    var intervals: [Double] {
        switch quality {
        case .maj: [0, 4, 7]
        case .min: [0, 3, 7]
        case .maj7: [0, 4, 7, 11]
        case .min7: [0, 3, 7, 10]
        case .dom7: [0, 4, 7, 10]
        case .add9: [0, 4, 7, 14]
        case .sus: [0, 5, 7]
        }
    }
    var tones: Set<Int> { Set(intervals.map { (Int(root + $0) % 12 + 12) % 12 }) }
    /// 中心の近くに集めて、和音どうしのつながりを滑らかにする
    func voicing(around center: Double) -> [Double] {
        intervals.map { i in
            var n = root + i
            while n > center + 6 { n -= 12 }
            while n < center - 6 { n += 12 }
            return n
        }.sorted()
    }
}

private enum Scale {
    case major, minor, pentatonic, minorPentatonic, yo
    var steps: [Int] {
        switch self {
        case .major: [0, 2, 4, 5, 7, 9, 11]
        case .minor: [0, 2, 3, 5, 7, 8, 10]
        case .pentatonic: [0, 2, 4, 7, 9]
        case .minorPentatonic: [0, 3, 5, 7, 10]
        case .yo: [0, 2, 5, 7, 9]
        }
    }
}

private enum Voice: Hashable {
    case piano, pianoSoft, epiano, bell, musicBox, marimba, flute, strings, staccato, horn, koto
    case pluck(Double), bass(Double), pad(Double), stab(Double), saw(Double)

    func make(_ n: Double, _ d: Double) -> [Float] {
        switch self {
        case .piano: Instrument.piano(n, d)
        case .pianoSoft: Instrument.piano(n, d, bright: 0.42)
        case .epiano: Instrument.epiano(n, d)
        case .bell: Instrument.bell(n, d)
        case .musicBox: Instrument.bell(n, d, box: true)
        case .marimba: Instrument.marimba(n, d)
        case .flute: Instrument.flute(n, d)
        case .strings: Instrument.saws(n, d, voices: 5, detune: 0.09, cutoff: 2600, attack: 0.22, release: 0.7)
        case .staccato: Instrument.saws(n, d, voices: 3, detune: 0.08, cutoff: 1800, sweep: 2600, attack: 0.012, release: 0.16)
        case .horn: Instrument.saws(n, d, voices: 3, detune: 0.05, cutoff: 850, sweep: 900, attack: 0.09, release: 0.35)
        case .koto: Instrument.pluck(n, d, damp: 0.95, seed: 4)
        case .pluck(let x): Instrument.pluck(n, d, damp: x)
        case .bass(let x): Instrument.bass(n, d, edge: x)
        case .pad(let c): Instrument.saws(n, d, voices: 5, detune: 0.13, cutoff: c, attack: 0.45, release: 0.9)
        case .stab(let c): Instrument.saws(n, d, voices: 5, detune: 0.16, cutoff: c * 0.5, sweep: c, attack: 0.005, release: 0.14)
        case .saw(let c): Instrument.saws(n, d, voices: 3, detune: 0.07, cutoff: c, sweep: 1200, attack: 0.02, release: 0.2)
        }
    }
}

private enum Drum: Hashable {
    case kick, softKick, snare, rim, clap, hat, openHat, shaker, crash, taiko, sleigh, tomHigh, tomLow
    func make() -> [Float] {
        switch self {
        case .kick: Instrument.kick()
        case .softKick: Instrument.kick(0.5, decay: 8)
        case .snare: Instrument.snare()
        case .rim: Instrument.snare(420, noise: 0.45, decay: 30)
        case .clap: Instrument.clap()
        case .hat: Instrument.hat()
        case .openHat: Instrument.hat(open: true)
        case .shaker: Instrument.shaker()
        case .crash: Instrument.crash()
        case .taiko: Instrument.tom(72, decay: 5)
        case .sleigh: Instrument.sleigh()
        case .tomHigh: Instrument.tom(150, decay: 9)
        case .tomLow: Instrument.tom(95, decay: 8)
        }
    }
}

private final class Band {
    struct Bar { let i: Int; let energy: Int; let isLast: Bool; let next: Int }
    struct Note { let at: Double; let length: Double; let pitch: Double; let accent: Double }
    private struct Key: Hashable { let voice: Voice; let note: Double; let length: Int }

    let plan: MusicPlan
    var swing = 0.0
    private var dry: StereoBuffer
    private var pumped: StereoBuffer
    private var send: StereoBuffer
    private var notes: [Key: [Float]] = [:]
    private var drums: [Drum: [Float]] = [:]
    private var kicks: [Double] = []
    private var rng: SeededRandom

    init(plan: MusicPlan, duration: Double, seed: UInt64) {
        self.plan = plan
        dry = StereoBuffer(seconds: duration)
        pumped = dry; send = dry
        rng = SeededRandom(seed)
    }

    var bars: [Bar] {
        plan.energy.enumerated().map { i, e in
            Bar(i: i, energy: e, isLast: i == plan.bars - 1, next: i + 1 < plan.bars ? plan.energy[i + 1] : 0)
        }
    }

    func chords(key: Double, _ list: [(Double, Chord.Quality)]) -> [Chord] { list.map { Chord(root: key + $0.0, quality: $0.1) } }

    private func time(_ bar: Int, _ beat: Double) -> Double {
        let half = beat * 2
        let off = abs(half - half.rounded()) < 0.05 && Int(half.rounded()) % 2 == 1 ? swing * 0.5 : 0
        return (Double(bar) * 4 + beat + off) * plan.beat
    }

    func play(_ v: Voice, _ note: Double, _ bar: Bar, _ at: Double, _ beats: Double, _ gain: Double, pan: Double = 0, send s: Double = 0, pump: Bool = false) {
        hit(v, note, time(bar.i, at), beats * plan.beat, gain, pan: pan, send: s, pump: pump)
    }

    private func hit(_ v: Voice, _ note: Double, _ t: Double, _ seconds: Double, _ gain: Double, pan: Double, send s: Double, pump: Bool) {
        let key = Key(voice: v, note: note, length: Int(seconds * 100))
        let wave: [Float]
        if let w = notes[key] { wave = w } else { wave = v.make(note, seconds); notes[key] = wave }
        let human = 1 + (rng.unit() - 0.5) * 0.1
        if pump { pumped.mix(wave, at: t, gain: gain * human, pan: pan) } else { dry.mix(wave, at: t, gain: gain * human, pan: pan) }
        if s > 0 { send.mix(wave, at: t, gain: gain * s, pan: pan) }
    }

    func drum(_ d: Drum, _ bar: Bar, _ beats: [Double], _ gain: Double, pan: Double = 0, send s: Double = 0) {
        for b in beats {
            let t = time(bar.i, b)
            if d == .kick { kicks.append(t) }
            drumHit(d, at: t, gain * (1 + (rng.unit() - 0.5) * 0.16), pan: pan, send: s)
        }
    }

    func drumHit(_ d: Drum, at t: Double, _ gain: Double, pan: Double = 0, send s: Double = 0) {
        let wave = drums[d] ?? d.make()
        drums[d] = wave
        dry.mix(wave, at: t, gain: gain, pan: pan)
        if s > 0 { send.mix(wave, at: t, gain: gain * s, pan: pan) }
    }

    /// 場面の変わり目に合いの手を入れる
    func fills(_ bar: Bar, crash: Double, riser: Bool = false, toms: Bool = false) {
        if bar.i > 0, plan.energy[bar.i - 1] < bar.energy, bar.energy >= 2 { drumHit(.crash, at: time(bar.i, 0), crash, send: 0.2) }
        guard bar.next > bar.energy || (bar.isLast && bar.energy >= 2) else { return }
        if riser { dry.mix(Instrument.riser(plan.bar), at: time(bar.i, 0), gain: 0.28) }
        if bar.energy >= 2 || toms {
            for (k, at) in [2.5, 3, 3.25, 3.5, 3.75].enumerated() { drumHit(k < 3 ? .tomHigh : .tomLow, at: time(bar.i, at), 0.3, pan: Double(k) * 0.2 - 0.4, send: 0.15) }
        } else {
            for k in 0..<8 { drumHit(.snare, at: time(bar.i, 2 + Double(k) * 0.25), 0.06 + Double(k) * 0.03, send: 0.15) }
        }
    }

    /// 4小節（または和音の一巡）で一区切りの旋律を作る。前半の動機を後半でもう一度使う。
    func melody(key: Double, scale: Scale, chords: [Chord], density: Double) -> [[Note]] {
        let patterns: [[Double]] = [[0, 1, 1.5, 2.5, 3], [0, 0.5, 1.5, 2, 3], [0, 1.5, 2, 3.5], [0.5, 1, 2, 2.5, 3], [0, 2, 3], [0, 0.75, 1.5, 2.5]]
        let pool = patterns.filter { Double($0.count) <= 2.5 + density * 4 && Double($0.count) >= density * 5 }
        let choices = pool.isEmpty ? patterns : pool
        let rhythmA = choices.randomElement(using: &rng)!, rhythmB = choices.randomElement(using: &rng)!
        var ladder: [Double] = []
        for octave in -1...1 {
            for step in scale.steps { ladder.append(key + Double(step + octave * 12)) }
        }
        ladder = ladder.filter { abs($0 - key) <= 12 }.sorted()
        var steps: [Int] = (0..<12).map { _ in [-2, -1, -1, 1, 1, 2, 0, 3].randomElement(using: &rng)! }
        steps[0] = 0
        var index = ladder.firstIndex { $0 >= key } ?? 0
        var out: [[Note]] = []
        for (bar, chord) in chords.enumerated() {
            let last = bar == chords.count - 1
            let rhythm = last ? [0, 1.5] : (bar % 2 == 0 ? rhythmA : rhythmB)
            var notes: [Note] = []
            for (k, at) in rhythm.enumerated() {
                index = (index + steps[(k + (bar % 2) * 5) % steps.count]).clamped(to: 1...(ladder.count - 2))
                if at.truncatingRemainder(dividingBy: 2) == 0 || last {
                    // 強拍は和音の音に寄せる
                    let here = index
                    let fits: [Int] = ladder.indices.filter { (i: Int) -> Bool in chord.tones.contains(Int(ladder[i]) % 12) }
                    index = fits.min { (a: Int, b: Int) -> Bool in abs(a - here) < abs(b - here) } ?? here
                }
                let end = k + 1 < rhythm.count ? rhythm[k + 1] : 4
                notes.append(Note(at: at, length: min(end - at, last ? 2.5 : 1.8) * 0.94, pitch: ladder[index], accent: at == 0 ? 1.1 : (k % 2 == 0 ? 1 : 0.85)))
            }
            // 高く離れすぎたら中央へ戻す
            if abs(ladder[index] - key) > 9 { index += ladder[index] > key ? -2 : 2 }
            out.append(notes)
        }
        return out
    }

    func line(_ v: Voice, _ melody: [[Note]], _ bar: Bar, _ gain: Double, octave: Int = 0, pan: Double = 0, send s: Double = 0) {
        for n in melody[bar.i % melody.count] { play(v, n.pitch + Double(octave * 12), bar, n.at, n.length, gain * n.accent, pan: pan, send: s) }
    }

    func ending(_ c: Chord, _ voices: [(Voice, Double)], bass: Voice) {
        let t = plan.finale
        for (v, g) in voices {
            for (j, n) in (c.voicing(around: 62) + [c.root + (c.root < 62 ? 12 : 0)]).enumerated() { hit(v, n, t + Double(j) * 0.03, 3.4, g, pan: Double(j) * 0.2 - 0.3, send: 0.4, pump: false) }
        }
        hit(bass, c.root - 24, t, 3, 0.45, pan: 0, send: 0.1, pump: false)
        drumHit(.crash, at: t, 0.12, send: 0.2)
    }

    func vinyl(_ gain: Double) {
        let n = dry.count
        var hiss = Osc.lowpass(Osc.noise(n, seed: 3)) { _ in 1800 }
        for _ in 0..<Int(dry.seconds * 7) {
            let at = Int(rng.unit() * Double(n - 60))
            let a = Float(rng.range(0.4, 3))
            for k in 0..<40 { hiss[at + k] += a * Float(exp(-Double(k) * 0.16)) * (k % 2 == 0 ? 1 : -1) }
        }
        dry.mix(hiss, at: 0, gain: gain)
    }

    func finish() -> StereoBuffer {
        if !kicks.isEmpty {
            // キックに合わせて伴奏をへこませる
            let release = 0.26
            var g = [Float](repeating: 1, count: pumped.count)
            for t in Set(kicks) {
                let s = Int(t * StereoBuffer.rate)
                for i in 0..<Int(release * StereoBuffer.rate) where s + i < g.count { g[s + i] = min(g[s + i], 0.28 + 0.72 * Float(pow(Double(i) / (release * StereoBuffer.rate), 1.4))) }
            }
            for i in g.indices { pumped.l[i] *= g[i]; pumped.r[i] *= g[i] }
        }
        var mix = dry
        mix.add(pumped)
        mix.add(Reverb.process(send), gain: 0.9)
        mix.master()
        mix.fade(in: 0.01, out: 0.9)
        return mix
    }
}

// MARK: - 効果音

public enum SoundEffects {
    public static let all: [CatalogEntry] = [
        .init("whoosh", "シュッ", "動き", 0.5), .init("swish", "ヒュッ（短い）", "動き", 0.25), .init("whooshLong", "ゴォーッ", "動き", 1.2),
        .init("riser", "せり上がり", "動き", 2), .init("rewind", "巻き戻し", "動き", 0.9),
        .init("impact", "ドン", "強調", 1.6), .init("boom", "ズーン", "強調", 2.6), .init("taiko", "太鼓", "強調", 1), .init("tada", "じゃじゃーん", "強調", 1.8),
        .init("drumroll", "ドラムロール", "強調", 2.2),
        .init("pop", "ポン", "かわいい", 0.15), .init("bubble", "ポコッ", "かわいい", 0.2), .init("sparkle", "キラキラ", "かわいい", 1.4), .init("bell", "チーン", "かわいい", 2),
        .init("coin", "コイン", "かわいい", 0.6), .init("correct", "ピンポン", "かわいい", 1), .init("wrong", "ブブー", "かわいい", 0.8),
        .init("shutter", "シャッター", "機械", 0.25), .init("click", "カチッ", "機械", 0.06), .init("typing", "タイプ音", "機械", 1), .init("beep", "カウント音", "機械", 0.15),
        .init("glitch", "ジジッ", "機械", 0.5), .init("tapeStop", "テープ停止", "機械", 0.8),
    ]

    public static func render(_ id: String) -> StereoBuffer? {
        guard let entry = all.first(where: { $0.id == id }) else { return nil }
        let d = entry.value, rate = StereoBuffer.rate, n = Osc.samples(d)
        var out = StereoBuffer(seconds: d + 0.05)
        func sweep(_ from: Double, _ to: Double, peak: Double = 0.45, seed: UInt64 = 40) -> [Float] {
            let air = Osc.highpass(Osc.lowpass(Osc.noise(n, seed: seed)) { t in from + (to - from) * sin(min(1, t / d) * .pi) }, 180)
            return (0..<n).map { i in
                let u = Double(i) / Double(n)
                return air[i] * Float(u < peak ? pow(u / peak, 2) : pow(1 - (u - peak) / (1 - peak), 1.6))
            }
        }
        /// 時刻 t（秒）から波形を作る。型推論を軽くするため、式はここに集めず各ケースで段階的に計算する。
        func tone(_ length: Double, _ body: (Double) -> Double) -> [Float] {
            let count = Osc.samples(length)
            var x = [Float](repeating: 0, count: count)
            for i in 0..<count { x[i] = Float(body(Double(i) / rate)) }
            return x
        }
        /// 周波数が動く正弦波
        func glide(_ hz: @escaping (Double) -> Double, _ amp: @escaping (Double) -> Double) -> [Float] {
            var phase = 0.0
            return tone(d) { t in
                phase += hz(t) / rate
                return Double(Osc.sine(phase)) * amp(t)
            }
        }
        func burst(_ length: Double, decay: Double, cutoff: Double, seed: UInt64) -> [Float] {
            let air = Osc.highpass(Osc.noise(Osc.samples(length), seed: seed), cutoff)
            return tone(length) { t in Double(air[min(air.count - 1, Int(t * rate))]) * exp(-t * decay) }
        }
        var wet = 0.0
        switch id {
        case "whoosh": out.mix(sweep(400, 6500), at: 0, gain: 1.4)
        case "swish": out.mix(sweep(1200, 9500, peak: 0.35), at: 0, gain: 1.3)
        case "whooshLong":
            out.mix(sweep(120, 2600, peak: 0.6), at: 0, gain: 1.6)
            wet = 0.3
        case "riser":
            out.mix(Instrument.riser(d), at: 0, gain: 1)
            out.mix(glide({ 180 * pow(2, $0 / d * 2.6) }, { 0.25 * pow($0 / d, 2) }), at: 0, gain: 1)
        case "rewind":
            let air = Osc.noise(n, seed: 8)
            out.mix(tone(d) { t in
                let flutter = Double(Osc.sine(t * 24))
                let pitch = t * (700 + 900 * t / d) + 3 * flutter
                let body = Double(Osc.sine(pitch)) * 0.4 + Double(air[min(n - 1, Int(t * rate))]) * 0.14
                return body * (0.6 + 0.4 * flutter)
            }, at: 0, gain: 0.8)
        case "impact":
            out.mix(Instrument.tom(58, decay: 3.4), at: 0, gain: 1.2)
            out.mix(Instrument.snare(90, noise: 0.7, decay: 9), at: 0, gain: 0.6)
            wet = 0.5
        case "boom":
            out.mix(glide({ 34 + 48 * exp(-$0 * 5) }, { exp(-$0 * 1.6) }), at: 0, gain: 1.3)
            out.mix(Instrument.crash(), at: 0, gain: 0.12)
            wet = 0.4
        case "taiko":
            out.mix(Instrument.tom(72, decay: 4.5), at: 0, gain: 1.2)
            wet = 0.4
        case "tada":
            let chord: [Double] = [60, 64, 67, 72, 76]
            for (t, len) in [(0.0, 0.14), (0.18, 1.1)] {
                for m in chord {
                    let wave = Instrument.saws(m, len, voices: 3, detune: 0.07, cutoff: 2200, sweep: 2500, attack: 0.012, release: 0.3)
                    out.mix(wave, at: t, gain: 0.3)
                }
            }
            out.mix(Instrument.crash(), at: 0.18, gain: 0.35)
            wet = 0.3
        case "drumroll":
            var t = 0.0
            while t < d - 0.35 {
                out.mix(Instrument.snare(200, noise: 0.8, decay: 26), at: t, gain: 0.16 + 0.3 * t / d)
                t += 0.045
            }
            out.mix(Instrument.crash(), at: d - 0.32, gain: 0.7)
            out.mix(Instrument.kick(), at: d - 0.32, gain: 0.9)
        case "pop": out.mix(glide({ 380 + 900 * $0 / d }, { exp(-$0 * 26) }), at: 0, gain: 0.9)
        case "bubble": out.mix(glide({ 240 + 1500 * pow($0 / d, 2) }, { sin(min(1, $0 / d) * .pi) }), at: 0, gain: 0.8)
        case "sparkle":
            let scale: [Double] = [96, 100, 103, 108, 107, 112]
            for (k, m) in scale.enumerated() {
                out.mix(Instrument.bell(m, 0.3, box: true), at: Double(k) * 0.075, gain: 0.4, pan: Double(k) * 0.3 - 0.75)
            }
            wet = 0.5
        case "bell":
            out.mix(Instrument.bell(88, 1.2), at: 0, gain: 0.9)
            wet = 0.3
        case "coin":
            out.mix(Instrument.bell(83, 0.05, box: true), at: 0, gain: 0.6)
            out.mix(Instrument.bell(88, 0.3, box: true), at: 0.075, gain: 0.8)
        case "correct":
            out.mix(Instrument.bell(88, 0.2, box: true), at: 0, gain: 0.8)
            out.mix(Instrument.bell(84, 0.5, box: true), at: 0.24, gain: 0.8)
            wet = 0.2
        case "wrong":
            for t in [0.0, 0.3] {
                for m in [46.0, 47.0] {
                    out.mix(Instrument.saws(m, 0.2, voices: 2, detune: 0.1, cutoff: 1800, attack: 0.005, release: 0.05), at: t, gain: 0.6)
                }
            }
        case "shutter":
            for (k, g) in [0.9, 0.5, 0.8].enumerated() {
                out.mix(burst(0.03, decay: 170, cutoff: 1800, seed: UInt64(k * 55 + 3)), at: Double(k) * 0.055, gain: g)
            }
        case "click": out.mix(burst(d, decay: 260, cutoff: 2500, seed: 2), at: 0, gain: 1)
        case "typing":
            var g = SeededRandom(5)
            var t = 0.0
            while t < d - 0.05 {
                out.mix(burst(0.03, decay: 200, cutoff: 1500, seed: g.next() % 1000), at: t, gain: g.range(0.4, 0.8))
                t += g.range(0.07, 0.14)
            }
        case "beep": out.mix(tone(d) { t in Double(Osc.sine(t * 1000)) * min(1, (d - t) * 110) }, at: 0, gain: 0.6)
        case "glitch":
            var g = SeededRandom(17)
            var t = 0.0
            while t < d - 0.04 {
                let len = g.range(0.01, 0.05), f = g.range(90, 3800)
                let square = tone(len) { Osc.sine($0 * f) > 0 ? 0.5 : -0.5 }
                out.mix(square, at: t, gain: g.range(0.1, 0.6), pan: g.range(-1, 1))
                t += len + g.range(0, 0.03)
            }
        case "tapeStop":
            let hz: (Double) -> Double = { 420 * pow(max(0, 1 - $0 / d), 1.8) }
            let amp: (Double) -> Double = { 0.4 * (1 - $0 / d * 0.6) }
            out.mix(glide(hz, amp), at: 0, gain: 0.9)
            out.mix(glide({ hz($0) * 1.5 }, amp), at: 0, gain: 0.55)
        default: return nil
        }
        if wet > 0 { out.add(Reverb.process(out), gain: Float(wet)) }
        out.master(peak: 0.8, drive: 0.9)
        out.fade(in: 0.001, out: min(0.05, d * 0.2))
        return out
    }
}
