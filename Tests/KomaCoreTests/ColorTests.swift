import Foundation
import Testing
@testable import KomaCore

/// 色とりどりの画素の並び（毎回同じ）
private func palette(_ n: Int = 900) -> [ColorMath.RGB] {
    var g = SystemSeed(7)
    return (0..<n).map { _ in let l = Float.random(in: 0.08...0.85, using: &g); return ColorMath.RGB((0..<3).map { _ in min(1, max(0, l + Float.random(in: -0.12...0.12, using: &g))) }) }
}
private struct SystemSeed: RandomNumberGenerator {
    var s: UInt64
    init(_ s: UInt64) { self.s = s }
    mutating func next() -> UInt64 { s &+= 0x9E37_79B9_7F4A_7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
}
private func stats(_ p: [ColorMath.RGB], _ c: ColorAdjust = ColorAdjust()) -> ColorStats { let m = ColorMath(c); return ColorStats(p.map { m($0) }) }

@Suite struct ColorTests {
    /// 上がり続ける点を結んだ曲線は、途中で下がったり行き過ぎたりしないこと
    @Test func curvePassesPointsWithoutOvershoot() {
        for list in [[(0.0, 0.0), (0.1, 0.45), (0.12, 0.46), (0.9, 0.5), (1.0, 1.0)], [(0.1, 0.0), (0.5, 0.9), (0.8, 0.9)]] + ColorPresets.curves.map({ $0.curves.all.shown.map { ($0.x, $0.y) } }) {
            let f = ToneCurve(list).sampler()
            for (x, y) in list { #expect(abs(f(x) - y) < 1e-9) }
            var last = -1.0
            for i in 0...500 { let y = f(Double(i) / 500); #expect(y >= last - 1e-9); last = y }
            #expect(f(0) == list[0].1 && f(1) == list.last!.1)
        }
        // 山形でも、置いた点より上へはみ出さない
        let hill = ToneCurve([(0, 0), (0.5, 0.8), (1, 0.1)]).sampler()
        #expect((0...500).allSatisfy { hill(Double($0) / 500) <= 0.8 + 1e-9 })
    }

    @Test func curveEditing() {
        var c = ToneCurve()
        #expect(c.isIdentity && c.shown.count == 2)
        let i = c.insert(.init(0.5, 0.7))
        #expect(i == 1 && c.shown.count == 3)
        #expect(c.insert(.init(0.505, 0.2)) == nil, "近すぎる所には足さない")
        c.move(1, to: .init(2, 2))
        #expect(c.shown[1].x < c.shown[2].x && c.shown[1].y == 1, "隣を追い越さない")
        c.move(0, to: .init(0.2, 0)); #expect(c.shown[0].x == 0.2)
        c.remove(0); #expect(c.shown.count == 3, "端は消せない")
        c.move(0, to: .init(0, 0)); c.remove(1)
        #expect(c.isIdentity, "まっすぐに戻れば無補正になる")
        var full = ToneCurve(); for k in 1..<40 { _ = full.insert(.init(Double(k) / 40, 0.5)) }
        #expect(full.shown.count == 16)
    }

    /// 壊れた並びのファイルでも落ちないこと
    @Test func curveSurvivesBadFiles() throws {
        for json in [#"{"points":[{"x":0.5,"y":0.2}]}"#, #"{"points":[{"x":0.9,"y":1},{"x":0.1,"y":0},{"x":0.1,"y":0.3}]}"#] {
            let f = try JSONDecoder().decode(ToneCurve.self, from: Data(json.utf8)).sampler()
            #expect((0...50).allSatisfy { (0...1).contains(f(Double($0) / 50)) })
        }
    }

    @Test func neutralSettingsChangeNothing() {
        #expect(ColorAdjust().isIdentity)
        var c = ColorAdjust(); c.bands[.blue] = .init(0.3, 0, 0); #expect(!c.isIdentity)
        c.bands[.blue] = .init(); #expect(c.isIdentity, "0 に戻せば無補正と同じになる")
        let m = ColorMath(ColorAdjust())
        for p in palette(200) { #expect((m(p) - p).max() < 1e-4 && (p - m(p)).max() < 1e-4) }
    }

    /// 選んだ色だけが変わり、離れた色と灰色は変わらないこと
    @Test func bandsAreSelective() {
        let colors: [ColorBand: ColorMath.RGB] = Dictionary(uniqueKeysWithValues: ColorBand.allCases.map { b in
            let h = Float(b.center) / 60, x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1), rgb: ColorMath.RGB = [.init(1, x, 0), .init(x, 1, 0), .init(0, 1, x), .init(0, x, 1), .init(x, 0, 1), .init(1, 0, x)][Int(h) % 6]
            return (b, rgb * 0.5 + 0.2)
        })
        for b in ColorBand.allCases {
            #expect(abs(ColorMath.hue(colors[b]!) - Float(b.center)) < 0.5)
            #expect(ColorBand.nearest(RGBA(Double(colors[b]!.x), Double(colors[b]!.y), Double(colors[b]!.z))) == b)
            for s in [ColorBands.Shift(0.5, 0, 0), .init(0, -1, 0), .init(0, 0, 0.6)] {
                var c = ColorAdjust(); c.bands[b] = s
                let m = ColorMath(c), gray = ColorMath.RGB(repeating: 0.5)
                #expect((m(gray) - gray).max() < 1e-5)
                for (other, p) in colors { let d = m(p) - p, size = max(d.max(), -d.min()); if other == b { #expect(size > 0.03, "\(b.label)") } else { #expect(size < 1e-3, "\(b.label) で \(other.label) が変わった") } }
            }
        }
        #expect(ColorBand.nearest(RGBA(0.5, 0.5, 0.51)) == nil)
        // 空と草木が、思った名前の色に入ること
        #expect(ColorBand.nearest(RGBA(hex: "#6FA8DC")) == .blue && ColorBand.nearest(RGBA(hex: "#5E8C3A")) == .green && ColorBand.nearest(RGBA(hex: "#E0AC8A")) == .orange)
    }

    /// 色かぶりと明るさの違う同じ景色を、基準に合わせられること
    @Test func matcherRecoversKnownShift() {
        let p = palette(), goal = stats(p)
        for shift in [ColorAdjust.make { $0.temperature = 0.5; $0.exposure = -0.3 }, .make { $0.temperature = -0.4; $0.tint = 0.4; $0.contrast = -0.2 }, .make { $0.exposure = 0.25; $0.saturation = -0.4 }] {
            let m = ColorMath(shift), off = p.map { m($0) }
            let found = ColorMatcher.solve(off, base: ColorAdjust(), goal: goal, reach: .full)
            let before = stats(off), after = stats(off, found.adjust)
            func gap(_ s: ColorStats) -> Double { zip(ColorStats.fields, ColorStats.weights).reduce(0) { $0 + abs(s[keyPath: $1.0] - goal[keyPath: $1.0]) * $1.1 } }
            #expect(gap(after) < gap(before) * 0.2, "\(gap(before)) → \(gap(after))")
        }
    }

    /// すでに合っているものは動かさず、全体をならすときは大きく変えないこと
    @Test func matcherIsRestrained() {
        let p = palette(), s = stats(p)
        #expect(ColorMatcher.solve(p, base: ColorAdjust(), goal: s, reach: .full).isNegligible)
        let night = p.map { $0 * 0.18 }
        let eased = stats(night).eased(toward: s)
        #expect(eased.brightness < stats(night).brightness + 0.101)
        let m = ColorMatcher.solve(night, base: ColorAdjust(), goal: eased, reach: .gentle)
        #expect(m.exposure > 0 && m.exposure <= 0.4)
        #expect(stats(night, m.adjust).brightness < s.brightness * 0.6, "夜は夜のまま")
    }

    /// 全体をならすとき、白い所が灰色に沈んだり、景色そのものの色を色かぶりと間違えたりしないこと
    @Test func eveningRespectsTheScene() {
        let usual = palette(), goal = stats(usual)
        // 雪景色：明るいままにする
        let snow = usual.map { $0 * 0.15 + 0.85 }, a = ColorMatcher.solve(snow, base: ColorAdjust(), goal: stats(snow).eased(toward: goal), reach: .gentle)
        #expect(ColorMath.luma(ColorMath(a.adjust)(.one)) > 0.93)
        // 白い雲のある黄色い花畑：雲が白いままなので、青くしない
        let field = usual.enumerated().map { i, c in i % 4 == 0 ? ColorMath.RGB(repeating: 0.95) : ColorMath.RGB(c.x, c.y, c.z * 0.25) }
        #expect(stats(field).warmth > goal.warmth + 0.05)
        #expect(abs(stats(field).eased(toward: goal).warmth - stats(field).warmth) < 0.02)
        // 白まで黄色い：色かぶりなので直す
        let lamp = usual.enumerated().map { i, c in (i % 4 == 0 ? ColorMath.RGB(repeating: 0.8) : c) * ColorMath.RGB(1.12, 1, 0.7) }
        let b = ColorMatcher.solve(lamp, base: ColorAdjust(), goal: stats(lamp).eased(toward: goal), reach: .gentle)
        #expect(b.temperature < -0.1)
    }

    @Test func gradingSurvivesSaving() throws {
        var p = Project(name: "色")
        var c = Clip(content: .adjustment, start: 0, duration: 30)
        c.color.curves = ColorPresets.curves[6].curves; c.color.bands = ColorPresets.bands[8].bands
        var m = ColorMatch(); m.exposure = 0.2; m.amount = 0.5; m.source = "海"; c.colorMatch = m
        p.insertInMain([c], at: 0)
        let back = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(back.mainTrack?.clips.first?.color == c.color && back.mainTrack?.clips.first?.colorMatch == m)
        #expect(abs(c.look().exposure - 0.1) < 1e-9 && c.look(withMatch: false).exposure == 0)
    }

    /// この機能が入る前のファイルも開けること
    @Test func filesWithoutGradingOpen() throws {
        var p = Project(name: "昔"); p.insertInMain([Clip(content: .adjustment, start: 0, duration: 30)], at: 0)
        var text = String(decoding: try ProjectFile.encode(p), as: UTF8.self)
        for old in [#""bands":{"values":[]},"#, #""curves":{"all":{"points":[]},"blue":{"points":[]},"green":{"points":[]},"red":{"points":[]}},"#] { #expect(text.contains(old)); text = text.replacingOccurrences(of: old, with: "") }
        #expect(try ProjectFile.decode(Data(text.utf8)).mainTrack?.clips.first?.color == ColorAdjust())
    }

    @Test func presetsDiffer() {
        let p = palette(300)
        let looks = ColorPresets.curves.map { q in ColorMath(.make { $0.curves = q.curves }) } + ColorPresets.bands.map { q in ColorMath(.make { $0.bands = q.bands }) }
        let shown = looks.map { m in p.map { m($0) } }
        for i in shown.indices { for j in 0..<i { #expect(zip(shown[i], shown[j]).map { abs($0.x - $1.x) + abs($0.y - $1.y) + abs($0.z - $1.z) }.reduce(0, +) > 1) } }
        #expect(Set(ColorPresets.curves.map(\.id)).count == ColorPresets.curves.count && Set(ColorPresets.bands.map(\.id)).count == ColorPresets.bands.count)
    }
}
