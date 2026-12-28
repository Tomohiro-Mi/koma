import Foundation

// MARK: - トーンカーブ

public struct ToneCurve: Codable, Equatable, Hashable, Sendable {
    public struct Point: Codable, Equatable, Hashable, Sendable {
        public var x: Double, y: Double
        public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    }
    public static let line = [Point(0, 0), Point(1, 1)]
    /// 隣の点との、横方向のいちばん狭い間隔
    public static let gap = 0.015

    /// 左から順に並んだ点。まっすぐなら空にしておき、無補正と同じ値になるようにする。
    public private(set) var points: [Point] = []
    public init() {}
    public init(_ pairs: [(Double, Double)]) { set(pairs.map { Point($0.0, $0.1) }) }

    public var isIdentity: Bool { points.isEmpty }
    /// 画面に出す点（まっすぐなら両端の2つ）
    public var shown: [Point] { points.isEmpty ? Self.line : points }

    public mutating func set(_ list: [Point]) {
        let sorted = list.filter { $0.x.isFinite && $0.y.isFinite }.map { Point($0.x.clamped(to: 0...1), $0.y.clamped(to: 0...1)) }.sorted { $0.x < $1.x }
        let isStraight = sorted.count < 2 || (sorted.allSatisfy { abs($0.x - $0.y) < 0.002 } && sorted[0].x < 0.002 && sorted[sorted.count - 1].x > 0.998)
        points = isStraight ? [] : sorted
    }
    /// 点を足して、その番号を返す。近くに点があるときや多すぎるときは足さない。
    public mutating func insert(_ p: Point) -> Int? {
        var list = shown
        guard list.count < 16, !list.contains(where: { abs($0.x - p.x) < Self.gap }), p.x > list[0].x, p.x < list[list.count - 1].x else { return nil }
        let at = list.firstIndex { $0.x > p.x }!
        list.insert(Point(p.x, p.y.clamped(to: 0...1)), at: at); points = list
        return at
    }
    /// 隣の点を追い越さない範囲で動かす
    public mutating func move(_ i: Int, to p: Point) {
        var list = shown
        guard list.indices.contains(i) else { return }
        let lo = i == 0 ? 0 : list[i - 1].x + Self.gap, hi = i == list.count - 1 ? 1 : list[i + 1].x - Self.gap
        list[i] = Point(p.x.clamped(to: min(lo, hi)...max(lo, hi)), p.y.clamped(to: 0...1)); points = list
    }
    /// 両端の点は消せない
    public mutating func remove(_ i: Int) {
        var list = shown
        guard i > 0, i < list.count - 1 else { return }
        list.remove(at: i); set(list)
    }

    /// 点の間を、行き過ぎのない滑らかな曲線（単調3次補間）で結ぶ
    public func sampler() -> @Sendable (Double) -> Double {
        let p = shown.sorted { $0.x < $1.x }.reduce(into: [Point]()) { if let l = $0.last, $1.x - l.x < 1e-6 { $0[$0.count - 1] = $1 } else { $0.append($1) } }
        guard !points.isEmpty, p.count > 1 else { return { $0 } }
        let n = p.count, h = (0..<(n - 1)).map { p[$0 + 1].x - p[$0].x }, d = (0..<(n - 1)).map { (p[$0 + 1].y - p[$0].y) / h[$0] }
        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]; m[n - 1] = d[n - 2]
        for i in 1..<max(1, n - 1) where d[i - 1] * d[i] > 0 {
            let a = 2 * h[i] + h[i - 1], b = h[i] + 2 * h[i - 1]
            m[i] = (a + b) / (a / d[i - 1] + b / d[i])
        }
        let slopes = m
        return { x in
            if x <= p[0].x { return p[0].y }
            if x >= p[n - 1].x { return p[n - 1].y }
            let i = p.lastIndex { $0.x <= x }!, t = (x - p[i].x) / h[i], u = 1 - t
            let y = p[i].y * (1 + 2 * t) * u * u + slopes[i] * h[i] * t * u * u + p[i + 1].y * t * t * (3 - 2 * t) - slopes[i + 1] * h[i] * t * t * u
            return y.clamped(to: 0...1)
        }
    }
}

