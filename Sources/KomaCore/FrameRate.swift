import Foundation

/// タイムラインの毎秒コマ数。
///
/// 23.976 のような NTSC 系では、タイムコードの番号は 24 刻み、実際の速さは 24000/1001 になる。
/// この 2 つを取り違えると 1 時間で約 3.6 秒ずれるため、型で区別する。
/// - `Double(rate)` は実際の速さ。秒とフレームの換算に使う。
/// - 整数との演算と `base` は番号の刻み。タイムコードの表示や「およそ 1 秒」の長さに使う。
public struct FrameRate: Hashable, Sendable, Codable, Comparable, ExpressibleByIntegerLiteral, CustomStringConvertible {
    /// 1 秒ぶんとして数えるコマ数（23.976 なら 24）
    public let base: Int
    /// 実際の速さが base × 1000/1001 になる
    public let isNTSC: Bool

    public init(_ base: Int, ntsc: Bool = false) {
        self.base = base
        isNTSC = ntsc && Self.pulldownBases.contains(base)
    }
    public init(integerLiteral value: Int) { self.init(value) }

    /// 23.976、23.98、24000/1001 などの測定値から近いレートを選ぶ。整数か NTSC 系に近くなければ nil。
    public init?(nearest value: Double, tolerance: Double = 0.006) {
        guard value.isFinite, value >= 0.5, value <= 1000 else { return nil }
        let whole = Int(value.rounded())
        let pulled = Self.pulldownBases.map { (base: $0, gap: abs(Double($0)*1000/1001-value)) }.min { $0.gap < $1.gap }!
        let gap = abs(Double(whole)-value)
        if pulled.gap < gap, pulled.gap <= tolerance { self.init(pulled.base,ntsc:true) }
        else if gap <= tolerance { self.init(whole) }
        else { return nil }
    }

    /// 「24」「23.976」「24000/1001」の表記を読む
    public init?(_ text: String) {
        let parts = text.split(separator: "/").compactMap { Double($0) }
        guard parts.count == 1 || parts.count == 2 && parts[1] > 0 else { return nil }
        self.init(nearest: parts.count == 2 ? parts[0]/parts[1] : parts[0])
    }

    static let pulldownBases = [24, 30, 48, 60, 120]
    public static let film = FrameRate(24, ntsc: true)
    /// 新規作品と設定の画面に並べる候補
    public static let choices: [FrameRate] = [.film, 24, 25, .init(30, ntsc: true), 30, 48, 50, .init(60, ntsc: true), 60]

    /// 1 コマの長さは tick / timescale 秒
    public var timescale: Int { isNTSC ? base * 1000 : base }
    public var tick: Int { isNTSC ? 1001 : 1 }
    public var value: Double { Double(timescale) / Double(tick) }
    /// 48 kHz の 1 サンプルと 1 コマの両方が整数になる時間の刻み。
    /// NTSC 系は 240000 で、23.976 の 1 コマが 10010、1 サンプルが 5 になる。
    public var soundScale: Int { isNTSC ? 240_000 : 48_000 * max(1, base) }
    /// 48 kHz のサンプル位置を含むコマ
    public func frame(atSample n: Int) -> Int { n * timescale / (48_000 * tick) }
    /// 48 kHz のサンプル位置を覆い切るコマ数
    public func frames(coveringSamples n: Int) -> Int { (n * timescale + 48_000 * tick - 1) / (48_000 * tick) }
    /// 欠番のあるタイムコードを使えるレート
    public var allowsDropFrame: Bool { base == 30 || base == 60 }

    public var description: String {
        guard isNTSC else { return String(base) }
        return base == 24 ? "23.976" : String(format: "%.2f", value)
    }
    public static func < (a: Self, b: Self) -> Bool { a.value < b.value }

    /// 作品ファイルでは整数か、23.976 のような小数で保存する。以前の作品はそのまま読める。
    public init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if let n = try? box.decode(Int.self) { self.init(n); return }
        let raw = try box.decode(Double.self)
        guard let rate = FrameRate(nearest: raw) else {
            throw DecodingError.dataCorruptedError(in: box, debugDescription: "対応していないフレームレートです。")
        }
        self = rate
    }
    public func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        if isNTSC { try box.encode((value * 1000).rounded() / 1000) } else { try box.encode(base) }
    }

    public static func * (n: Int, r: Self) -> Int { n * r.base }
    public static func * (r: Self, n: Int) -> Int { n * r.base }
    public static func / (n: Int, r: Self) -> Int { n / r.base }
    public static func / (r: Self, n: Int) -> Int { r.base / n }
    public static func % (n: Int, r: Self) -> Int { n % r.base }
}

public extension Double {
    /// 実際の速さ（23.976 なら 24000/1001）
    init(_ rate: FrameRate) { self = rate.value }
}
