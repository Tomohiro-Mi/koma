import Foundation

/// 正の値で音を遅らせる。映像の切り位置を保ったまま、素材を読み始める点をずらす。
public struct AudioPatch: Codable, Equatable, Hashable, Sendable {
    public enum Routing: String, CaseIterable, Codable, Sendable {
        case stereo, mono, left, right, swap, difference
        public var label: String {
            switch self {
            case .stereo: "ステレオ"
            case .mono: "左右を混ぜる"
            case .left: "左だけを両側へ"
            case .right: "右だけを両側へ"
            case .swap: "左右を交換"
            case .difference: "左右の差"
            }
        }
    }
    public var stream = 0
    public var offset = 0
    public var head:Int?
    public var tail:Int?
    public var routing = Routing.stereo
    public var inverted = false
    /// 等速以外で音程も素材の速さに追従させる。
    public var varispeed = false
    public init() {}
    public static let limit = 48000 * 10
    public var seconds: Double { Double(offset.clamped(to: -Self.limit...Self.limit)) / 48000 }
    public var valid: Bool { (0...4095).contains(stream) && (-Self.limit...Self.limit).contains(offset) && (0...48000).contains(head ?? 0) && (0...48000).contains(tail ?? 0) }
    public var processing: Bool { routing != .stereo || inverted }
    public var lane: Self { var v = self; v.offset = 0; v.stream = 0; v.head = nil; v.tail = nil; return v }
}

public extension AudioSpec {
    var patch: AudioPatch {
        get { routing ?? .init() }
        set { routing = newValue == .init() ? nil : newValue }
    }
}

/// 全編を通して動かすフェーダー。間隔は 48 kHz サンプル単位、時刻は絶対位置。
public struct MixPoint: Codable, Equatable, Identifiable, Sendable {
    public var sample: Int
    public var decibels: Double
    public var pan: Double
    public var send: Double
    public var hold: Bool
    public var id: Int { sample }
    public var seconds: Double { Double(sample)/48000 }
    public var gain: Double { pow(10,decibels.clamped(to: -90...18)/20) }
    public init(sample:Int,decibels:Double = 0,pan:Double = 0,send:Double = 1,hold:Bool = false) {
        self.sample = sample; self.decibels = decibels; self.pan = pan; self.send = send; self.hold = hold
    }
    public static func sample(frame:Int,fps:FrameRate) -> Int {
        Int((Double(frame) * 48000 / Double(max(1,fps))).rounded())
    }
    public var valid: Bool {
        (0...Int(Int32.max)*48000).contains(sample) && (-90...18).contains(decibels) && (-1...1).contains(pan) && (0...2).contains(send)
    }
}

public struct SoundRack: Codable, Equatable, Sendable {
    public var highPass = 0.0
    public var gate = -90.0
    public var sibilance = 0.0
    public var width = 1.0
    public var echo = 0.0
    public var time = 0.33
    public var feedback = 0.24
    public var room = 0.0
    public var decay = 1.5
    public var ceiling: Double?
    public init() {}
    public var active: Bool {
        highPass > 0 || gate > -90 || sibilance > 0 || width != 1 || echo > 0 || room > 0 || ceiling != nil
    }
    public var valid: Bool {
        (0...1200).contains(highPass) && (-90...0).contains(gate) && (0...1).contains(sibilance) &&
        (0...2).contains(width) && (0...1).contains(echo) && (0.01...2).contains(time) &&
        (0...0.92).contains(feedback) && (0...1).contains(room) && (0.1...10).contains(decay) &&
        (-48...0).contains(ceiling ?? 0)
    }
}

public extension ChannelStrip {
    var rack: SoundRack {
        get { effects ?? .init() }
        set { effects = newValue == .init() ? nil : newValue }
    }
    var keys: [MixPoint] {
        get { automation ?? [] }
        set { automation = newValue.isEmpty ? nil : newValue }
    }
    var valid: Bool {
        let k = keys
        return rack.valid && speakers?.valid != false && k.count <= 120_000 && k.allSatisfy(\.valid) && zip(k,k.dropFirst()).allSatisfy { $0.sample < $1.sample }
    }
    mutating func insert(_ point:MixPoint) {
        guard point.valid else { return }
        var rows = keys
        let i = rows.firstIndex { $0.sample >= point.sample } ?? rows.count
        if i < rows.count && rows[i].sample == point.sample { rows[i] = point }
        else if rows.count < 120_000 { rows.insert(point,at:i) }
        keys = rows
    }
    /// 画面と処理に同じ直線補間を使う。dB は振幅に変換してから結ぶ。
    func reading(at sample:Int) -> MixPoint {
        let k = keys
        guard let first = k.first, let last = k.last else { return .init(sample:sample) }
        var held = first
        if sample >= last.sample { held = last }
        else if sample > first.sample {
            var lo = 0, hi = k.count-1
            while hi-lo > 1 { let m = (hi+lo)/2; if k[m].sample > sample { hi = m } else { lo = m } }
            let a = k[lo], b = k[hi]; held = a
            if !a.hold {
                let t = Double(sample - a.sample)/Double(max(1,b.sample-a.sample))
                let g = a.gain+(b.gain-a.gain)*t
                held.decibels = (20 * log10(max(g,1e-8))).clamped(to:-90...18)
                held.pan = a.pan + (b.pan-a.pan)*t
                held.send = a.send + (b.send-a.send)*t
            }
        }
        held.sample = sample; return held
    }
}


/// タッチ録音の区間だけを置き換える。既存オートメーションの前後を保つ。
public struct FaderPass: Sendable {
    public enum Mode:String,CaseIterable,Sendable {
        case read = "手動", touch = "タッチ", latch = "ラッチ", write = "上書き"
        public var help:String {
            switch self {
            case .read: "止めた位置に点を追加。既存の点を選ぶと値を直せます。"
            case .touch: "つまみを動かしている間だけ記録し、離すと元のカーブに戻ります。"
            case .latch: "最初につまみに触れた位置から停止まで、最後の値を保って記録します。"
            case .write: "再生区間のカーブを現在の値で置き換えます。停止で記録を終了します。"
            }
        }
    }
    private var old:ChannelStrip
    private var points = [MixPoint]()
    private var leading = [MixPoint]()
    private var anchor:Int?
    public init(_ strip:ChannelStrip) { old = strip }
    public var isEmpty: Bool { points.isEmpty }
    public mutating func add(_ v:MixPoint) {
        guard v.valid, points.count < 119_996 else { return }
        if let last = points.last, last.sample == v.sample {
            points[points.count-1] = v; return
        }
        if let last = points.last, last.sample > v.sample { return }
        if anchor == nil {
            let guardAt = max(0,v.sample-480)
            leading = old.keys.prefix(while: { $0.sample < guardAt }).map { $0 }
            if v.sample > 0 { leading.append(old.reading(at:guardAt)) }
            anchor = v.sample
        }
        if points.count >= 2 {
            let a = points[points.count-2], b = points[points.count-1]
            if a.decibels == b.decibels && b.decibels == v.decibels && a.pan == b.pan && b.pan == v.pan &&
                a.send == b.send && b.send == v.send && a.hold == b.hold && b.hold == v.hold {
                points[points.count-1] = v; return
            }
        }
        points.append(v)
    }
    public func result(recover:Int = 4800) -> [MixPoint] {
        guard let last = points.last else { return old.keys }
        var list = leading+points
        let back = last.sample + max(1,recover)
        list.append(old.reading(at:back))
        list.append(contentsOf:old.keys.drop(while: { $0.sample <= back }))
        return list.count <= 120_000 ? list : old.keys
    }
}