public struct ToneCurves: Codable, Equatable, Hashable, Sendable {
    public enum Channel: String, CaseIterable, Sendable {
        case all, red, green, blue
        public var label: String { switch self { case .all: "全体"; case .red: "赤"; case .green: "緑"; case .blue: "青" } }
    }
    public var all = ToneCurve(), red = ToneCurve(), green = ToneCurve(), blue = ToneCurve()
    public init() {}
    public init(all: ToneCurve = .init(), red: ToneCurve = .init(), green: ToneCurve = .init(), blue: ToneCurve = .init()) { self.all = all; self.red = red; self.green = green; self.blue = blue }
    public var isIdentity: Bool { all.isIdentity && red.isIdentity && green.isIdentity && blue.isIdentity }
    public subscript(c: Channel) -> ToneCurve {
        get { switch c { case .all: all; case .red: red; case .green: green; case .blue: blue } }
        set { switch c { case .all: all = newValue; case .red: red = newValue; case .green: green = newValue; case .blue: blue = newValue } }
    }
    /// 全体のカーブを通したあとに各色のカーブを通した、赤・緑・青の対応表
    public func table(_ n: Int = 256) -> [SIMD3<Float>] {
        let a = all.sampler(), r = red.sampler(), g = green.sampler(), b = blue.sampler()
        return (0..<n).map { let v = a(Double($0) / Double(n - 1)); return SIMD3(Float(r(v)), Float(g(v)), Float(b(v))) }
    }
}

// MARK: - 特定の色だけの調整

public enum ColorBand: Int, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, aqua, blue, purple, pink
    public var id: Int { rawValue }
    public var label: String { ["赤", "橙", "黄", "緑", "水色", "青", "紫", "桃"][rawValue] }
    /// 受け持つ色相の中心（度）。空は「青」、草木は「緑」、肌は「橙」に入りやすい並びにする。
    public static let centers: [Float] = [0, 28, 55, 110, 180, 220, 270, 322, 360]
    public var center: Double { Double(Self.centers[rawValue]) }

    /// 色相から、もっとも強く効く範囲を選ぶ。色味がほとんどなければ nil。
    public static func nearest(_ c: RGBA) -> ColorBand? {
        let v = SIMD3(Float(c.r), Float(c.g), Float(c.b)), top = v.max()
        guard top > 0.04, (top - v.min()) / top > 0.08 else { return nil }
        let w = ColorMath.weights(ColorMath.hue(v))
        return ColorBand(rawValue: w.1 > 0.5 ? (w.0 + 1) % 8 : w.0)
    }
}

public struct ColorBands: Codable, Equatable, Hashable, Sendable {
    /// いずれも -1…1。色合いは ±1 で隣の色のあたりまで回る。
    public struct Shift: Codable, Equatable, Hashable, Sendable {
        public var hue = 0.0, saturation = 0.0, lightness = 0.0
        public init(_ hue: Double = 0, _ saturation: Double = 0, _ lightness: Double = 0) { self.hue = hue; self.saturation = saturation; self.lightness = lightness }
    }
    /// 8色ぶん。すべて 0 なら空にしておく。
    private var values: [Shift] = []
    public init() {}
    public init(_ pairs: [ColorBand: Shift]) { for (b, s) in pairs { self[b] = s } }
    public var isIdentity: Bool { values.allSatisfy { $0 == Shift() } }
    public subscript(b: ColorBand) -> Shift {
        get { values.indices.contains(b.rawValue) ? values[b.rawValue] : Shift() }
        set {
            if values.count != 8 { values = (0..<8).map { values.indices.contains($0) ? values[$0] : Shift() } }
            values[b.rawValue] = newValue
            if isIdentity { values = [] }
        }
    }
}

// MARK: - 描画と同じ計算

/// 描画用カーネル（grade、bands）と同じ色の計算。絵を描かずに結果を見積もるために使う。
public struct ColorMath: Sendable {
    public typealias RGB = SIMD3<Float>
    private let c: ColorAdjust
    private let light: Float, tone: RGB, gain: RGB, lift: RGB, power: RGB
    private let curve: [RGB]
    private let shifts: [ColorBands.Shift]

    public init(_ c: ColorAdjust) {
        self.c = c
        let t = Float(c.temperature), g = Float(c.tint)
        light = exp2(Float(c.exposure) * 1.6)
        tone = RGB((1 + t * 0.22) * (1 + g * 0.06), 1 + t * 0.015 - g * 0.10, (1 - t * 0.24) * (1 + g * 0.06))
        gain = 1 + RGB(Float(c.gainR), Float(c.gainG), Float(c.gainB)) * 0.8
        lift = RGB(Float(c.liftR), Float(c.liftG), Float(c.liftB)) * 0.6
        let m = 1 + RGB(Float(c.gammaR), Float(c.gammaG), Float(c.gammaB)) * 0.8
        power = RGB(1 / max(0.2, m.x), 1 / max(0.2, m.y), 1 / max(0.2, m.z))
        curve = c.curves.isIdentity ? [] : c.curves.table()
        shifts = c.bands.isIdentity ? [] : ColorBand.allCases.map { c.bands[$0] }
    }

