import Foundation

/// Ranges count user-perceived characters, words or composed lines. A selector
/// controls the influence of one set of properties, independently of the
/// element's entrance, exit and loop animations.
public struct GlyphAnimation:Codable,Hashable,Identifiable,Sendable {
    public enum Unit:String,Codable,CaseIterable,Sendable { case characters = "文字",ink = "空白以外",words = "単語",lines = "行" }
    public enum Order:String,Codable,CaseIterable,Sendable { case forward = "先頭から",reverse = "末尾から",middle = "中央から",edges = "両端から",random = "ランダム" }
    public enum Mode:String,Codable,CaseIterable,Sendable {
        case fixed = "固定",enter = "登場",exit = "退場",pass = "往復",wave = "波",noise = "揺らぎ",beat = "拍",formula = "数式"
    }
    public enum Shape:String,Codable,CaseIterable,Sendable {
        case box = "均一",ramp = "上り",down = "下り",triangle = "三角",round = "円弧",smooth = "なめらか"
        func strength(_ u:Double) -> Double {
            switch self {
            case .box: return 1
            case .ramp: return u
            case .down: return 1-u
            case .triangle: return 1-abs(u*2-1)
            case .round: return sqrt(max(0,1-(2*u-1)*(2*u-1)))
            case .smooth: return 0.5-0.5*cos(2*Double.pi*u)
            }
        }
    }
    public struct Key:Codable,Hashable,Identifiable,Sendable {
        public var seconds:Double
        public var amount:Double
        public var offset:Double
        public var id:Double { seconds }
        public init(_ time:Double,amount:Double,offset:Double) {
            self.seconds = time;self.amount = amount;self.offset = offset
        }
    }
    public var id = UUID()
    public var name = "動作"
    public var enabled = true
    public var unit:Unit = .ink
    public var order:Order = .forward
    public var mode:Mode = .enter
    public var shape:Shape = .box
    /// One-based inclusive. Zero end means through the last unit.
    public var first = 1,last = 0
    public var seed = 62
    public var start = 0.0,duration = 0.6,stagger = 0.07
    public var frequency = 1.0
    public var amount = 1.0,offset = 0.0
    public var keys:[Key] = []
    public var interpolation:Easing = .easeInOut
    public var formula = "0.5+0.5*sin(time*2*pi-index*0.45)"
    public var dx = 0.0,dy = 0.0,dz = 0.0
    public var pitch = 0.0,yaw = 0.0,roll = 0.0
    public var scaleX = 1.0,scaleY = 1.0,skew = 0.0
    public var opacity = 1.0
    public var pivotX = 0.0,pivotY = 0.0
    public var tracking = 0.0
    public var color:RGBA?
    public var stroke:TextStroke?
    public var axis:FontAxis?
    public var fixedMetrics = false
    public var axisValue = 0.0
    public var groupPivot = false
    public init() {}

