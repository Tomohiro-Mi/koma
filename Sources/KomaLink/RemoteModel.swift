import Foundation

/// iPad のコントローラと Koma の間でやり取りする内容。iPad 側は操作と表示だけを受け持ち、編集はすべて Mac で行う。
public enum RemoteLink {
    public static let version = 1
    public static let service = "_komacontrol._tcp"
    public static let scheme = "komacontrol"
}

/// iPad から Mac へ
public enum RemoteRequest: Codable, Equatable, Sendable {
    case hello(version: Int, name: String)
    /// Koma のキー割り当てと同じ操作の名前
    case command(String)
    case seek(Int)
    /// 今の位置からのコマ数
    case jog(Int)
    case color([String: Double])
    case strip(role: String, field: RemoteStrip.Field, value: Double)
    case master(Double)
    case select(UUID, adding: Bool)
    case undo, redo
    case preview(Bool)
    case ping
}

/// Mac から iPad へ
public enum RemoteUpdate: Codable, Equatable, Sendable {
    case hello(version: Int, name: String, commands: [RemoteCommand])
    case status(RemoteStatus)
    case timeline(RemoteTimeline)
    case transport(RemoteTransport)
    case notice(String)
    case pong
}

public struct RemoteCommand: Codable, Hashable, Identifiable, Sendable {
    public let id, label, section: String
    public init(id: String, label: String, section: String) { self.id = id; self.label = label; self.section = section }
}

public struct RemoteTransport: Codable, Equatable, Sendable {
    public var frame = 0
    public var code = "00:00:00:00"
    public var isPlaying = false
    /// J・K・L の速さ。普通の再生では 0。
    public var shuttle = 0.0
    public init() {}
}

public struct RemoteStrip: Codable, Equatable, Identifiable, Sendable {
    public enum Field: String, Codable, CaseIterable, Sendable {
        case decibels, balance, mute, solo
        public var range: ClosedRange<Double> {
            switch self { case .decibels: -60...12; case .balance: -1...1; case .mute, .solo: 0...1 }
        }
    }
    public var role, label: String
    public var decibels = 0.0, balance = 0.0
    public var mute = false, solo = false
    public var id: String { role }
    public init(role: String, label: String) { self.role = role; self.label = label }
}

/// 編集のたびに変わる、小さな状態
public struct RemoteStatus: Codable, Equatable, Sendable {
    public var isOpen = false
    /// 操作を受け付けられない理由。受け付けられるときは nil。
    public var blocked: String?
    public var name = ""
    public var undo, redo: String?
    public var selection: [UUID] = []
    /// 選んだものの名前
    public var target = ""
    /// 色を変えられるものを選んでいるときの、今の値
    public var color: [String: Double]?
    public var strips: [RemoteStrip] = []
    public var master = 1.0
    public var range: Range<Int>?
    public var isLooping = false, isSnapping = true
    public init() {}
}

public struct RemoteTimeline: Codable, Equatable, Sendable {
    public enum Tint: String, Codable, Sendable { case media, title, shape, other, sound }
    public struct Clip: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID, start: Int, count: Int, name: String, tint: Tint
        public init(id: UUID, start: Int, count: Int, name: String, tint: Tint) { self.id = id; self.start = start; self.count = count; self.name = name; self.tint = tint }
        public var end: Int { start + count }
    }
    public struct Track: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID, name: String, isSound: Bool, isLocked: Bool, clips: [Clip]
        public init(id: UUID, name: String, isSound: Bool, isLocked: Bool, clips: [Clip]) { self.id = id; self.name = name; self.isSound = isSound; self.isLocked = isLocked; self.clips = clips }
    }
    public var duration = 0
    /// 1 秒ぶんとして数えるコマ数
    public var base = 30
    /// 上に映るものから順に並べる
    public var tracks: [Track] = []
    public var markers: [Int] = []
    public init() {}
}

/// 色のつまみ。値はどれも 0 が無補正。
public struct RemoteDial: Identifiable, Hashable, Sendable {
    public let id, label: String
    public let low: Double
    public static let basic: [RemoteDial] = [
        .init(id: "exposure", label: "明るさ", low: -1), .init(id: "contrast", label: "コントラスト", low: -1),
        .init(id: "highlights", label: "明るい所", low: -1), .init(id: "shadows", label: "暗い所", low: -1),
        .init(id: "saturation", label: "鮮やかさ", low: -1), .init(id: "vibrance", label: "自然な彩度", low: -1),
        .init(id: "temperature", label: "あたたかさ", low: -1), .init(id: "tint", label: "緑〜桃", low: -1),
    ]
    public static let texture: [RemoteDial] = [
        .init(id: "hue", label: "色相", low: -1), .init(id: "sharpen", label: "くっきり", low: 0),
        .init(id: "bloom", label: "光のにじみ", low: 0), .init(id: "fade", label: "色あせ", low: 0),
        .init(id: "vignette", label: "周辺減光", low: -1), .init(id: "grain", label: "粒子", low: 0),
    ]
}

/// 影・中間・光のホイール。位置（色の偏り）と高さ（明るさ）を RGB の加減と行き来させる。
public struct RemoteWheel: Identifiable, Hashable, Sendable {
    public let id, label: String
    /// 円の端での強さ。Koma のホイールとそろえる。
    public let reach: Double
    public static let all: [RemoteWheel] = [
        .init(id: "lift", label: "影", reach: 0.25), .init(id: "gamma", label: "中間", reach: 0.4), .init(id: "gain", label: "光", reach: 0.4),
    ]
    public var keys: [String] { ["R", "G", "B"].map { id + $0 } }
    private static let axes = [90.0, 210, 330].map { $0 * .pi / 180 }

    public struct Position: Equatable, Sendable {
        /// 右と上が正。長さ 1 が円の端。
        public var x = 0.0, y = 0.0
        /// 3 色に共通の加減
        public var level = 0.0
        public init(x: Double = 0, y: Double = 0, level: Double = 0) { self.x = x; self.y = y; self.level = level }
    }
    public func position(_ values: [String: Double]) -> Position {
        let v = keys.map { values[$0] ?? 0 }
        return Position(x: zip(v, Self.axes).reduce(0) { $0 + $1.0 * cos($1.1) } / reach * 2 / 3,
                        y: zip(v, Self.axes).reduce(0) { $0 + $1.0 * sin($1.1) } / reach * 2 / 3, level: v.reduce(0, +) / 3)
    }
    public func values(_ p: Position) -> [String: Double] {
        let n = max(1, (p.x * p.x + p.y * p.y).squareRoot())
        return Dictionary(uniqueKeysWithValues: zip(keys, Self.axes).map { k, a in
            (k, min(1, max(-1, p.level + (p.x / n * cos(a) + p.y / n * sin(a)) * reach)))
        })
    }
}

public extension RemoteDial {
    /// 受け取ってよい名前と範囲
    static let ranges: [String: ClosedRange<Double>] = {
        var r = Dictionary(uniqueKeysWithValues: (basic + texture).map { ($0.id, $0.low...1) })
        for w in RemoteWheel.all { for k in w.keys { r[k] = -1...1 } }
        return r
    }()
}