    public static func luma(_ c: RGB) -> Float { c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722 }
    private static func step(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
    private static func clip(_ c: RGB) -> RGB { c.clamped(lowerBound: .zero, upperBound: .one) }

    /// 色相（0…360度）
    public static func hue(_ c: RGB) -> Float {
        let top = c.max(), d = top - c.min()
        if d < 1e-5 { return 0 }
        let h = top == c.x ? (c.y - c.z) / d : (top == c.y ? (c.z - c.x) / d + 2 : (c.x - c.y) / d + 4)
        return h < 0 ? h * 60 + 360 : h * 60
    }
    /// 手前側の範囲の番号と、次の範囲へどれだけ寄っているか
    static func weights(_ h: Float) -> (Int, Float) {
        let at = ColorBand.centers
        var i = 0
        while i < 7, h >= at[i + 1] { i += 1 }
        return (i, step(at[i], at[i + 1], h))
    }

    private static func turn(_ c: RGB, _ a: Float) -> RGB {
        let k = Float(0.57735), s = sin(a), cross = RGB(k * (c.z - c.y), k * (c.x - c.z), k * (c.y - c.x)), dot = k * (c.x + c.y + c.z)
        return c * cos(a) + cross * s + k * dot * (1 - cos(a))
    }

    private func banded(_ v: RGB) -> RGB {
        let (i, t) = Self.weights(Self.hue(v)), a = shifts[i], b = shifts[(i + 1) % 8]
        let mix = { (x: Double, y: Double) in Float(x) * (1 - t) + Float(y) * t }
        let turned = mix(a.hue, b.hue), s = mix(a.saturation, b.saturation), light = mix(a.lightness, b.lightness)
        var c = v
        let l = Self.luma(c), top = c.max(), vivid = top > 0 ? (top - c.min()) / top : 0
        if turned != 0 { c = Self.turn(c, turned * 30 * .pi / 180); c += l - Self.luma(c) }
        c = RGB(repeating: l) + (c - l) * (1 + s * (s > 0 ? 1.2 : 1))
        c *= 1 + light * (light > 0 ? 0.8 : 0.7) * Self.step(0.04, 0.3, vivid)
        // あふれた色は、明るさを保ったまま彩度を下げて収める
        let m = min(max(Self.luma(c), 0), 1), hi = c.max(), lo = c.min()
        if hi > 1 { c = RGB(repeating: m) + (c - m) * ((1 - m) / max(1e-5, hi - m)) }
        if lo < 0 { c = RGB(repeating: m) + (c - m) * (m / max(1e-5, m - lo)) }
        return c
    }

    public func callAsFunction(_ input: RGB) -> RGB {
        var v = input * light * tone
        var l = Self.luma(v)
        let hi = Self.step(0.45, 1, l), lo = 1 - Self.step(0, 0.5, l)
        v += v * hi * Float(c.highlights) * 0.45
        v += (v * 0.9 + 0.045) * lo * Float(c.shadows) * 0.85
        let k = Float(c.contrast)
        if k >= 0 {
            let x = Self.clip(v), s = x * x * (3 - 2 * x), a = min(k * 1.6, 1)
            v = v * (1 - a) + s * a
            v = (v - 0.5) * (1 + k * 0.28) + 0.5
        } else { v = (v - 0.5) * (1 + k * 0.75) + 0.5 }
        v = pointwiseMax(v, .zero)
        l = Self.luma(v)
        let top = v.max(), sat = top > 0 ? (top - v.min()) / top : 0
        let skin = Self.step(0, 0.25, v.x - v.z) * Self.step(0, 0.12, v.x - v.y)
        v = RGB(repeating: l) + (v - l) * (1 + Float(c.saturation) + Float(c.vibrance) * (1 - sat) * (1 - 0.5 * skin))
        v = v * gain + lift * (1 - Self.clip(v))
        v = pointwiseMax(v, .zero)
        if power != .one { v = RGB(pow(v.x, power.x), pow(v.y, power.y), pow(v.z, power.z)) }
        if !curve.isEmpty || !shifts.isEmpty { v = Self.clip(v) }
        if !curve.isEmpty {
            func read(_ x: Float, _ k: Int) -> Float { let p = x * Float(curve.count - 1), i = min(Int(p), curve.count - 2); return curve[i][k] + (curve[i + 1][k] - curve[i][k]) * (p - Float(i)) }
            v = RGB(read(v.x, 0), read(v.y, 1), read(v.z, 2))
        }
        if !shifts.isEmpty { v = banded(v) }
        if c.hue != 0 { v = Self.turn(v, Float(c.hue) * .pi) }
        let f = Float(c.fade)
        return Self.clip(v * (1 - f * 0.42) + f * 0.3)
    }
}

// MARK: - 色の自動合わせ

/// 自動で求めた色合わせ。手で動かす「色の調整」とは別に持つので、強さを変えたり外したりしても手直しは残る。
public struct ColorMatch: Codable, Equatable, Hashable, Sendable {
    public var exposure = 0.0, contrast = 0.0, saturation = 0.0, temperature = 0.0, tint = 0.0
    public var amount = 1.0
    /// 合わせた相手の名前。全体のばらつきをならしたときは空。
    public var source = ""
    public init() {}