    public enum Preset:String,CaseIterable,Sendable {
        case card = "カードの回転",scatter = "奥から整列",byWord = "単語ごとの登場",line = "行ごとの登場",accent = "色の強調",rhythm = "拍で跳ねる",sway = "うねり",shuffle = "順不同に退場",weight = "書体の太さ",blank = "空の動作"
        public var animation:GlyphAnimation {
            var v = GlyphAnimation()
            v.name = rawValue
            switch self {
            case .card: v.pitch = 95;v.dy = 0.5;v.opacity = 0;v.pivotY = 0.45
            case .scatter: v.dz = -12;v.yaw = -82;v.opacity = 0;v.tracking = 0.7;v.order = .middle;v.interpolation = .back
            case .byWord: v.unit = .words;v.dy = 1;v.opacity = 0;v.stagger = 0.18;v.interpolation = .easeOut;v.groupPivot = true
            case .line: v.unit = .lines;v.dx = -3;v.opacity = 0;v.stagger = 0.24;v.interpolation = .easeOut;v.groupPivot = true
            case .accent: v.mode = .fixed;v.color = RGBA(hex:"#FFBA46");v.scaleX = 1.07;v.scaleY = 1.07
            case .rhythm: v.mode = .beat;v.dy = -0.28;v.scaleX = 1.25;v.scaleY = 1.25;v.color = RGBA(hex:"#82FAEC");v.stagger = 0
            case .sway: v.mode = .wave;v.dy = -0.42;v.roll = 15;v.frequency = 0.85;v.stagger = 0.1
            case .shuffle: v.mode = .exit;v.order = .random;v.dy = -1.8;v.yaw = 180;v.opacity = 0
            case .weight: v.mode = .wave;v.frequency = 0.65;v.stagger = 0.13
            case .blank: v.mode = .fixed
            }
            return v
        }
    }
    public func key(at t:Double) -> Key {
        guard let a = keys.first,let b = keys.last else { return Key(t,amount:amount,offset:offset) }
        if t <= a.seconds { return a }
        if t >= b.seconds { return b }
        var lo = 0,hi = keys.count-1
        while hi > lo+1 {
            let mid = (hi+lo)/2
            if keys[mid].seconds <= t { lo = mid } else { hi = mid }
        }
        let start = keys[lo],end = keys[hi]
        let k = interpolation((t-start.seconds)/max(1e-9,end.seconds-start.seconds))
        return Key(t,amount:start.amount+(end.amount-start.amount)*k,offset:start.offset+(end.offset-start.offset)*k)
    }
    public mutating func setKey(_ key:Key,at seconds:Double,record:Bool = false) {
        if !record && keys.isEmpty { amount = key.amount;offset = key.offset;return }
        keys.removeAll { abs($0.seconds-seconds) < 1e-5 }
        keys.append(Key(seconds,amount:key.amount,offset:key.offset))
        keys.sort { $0.seconds < $1.seconds }
    }
    public mutating func removeKey(at seconds:Double) {
        let k = key(at:seconds)
        keys.removeAll { abs($0.seconds-seconds) < 1e-5 }
        if keys.isEmpty { amount = k.amount;offset = k.offset }
    }
    public func validate() throws {
        let invalid = StudioError("文字の動作範囲、値、キーの並びを確認してください。")
        guard (1...1_000_000).contains(first),last == 0 || (first...1_000_000).contains(last),
              (0.001...1e8).contains(duration),abs(Double(seed)) <= 1e8,keys.count <= 100_000,
              zip(keys,keys.dropFirst()).allSatisfy({$0.seconds < $1.seconds}),
              keys.allSatisfy({ abs($0.seconds) <= 1e9 && abs($0.amount) <= 100 && abs($0.offset) <= 1e6 }),
              [start,amount,offset,frequency,stagger,dx,dy,dz,pitch,yaw,roll,scaleX,scaleY,skew,opacity,pivotX,pivotY,tracking,axisValue].allSatisfy({abs($0) <= 1e9}),
              abs(skew) < 89,abs(stroke?.width ?? 0) <= 10,axis?.valid != false else { throw invalid }
        if mode == .formula { _ = try MotionExpression(formula) }
    }
}

public struct FontAxis:Codable,Hashable,Identifiable,Sendable {
    public var id:UInt32
    public var name:String
    public var lower:Double,upper:Double,base:Double
    public init(_ id:UInt32,name:String,lower:Double,upper:Double,base:Double) {
        self.id = id;self.name = name;self.lower = lower;self.upper = upper;self.base = base
    }
    public var valid:Bool { lower < upper && lower >= -1e9 && upper <= 1e9 && base >= lower && base <= upper }
}

public struct TypeSpan:Codable,Hashable,Identifiable,Sendable {
    public var id = UUID()
    public var font:String
    public var first = 1,last = 0
    public var size = 1.0,baseline = 0.0
    public var color:RGBA?
    public init(_ font:String) { self.font = font }
    public func matches(_ index:Int) -> Bool { first <= index+1 && (last == 0 || index < last) }
}

public extension TitleElement {
    var animators:[GlyphAnimation] {
        get { letterEffects ?? [] }
        set { letterEffects = newValue.isEmpty ? nil : newValue }
    }
    var typeSpans:[TypeSpan] {
        get { typography ?? [] }
        set { typography = newValue.isEmpty ? nil : newValue }
    }
    func validateTypography() throws {
        guard animators.count <= 32,typeSpans.count <= 256,
              Set(animators.map(\.id)).count == animators.count,Set(typeSpans.map(\.id)).count == typeSpans.count,
              typeSpans.allSatisfy({ (1...1000000).contains($0.first) && ($0.last == 0 || ($0.last >= $0.first && $0.last <= 1000000)) &&
                  (0.01...20).contains($0.size) && abs($0.baseline) <= 100 && $0.font.utf8.count <= 1024 })
        else { throw StudioError("文字の動作は 32 個、部分書式は 256 個までです。範囲と文字サイズを確認してください。") }
        for effect in animators { try effect.validate() }
    }
}
