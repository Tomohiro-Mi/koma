import CoreGraphics
import Foundation

// MARK: - 色

public struct RGBA: Codable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    /// "#RRGGBB" または "#RRGGBBAA"
    public init(hex: String, alpha: Double? = nil) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        let value = UInt64(text, radix: 16) ?? 0
        if text.count == 8 {
            self.init(Double((value >> 24) & 0xFF) / 255, Double((value >> 16) & 0xFF) / 255,
                      Double((value >> 8) & 0xFF) / 255, alpha ?? Double(value & 0xFF) / 255)
        } else {
            self.init(Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255,
                      Double(value & 0xFF) / 255, alpha ?? 1)
        }
    }

    public var hex: String {
        func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    public func with(alpha: Double) -> RGBA { RGBA(r, g, b, alpha) }

    public func mixed(with other: RGBA, _ t: Double) -> RGBA {
        RGBA(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t, a + (other.a - a) * t)
    }

    public var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    public var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public static let white = RGBA(1, 1, 1)
    public static let black = RGBA(0, 0, 0)
    public static let clear = RGBA(0, 0, 0, 0)
}

// MARK: - 図形

/// 画面全体を 0…1 とした矩形。原点は左上。
public struct UnitRect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    public static let full = UnitRect(0, 0, 1, 1)
    public var isFull: Bool { self == .full }

    public func inset(_ dx: Double, _ dy: Double) -> UnitRect {
        UnitRect(x + dx, y + dy, max(0.01, w - dx * 2), max(0.01, h - dy * 2))
    }

    /// Core Image 座標（左下原点）での矩形
    public func rect(in size: CGSize) -> CGRect {
        CGRect(x: x * size.width, y: (1 - y - h) * size.height, width: w * size.width, height: h * size.height)
    }
}

public struct CropInsets: Codable, Hashable, Sendable {
    public var left = 0.0
    public var top = 0.0
    public var right = 0.0
    public var bottom = 0.0
    public init(left: Double = 0, top: Double = 0, right: Double = 0, bottom: Double = 0) {
        self.left = left; self.top = top; self.right = right; self.bottom = bottom
    }
    public var isZero: Bool { left == 0 && top == 0 && right == 0 && bottom == 0 }
}

/// 位置は画面比（x: 右が正、y: 下が正）。
public struct Transform2D: Codable, Hashable, Sendable {
    public var x = 0.0
    public var y = 0.0
    public var scale = 1.0
    public var rotation = 0.0
    public init(x: Double = 0, y: Double = 0, scale: Double = 1, rotation: Double = 0) {
        self.x = x; self.y = y; self.scale = scale; self.rotation = rotation
    }
    public var isIdentity: Bool { x == 0 && y == 0 && scale == 1 && rotation == 0 }
}

// MARK: - イージングとキーフレーム

public enum Easing: String, Codable, CaseIterable, Sendable {
    case linear, easeIn, easeOut, easeInOut, back, bounce, hold

    public var label: String {
        switch self {
        case .linear: "一定"
        case .easeIn: "ゆっくり始まる"
        case .easeOut: "ゆっくり止まる"
        case .easeInOut: "なめらか"
        case .back: "行きすぎて戻る"
        case .bounce: "弾む"
        case .hold: "停止"
        }
    }

    public func callAsFunction(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        switch self {
        case .linear: return t
        case .easeIn: return t * t * t
        case .easeOut: return 1 - pow(1 - t, 3)
        case .easeInOut: return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        case .back:
            let c = 1.70158
            return 1 + (c + 1) * pow(t - 1, 3) + c * pow(t - 1, 2)
        case .bounce:
            let n = 7.5625, d = 2.75
            if t < 1 / d { return n * t * t }
            if t < 2 / d { let u = t - 1.5 / d; return n * u * u + 0.75 }
            if t < 2.5 / d { let u = t - 2.25 / d; return n * u * u + 0.9375 }
            let u = t - 2.625 / d
            return n * u * u + 0.984375
        case .hold: return t >= 1 ? 1 : 0
        }
    }
}

public enum AnimProperty: String, Codable, CaseIterable, Sendable {
    case x, y, scale, rotation, opacity, volume, blur

    public var label: String {
        switch self {
        case .x: "横位置"
        case .y: "縦位置"
        case .scale: "拡大率"
        case .rotation: "回転"
        case .opacity: "不透明度"
        case .volume: "音量"
        case .blur: "ぼかし"
        }
    }
}

public struct Keyframe: Codable, Hashable, Sendable {
    /// クリップ先頭からのフレーム数
    public var time: Int
    public var value: Double
    public var easing: Easing
    public init(time: Int, value: Double, easing: Easing = .easeInOut) {
        self.time = time; self.value = value; self.easing = easing
    }
}

public enum KeyframeMath {
    /// time の昇順に並んだキーフレームから値を求める。easing は「そのキーフレームへ向かう」動きに適用する。
    public static func value(_ keys: [Keyframe], at time: Double) -> Double? {
        guard let first = keys.first, let last = keys.last else { return nil }
        if time <= Double(first.time) { return first.value }
        if time >= Double(last.time) { return last.value }
        for i in 1..<keys.count where time < Double(keys[i].time) {
            let a = keys[i - 1], b = keys[i]
            let span = Double(max(1, b.time - a.time))
            return a.value + (b.value - a.value) * b.easing((time - Double(a.time)) / span)
        }
        return last.value
    }
}

// MARK: - 補助

public extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

/// 種を固定できる乱数。テンプレートの結果を再現できるようにする。
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(_ seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    public mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }
}

public enum Timecode {
    public static func string(frame: Int, fps: Int) -> String {
        let f = max(0, frame)
        let s = f / max(1, fps)
        let base = String(format: "%02d:%02d:%02d", (s / 60) % 60, s % 60, f % max(1, fps))
        return s >= 3600 ? "\(s / 3600):" + base : base
    }
    public static func short(seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}