    static let fields: [WritableKeyPath<ColorMatch, Double>] = [\.exposure, \.temperature, \.tint, \.contrast, \.saturation]
    public var adjust: ColorAdjust { .make { $0.exposure = exposure; $0.contrast = contrast; $0.saturation = saturation; $0.temperature = temperature; $0.tint = tint } }
    /// 目に見える差がないか
    public var isNegligible: Bool { Self.fields.allSatisfy { abs(self[keyPath: $0]) < 0.01 } }
}

/// 絵の色の傾向
public struct ColorStats: Equatable, Sendable {
    public var brightness = 0.0, contrast = 0.0, saturation = 0.0
    /// 赤と青の差、緑とその他の差。色かぶりを見る。
    public var warmth = 0.0, green = 0.0
    /// 白や灰色に近い所だけで見た色かぶり
    var nearWarmth = 0.0, nearGreen = 0.0
    public init() {}
    static let fields: [WritableKeyPath<ColorStats, Double>] = [\.brightness, \.contrast, \.saturation, \.warmth, \.green]
    /// 差の重み。色かぶりは少しでも目立つので重くする。
    static let weights = [1.0, 0.7, 0.6, 2.2, 2.2]

    public init<S: Sequence>(_ pixels: S) where S.Element == ColorMath.RGB {
        var n: Float = 0, sum: Float = 0, square: Float = 0, chroma: Float = 0, w: Float = 0, warm: Float = 0, leaf: Float = 0, w2: Float = 0, warm2: Float = 0, leaf2: Float = 0
        for c in pixels {
            let l = ColorMath.luma(c), d = c.max() - c.min(), a = c.x - c.z, b = c.y - (c.x + c.z) / 2
            n += 1; sum += l; square += l * l; chroma += d
            // 鮮やかな物に引きずられないよう、色の薄い所を重く見る
            let k = 1 / (0.06 + d)
            w += k; warm += a * k; leaf += b * k
            // 明るさで割って比べ、白や灰色に近い所だけを強く見る
            let scale = 0.5 / (l + 0.08), near = 0.08 + d * scale * 2, k2 = l / (near * near)
            w2 += k2; warm2 += a * scale * k2; leaf2 += b * scale * k2
        }
        guard n > 0 else { return }
        brightness = Double(sum / n); contrast = Double(max(0, square / n - (sum / n) * (sum / n)).squareRoot()); saturation = Double(chroma / n)
        warmth = Double(warm / w); green = Double(leaf / w)
        if w2 > 0 { nearWarmth = Double(warm2 / w2); nearGreen = Double(leaf2 / w2) }
    }

