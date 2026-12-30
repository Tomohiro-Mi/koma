import Foundation

/// Addresses point to stable effect, graph, title and dial IDs. Deleting a
/// destination leaves an inspectable inactive link, never a different target.
public enum RigParameter:Hashable,Codable,Sendable {
    case motion(AnimProperty)
    case look(Look)
    case style(Style)
    case effect(UUID)
    case node(UUID,CompositeNode.Parameter)
    case letter(UUID,Letter)
    case dial(UUID)
    case signal(Signal)
    public enum Signal:String,CaseIterable,Codable,Sendable {
        case beat = "拍の強さ",phase = "拍の位相",time = "経過秒",progress = "進行度",frame = "コマ番号"
    }
    public enum Style:String,CaseIterable,Codable,Sendable {
        case shadow = "影",border = "枠の太さ",radius = "角の丸み",filter = "フィルター",table = "LUT"
        case light = "光源の強さ",lens = "画角",key = "キーのしきい値",spill = "色かぶり"
    }
    public enum Look:String,CaseIterable,Codable,Sendable {
        case exposure = "露出",contrast = "コントラスト",saturation = "彩度",vibrance = "自然な彩度"
        case temperature = "色温度",tint = "色かぶり補正",highlights = "ハイライト",shadows = "シャドウ"
        case hue = "色相",sharpen = "鮮鋭度",vignette = "周辺光",grain = "粒子",bloom = "光彩",fade = "フェード"
        var path:WritableKeyPath<ColorAdjust,Double> {
            switch self {
            case .exposure:\.exposure
            case .contrast:\.contrast
            case .saturation:\.saturation
            case .vibrance:\.vibrance
            case .temperature:\.temperature
            case .tint:\.tint
            case .highlights:\.highlights
            case .shadows:\.shadows
            case .hue:\.hue
            case .sharpen:\.sharpen
            case .vignette:\.vignette
            case .grain:\.grain
            case .bloom:\.bloom
            case .fade:\.fade
            }
        }
    }
    public enum Letter:String,CaseIterable,Codable,Sendable {
        case dx = "横位置",dy = "縦位置",rotation = "角度",opacity = "不透明度",size = "文字サイズ",tracking = "字間"
        case red = "赤",green = "緑",blue = "青",number = "数値"
        var path:WritableKeyPath<TitleElement,Double>? {
            switch self {
            case .dx:\.dx
            case .dy:\.dy
            case .rotation:\.rotation
            case .opacity:\.opacity
            case .size:\.size
            case .tracking:\.tracking
            case .red:\.color.r
            case .green:\.color.g
            case .blue:\.color.b
            case .number:nil
            }
        }
    }
    public var category:String {
        switch self {
        case .motion:"動き"
        case .look:"カラー"
        case .style:"外観・光"
        case .effect:"エフェクト"
        case .node:"合成ノード"
        case .letter:"タイトル"
        case .dial:"スライダー"
        case .signal:"時間と拍"
        }
    }
    public var writable:Bool {
        switch self { case .motion(.volume),.dial,.signal:false;default:true }
    }
    public var limits:ClosedRange<Double> {
        switch self {
        case .motion(let p):
            switch p {
            case .x,.y:return -10...10
            case .rotation,.lightAngle,.orbit:return -360000...360000
            case .blur:return 0...2
            case .distance:return 0.05...90
            case .scale:return 0.001...64
            case .tilt:return -89.5...89.5
            case .volume:return 0...8
            default:return 0...1
            }
        case .look(let q):
            return [.grain,.sharpen,.bloom,.fade].contains(q) ? 0...1 : -1...1
        case .node(_,let p):return p.limits
        case .style(.radius):return 0...0.5
        case .style(.border):return 0...0.3
        case .style(.light):return 0...20
        case .style(.lens):return 5...145
        case .letter(_,let l):
            switch l {
            case .dx,.dy:return -12...12
            case .size:return 0.0001...4
            case .tracking:return -3...10
            case .rotation:return -360000...360000
            case .number:return -1e7...1e7
            default:return 0...1
            }
        case .dial,.signal:return -1e7...1e7
        default:return 0...1
        }
    }
    public func name(_ c:Clip) -> String {
        switch self {
        case .motion(let p):return p.label
        case .style(let p):return p.rawValue
        case .look(let p):return p.rawValue
        case .dial(let id):return c.composite?.controls?.dials.first { $0.id == id }?.name ?? "削除済みスライダー"
        case .letter(let id,let p):
            let e = c.title?.elements.first(where:{ $0.id == id })
            return String((e?.text ?? "削除済み").prefix(12))+" › "+p.rawValue
        case .effect(let id):
            guard let i = c.effects.firstIndex(where:{ $0.id == id }) else { return "削除済みエフェクト" }
            return "\(i+1)  "+c.effects[i].type
        case .node(let id,let p):return (c.composite?.graph?.label(id) ?? "削除済みノード")+" › "+p.rawValue
        case .signal(let s):return s.rawValue
        }
    }
    public static func available(_ c:Clip,inputs:Bool) -> [Self] {
        var options = [Self]()
        if inputs {
            options += (c.composite?.controls?.dials ?? []).map { .dial($0.id) }
            options += Signal.allCases.map { .signal($0) }
        }
        for a in AnimProperty.allCases {
            switch a {
            case .orbit,.tilt,.distance,.lightAngle:if c.scene == nil { continue }
            case .draw:if c.graphic == nil { continue }
            case .volume:if !inputs || c.mediaID == nil { continue }
            default:break
            }
            options.append(.motion(a))
        }
        options += Look.allCases.map { .look($0) }
        for a in Style.allCases {
            switch a {
            case .key,.spill:if c.composite?.keyer == nil { continue }
            case .light,.lens:if c.scene == nil { continue }
            case .filter:if c.filterID == nil { continue }
            case .table:if c.lutPath == nil { continue }
            default:break
            }
            options.append(.style(a))
        }
        options += c.effects.map { .effect($0.id) }
        for n in c.composite?.graph?.nodes ?? [] {
            options += n.settings.map { .node(n.id,$0) }
        }
        for e in c.title?.elements ?? [] {
            for field in Letter.allCases {
                if [.number,.size,.tracking].contains(field) && e.kind != .text { continue }
                if field == .number && !e.text.contains("{n}") { continue }
                options.append(.letter(e.id,field))
            }
        }
        return options
    }
    public func read(_ c:Clip,frame:Double,rate:FrameRate,beat:Double = 0,phase:Double = 0) -> Double? {
        let local = frame-Double(c.start)
        let t = c.designTime(local,fps:rate)
        switch self {
        case .motion(let p):return c.value(p,atLocal:local)
        case .look(let q):return c.color[keyPath:q.path]
        case .effect(let id):return c.effects.first { $0.id == id }?.amount(atLocal:local)
        case .node(let id,let channel):
            guard let node = c.composite?.graph?.nodes.first(where:{ $0.id == id }),node.settings.contains(channel) else { return nil }
            return node.value(channel,t)
        case .dial(let id):return c.composite?.controls?.dials.first(where:{ $0.id == id })?.curve.sample(t)
        case .letter(let id,let p):
            guard let e = c.title?.elements.first(where:{ $0.id == id }) else { return nil }
            if let k = p.path { return e[keyPath:k] }
            return e.countTo ?? 0
        case .signal(let s):
            switch s {
            case .time:return t
            case .frame:return t*Double(rate)
            case .beat:return beat
            case .phase:return phase
            case .progress:return c.normalizedSignal(local)
            }
        case .style(let s):
            switch s {
            case .border:return c.borderWidth
            case .radius:return c.cornerRadius
            case .shadow:return c.shadow
            case .filter:return c.filterAmount
            case .table:return c.lutAmount
            case .light:return c.scene?.intensity
            case .lens:return c.scene?.fieldOfView
            case .key:return c.composite?.keyer?.sample(t).threshold
            case .spill:return c.composite?.keyer?.sample(t).spill
            }
        }
    }
    /// Apply to the transient frame copy, leaving the original keys untouched.
    public func write(_ input:Double,to c:inout Clip,seconds:Double) {
        guard input.isFinite else { return }
        let v = input.clamped(to:limits)
        switch self {
        case .motion(let p):
            if p != .volume { c.keyframes[p.rawValue] = nil;c.setBase(p,v) }
        case .look(let q):c.color[keyPath:q.path] = v
        case .effect(let id):
            if let i = c.effects.firstIndex(where:{ $0.id == id }) {
                c.effects[i].amount = v;c.effects[i].keyframes = [Keyframe(time:0,value:v)]
            }
        case .node(let id,let channel):
            if let i = c.composite?.graph?.index(id) { c.composite?.graph?.nodes[i].set(channel,v) }
        case .letter(let id,let p):
            if var title = c.title,let i = title.elements.firstIndex(where:{ $0.id == id }) {
                if let k = p.path { title.elements[i][keyPath:k] = v }
                else { title.elements[i].countFrom = v;title.elements[i].countTo = v }
                c.title = title
            }
        case .style(let s):
            switch s {
            case .border:c.borderWidth = v
            case .radius:c.cornerRadius = v
            case .shadow:c.shadow = v
            case .filter:c.filterAmount = v
            case .table:c.lutAmount = v
            case .light:c.scene?.intensity = v
            case .lens:c.scene?.fieldOfView = v
            case .key,.spill:
                if var k = c.composite?.keyer {
                    k.pull = k.sample(seconds);k.keys = []
                    if s == .key { k.pull.threshold = v } else { k.pull.spill = v }
                    c.composite?.keyer = k
                }
            }
        case .signal,.dial:break
        }
    }
}