    /// 項目ごとの中央値
    public static func median(_ list: [ColorStats]) -> ColorStats {
        var out = ColorStats()
        guard !list.isEmpty else { return out }
        for f in fields + [\.nearWarmth, \.nearGreen] { let v = list.map { $0[keyPath: f] }.sorted(); out[keyPath: f] = (v[(v.count - 1) / 2] + v[v.count / 2]) / 2 }
        return out
    }
    /// goal へ寄せる。景色の違いからくる差（slack まで）はそのまま残し、外れた分だけを上限つきで引き寄せる。
    /// 夜景や夕焼けまで同じ色にしてしまわないため。
    public func eased(toward goal: ColorStats) -> ColorStats {
        func pull(_ d: Double, slack: Double, limit: Double) -> Double { (d < 0 ? -1 : 1) * limit * tanh(max(0, abs(d) - slack) / limit) }
        // 青い海や黄色い花畑を色かぶりと間違えないよう、2通りの見方が同じ向きのときだけ、小さいほうの分を直す
        func both(_ a: Double, _ b: Double) -> Double { a * b > 0 ? (abs(a) < abs(b) ? a : b) : 0 }
        var out = self
        // 暗くするほうは、雪や雲の白が灰色に沈むので狭くする
        let light = goal.brightness - brightness
        out.brightness += pull(light, slack: 0.04, limit: light < 0 ? 0.03 : 0.10)
        out.contrast += pull(goal.contrast - contrast, slack: 0.05, limit: 0.02)
        out.saturation += pull(goal.saturation - saturation, slack: 0.05, limit: 0.03)
        out.warmth += pull(both(goal.warmth - warmth, goal.nearWarmth - nearWarmth), slack: 0.02, limit: 0.045)
        out.green += pull(both(goal.green - green, goal.nearGreen - nearGreen), slack: 0.01, limit: 0.025)
        return out
    }
}

public enum ColorMatcher {
    /// 補正してよい幅
    public enum Reach: Sendable {
        /// 選んだ1つに合わせるとき / 全体をならすとき
        case full, gentle
        var limits: [Double] { switch self { case .full: [0.7, 0.9, 0.9, 0.6, 0.6]; case .gentle: [0.4, 0.4, 0.3, 0.15, 0.15] } }
    }

    /// 絵の傾向が goal に近づく補正を探す。
    /// base はすでにかかっている色の調整、finish はそのあとにかかる LUT などの変換。
    public static func solve(_ pixels: [ColorMath.RGB], base: ColorAdjust, goal: ColorStats, reach: Reach, finish: ((ColorMath.RGB) -> ColorMath.RGB)? = nil) -> ColorMatch {
        var best = ColorMatch()
        guard !pixels.isEmpty else { return best }
        func loss(_ m: ColorMatch) -> Double {
            let math = ColorMath(base.adding(m.adjust, amount: 1))
            let s = finish.map { f in ColorStats(pixels.lazy.map { f(math($0)) }) } ?? ColorStats(pixels.lazy.map { math($0) })
            let gap = zip(ColorStats.fields, ColorStats.weights).reduce(0) { let d = (s[keyPath: $1.0] - goal[keyPath: $1.0]) * $1.1; return $0 + d * d }
            // 差が同じなら、動かす量が少ないほうを選ぶ
            return gap + 0.0004 * ColorMatch.fields.reduce(0) { $0 + m[keyPath: $1] * m[keyPath: $1] }
        }
        var least = loss(best)
        var step = 0.24
        while step > 0.004 {
            var moved = false
            for (f, limit) in zip(ColorMatch.fields, reach.limits) { for sign in [1.0, -1] {
                var m = best
                m[keyPath: f] = (m[keyPath: f] + step * sign).clamped(to: -limit...limit)
                guard m != best else { continue }
                let l = loss(m)
                if l < least - 1e-9 { least = l; best = m; moved = true; break }
            } }
            if !moved { step /= 2 }
        }
        for f in ColorMatch.fields { best[keyPath: f] = (best[keyPath: f] * 1000).rounded() / 1000 }
        return best
    }
}

// MARK: - ひな形

public struct CurvePreset: Identifiable, Sendable { public let id: String, label: String, curves: ToneCurves }
public struct BandPreset: Identifiable, Sendable { public let id: String, label: String, bands: ColorBands }

public enum ColorPresets {
    public static let curves: [CurvePreset] = [
        .init(id: "crisp", label: "メリハリ", curves: .init(all: .init([(0, 0), (0.25, 0.19), (0.75, 0.82), (1, 1)]))),
        .init(id: "strong", label: "強いメリハリ", curves: .init(all: .init([(0, 0), (0.22, 0.10), (0.5, 0.5), (0.78, 0.90), (1, 1)]))),
        .init(id: "soft", label: "ふんわり", curves: .init(all: .init([(0, 0.07), (0.3, 0.38), (0.7, 0.76), (1, 0.97)]))),
        .init(id: "lift", label: "暗い所を明るく", curves: .init(all: .init([(0, 0), (0.2, 0.30), (0.5, 0.57), (1, 1)]))),
        .init(id: "tame", label: "明るい所を抑える", curves: .init(all: .init([(0, 0), (0.5, 0.48), (0.8, 0.70), (1, 0.90)]))),
        .init(id: "matte", label: "マット", curves: .init(all: .init([(0, 0.11), (0.18, 0.18), (0.6, 0.63), (1, 0.95)]))),
        .init(id: "film", label: "フィルム風", curves: .init(all: .init([(0, 0.05), (0.25, 0.21), (0.75, 0.80), (1, 0.97)]), red: .init([(0, 0), (0.3, 0.28), (0.75, 0.79), (1, 1)]), blue: .init([(0, 0.06), (0.5, 0.5), (1, 0.92)]))),
        .init(id: "cross", label: "クロス現像", curves: .init(red: .init([(0, 0), (0.25, 0.16), (0.75, 0.86), (1, 1)]), green: .init([(0, 0), (0.3, 0.27), (0.75, 0.80), (1, 1)]), blue: .init([(0, 0.13), (0.5, 0.5), (1, 0.86)]))),
        .init(id: "morning", label: "朝の光", curves: .init(all: .init([(0, 0.03), (0.4, 0.48), (1, 1)]), red: .init([(0, 0), (0.5, 0.53), (1, 1)]), blue: .init([(0, 0.02), (0.5, 0.46), (1, 0.93)]))),
        .init(id: "night", label: "夜の青", curves: .init(all: .init([(0, 0), (0.4, 0.34), (1, 0.96)]), red: .init([(0, 0), (0.5, 0.45), (1, 0.97)]), blue: .init([(0, 0.05), (0.5, 0.56), (1, 1)]))),
    ]
    public static let bands: [BandPreset] = [
        .init(id: "sky", label: "空を濃く", bands: .init([.aqua: .init(0.15, 0.25, -0.2), .blue: .init(0, 0.4, -0.35)])),
        .init(id: "skin", label: "肌を明るく", bands: .init([.red: .init(0.1, -0.12, 0.1), .orange: .init(0, -0.12, 0.28)])),
        .init(id: "leaf", label: "緑を鮮やかに", bands: .init([.yellow: .init(0.25, 0.1, 0), .green: .init(0.05, 0.4, 0.05)])),
        .init(id: "autumn", label: "紅葉をこってり", bands: .init([.red: .init(0, 0.35, -0.05), .orange: .init(-0.25, 0.4, 0), .yellow: .init(-0.3, 0.3, 0)])),
        .init(id: "sea", label: "海を透明に", bands: .init([.aqua: .init(0, 0.35, 0.2), .blue: .init(-0.35, 0.2, 0.12)])),
        .init(id: "sunset", label: "夕焼けを赤く", bands: .init([.red: .init(0, 0.3, 0), .orange: .init(-0.35, 0.35, 0), .yellow: .init(-0.35, 0.2, 0), .pink: .init(0.1, 0.25, 0)])),
        .init(id: "sakura", label: "桜を淡く", bands: .init([.red: .init(-0.25, -0.15, 0.2), .purple: .init(0.3, -0.1, 0.15), .pink: .init(0, 0.05, 0.28)])),
        .init(id: "cinema", label: "青緑と橙", bands: .init([.orange: .init(0, 0.25, 0.05), .green: .init(0.5, -0.35, -0.1), .aqua: .init(0, 0.2, -0.05), .blue: .init(-0.6, 0.05, -0.1)])),
        .init(id: "onlyRed", label: "赤だけ残す", bands: .init([.orange: .init(0, -0.75), .yellow: .init(0, -1), .green: .init(0, -1), .aqua: .init(0, -1), .blue: .init(0, -1), .purple: .init(0, -1), .pink: .init(0, -0.4)])),
        .init(id: "onlyBlue", label: "青だけ残す", bands: .init([.red: .init(0, -1), .orange: .init(0, -1), .yellow: .init(0, -1), .green: .init(0, -1), .purple: .init(0, -0.8), .pink: .init(0, -1)])),
    ]
}

public extension Clip {
    /// 手動の調整、フィルター、自動の色合わせを足し合わせた、実際にかける補正
    func look(withFilter: Bool = true, withMatch: Bool = true) -> ColorAdjust {
        var out = color
        if withFilter, let f = Filters.preset(filterID) { out = out.adding(f.color, amount: filterAmount) }
        if withMatch, let m = colorMatch { out = out.adding(m.adjust, amount: m.amount) }
        return out
    }
}
