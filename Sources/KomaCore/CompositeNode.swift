import Foundation

/// One editable operation on a premultiplied image. A is the base image, B a
/// second image, M the optional influence mask. Connections use stable IDs and
/// are independent of a node's visual position or its order in the editor.
public struct CompositeNode:Identifiable,Codable,Hashable,Sendable {
    public enum Family:String,CaseIterable,Sendable {
        case source = "素材・生成",combine = "合成",shape = "変形",light = "光と色",key = "抜きとマット"
    }
    public enum Kind:String,Codable,CaseIterable,Sendable {
        case input = "入力",layer = "別のレイヤー",solid = "単色",gradient = "グラデーション",noise = "雲とノイズ",mask = "輪郭マスク"
        case merge = "重ねる",dissolve = "混ぜる",channels = "チャンネル合成",wrap = "光の回り込み",math = "演算"
        case transform = "変形",mirror = "鏡面",warp = "変位",radial = "レンズ",tile = "タイル",wave = "波紋"
        case grade = "カラー補正",tint = "2 色化",invert = "色反転",light = "発光",soft = "ぼかし",motion = "方向ぼかし",rays = "光条"
        case shadow = "影",outline = "縁取り",edge = "輪郭抽出",sharpen = "鮮鋭化"
        case chroma = "キー合成",matte = "マット適用",alpha = "アルファ表示",grow = "マット伸縮",fill = "アルファを着色"
        public var family:Family {
            switch self {
            case .input,.layer,.solid,.gradient,.noise,.mask:.source
            case .merge,.dissolve,.channels,.wrap,.math:.combine
            case .transform,.mirror,.warp,.radial,.tile,.wave:.shape
            case .grade,.tint,.invert,.light,.soft,.motion,.rays,.shadow,.outline,.edge,.sharpen:.light
            case .chroma,.matte,.alpha,.grow,.fill:.key
            }
        }
        public var usesA:Bool { family != .source }
        public var usesB:Bool { family == .combine || self == .matte || self == .warp || self == .chroma }
        public var symbol:String {
            switch family {
            case .source:"photo.on.rectangle"
            case .combine:"square.2.layers.3d"
            case .shape:"arrow.up.left.and.down.right.and.arrow.up.right.and.down.left"
            case .light:"sun.max"
            case .key:"circle.lefthalf.filled"
            }
        }
    }
    public enum Port:String,Codable,CaseIterable,Sendable {
        case a = "A",b = "B",mask = "M"
    }
    public enum Operation:String,Codable,CaseIterable,Sendable {
        case add = "加算",subtract = "減算",multiply = "乗算",divide = "除算",min = "最小",max = "最大"
        case difference = "差の絶対値",inside = "内側",outside = "外側",xor = "非重複"
    }
    public enum Channel:String,Codable,CaseIterable,Sendable {
        case ar = "A 赤",ag = "A 緑",ab = "A 青",aa = "A α",ay = "A 輝度"
        case br = "B 赤",bg = "B 緑",bb = "B 青",ba = "B α",by = "B 輝度"
        case zero = "0",one = "1"
    }
    public enum Parameter:String,Codable,CaseIterable,Sendable {
        case mix = "適用量",size = "半径",strength = "強さ",level = "しきい値",soft = "なめらかさ"
        case x = "横位置",y = "縦位置",cx = "中心 X",cy = "中心 Y",sx = "横倍率",sy = "縦倍率",angle = "角度"
        case spread = "広がり",speed = "速度",phase = "位相",feather = "境界",expand = "拡張"
        case exposure = "露出",saturation = "彩度",contrast = "対比",hue = "色相",balance = "バランス"
        case red = "赤",green = "緑",blue = "青",alpha = "不透明度"
        public var limits:ClosedRange<Double> {
            switch self {
            case .x,.y,.cx,.cy:-8...8
            case .sx,.sy:-64...64
            case .angle,.phase:-36000...36000
            case .size:0...500
            case .strength:-20...20
            case .speed:-100...100
            case .feather:0...256
            case .expand:-128...128
            case .exposure:-10...10
            case .saturation,.contrast:-1...4
            case .hue:-360...360
            default:0...1
            }
        }
        public var visible:ClosedRange<Double> {
            switch self {
            case .x,.y:-1...1
            case .cx,.cy:0...1
            case .sx,.sy:-3...3
            case .angle,.phase:-360...360
            case .size:0...180
            case .strength:-3...3
            case .speed:-5...5
            case .feather:0...64
            case .expand:-32...32
            case .hue:-180...180
            case .exposure:-3...3
            case .contrast,.saturation:-1...2
            default:limits
            }
        }
        public var step:Double {
            switch self { case .angle,.phase,.hue,.expand,.size,.feather:0.1;case .x,.y,.cx,.cy:0.001;default:0.01 }
        }
    }
    public var id = UUID()
    public var kind:Kind
    public var name = ""
    public var group = ""
    public var enabled = true
    public var a:UUID?
    public var b:UUID?
    public var mask:UUID?
    public var layer:UUID?
    public var hideLayer = true
    public var mode = BlendMode.normal
    public var math = Operation.add
    public var mapping:[Channel] = [.ar,.ag,.ab,.ba]
    public var matteMode = MatteMode.alpha
    public var maskMode = MatteMode.alpha
    public var left = 0.0
    public var top = 0.0
    public var primary = RGBA(1,0.66,0.09)
    public var secondary = RGBA(0.13,0.21,0.56)
    public var contour:AnimatedContour?
    public var key:ScreenKeyer?
    public var curves:[String:ScalarCurve] = [:]
    public init(_ kind:Kind,a:UUID? = nil,b:UUID? = nil) {
        self.kind = kind;self.a = a;self.b = b
        if kind == .mask { contour = AnimatedContour(Contour(.ellipse,rect:.init(0.2,0.15,0.6,0.7))) }
        if kind == .chroma { key = ScreenKeyer() }
        if kind == .shadow { primary = .black }
        if kind == .tint { primary = RGBA(0.05,0.08,0.13);secondary = RGBA(1,0.72,0.32) }
    }
    public var label:String { name.isEmpty ? kind.rawValue:name }
    public var ports:[Port] { (kind.usesA ? [.a]:[]) + (kind.usesB ? [.b]:[]) + (kind == .input ? []:[.mask]) }
    public subscript(_ port:Port) -> UUID? {
        get { switch port { case .a:a;case .b:b;case .mask:mask } }
        set { switch port { case .a:a = newValue;case .b:b = newValue;case .mask:mask = newValue } }
    }
    public var settings:[Parameter] {
        var defaults:[Parameter] = []
        switch kind {
        case .input: return []
        case .merge,.layer,.channels,.alpha,.matte,.math,.invert:break
        case .solid,.fill:defaults = [.red,.green,.blue,.alpha]
        case .gradient:defaults = [.angle,.cx,.cy,.spread]
        case .noise:defaults = [.size,.level,.soft,.phase,.speed,.x,.y]
        case .mask:defaults = [.feather,.expand]
        case .dissolve:defaults = [.balance]
        case .wrap:defaults = [.size,.strength,.spread]
        case .transform:defaults = [.x,.y,.sx,.sy,.angle,.cx,.cy]
        case .mirror:defaults = [.angle,.cx,.cy]
        case .warp:defaults = [.x,.y,.strength]
        case .radial:defaults = [.cx,.cy,.strength,.spread]
        case .wave:defaults = [.cx,.cy,.strength,.size,.phase,.speed]
        case .tile:defaults = [.sx,.sy,.x,.y]
        case .grade:defaults = [.exposure,.contrast,.saturation,.hue]
        case .tint:defaults = [.balance]
        case .light:defaults = [.size,.level,.strength,.soft]
        case .soft:defaults = [.size]
        case .motion:defaults = [.size,.angle]
        case .rays:defaults = [.cx,.cy,.strength,.size,.level]
        case .shadow:defaults = [.x,.y,.size,.alpha]
        case .outline:defaults = [.expand,.soft]
        case .edge,.sharpen:defaults = [.strength,.size]
        case .chroma:defaults = [.level,.soft,.balance]
        case .grow:defaults = [.expand,.feather]
        }
        return defaults+[.mix]
    }
    public func base(_ p:Parameter) -> Double {
        switch p {
        case .mix:1
        case .alpha:kind == .shadow ? 0.65:primary.a
        case .red:primary.r
        case .green:primary.g
        case .blue:primary.b
        case .sx,.sy:kind == .tile ? 3:1
        case .x,.y:kind == .shadow ? 0.012:kind == .warp ? 0.04:0
        case .cx,.cy:0.5
        case .size:
            switch kind {
            case .edge,.sharpen:2
            case .noise:140
            case .rays:55
            case .wave:66
            case .motion:25
            default:16
            }
        case .strength:kind == .radial ? 0.28:1
        case .balance:kind == .chroma ? (key?.pull.spill ?? 0.8):0.5
        case .level:kind == .chroma ? (key?.pull.threshold ?? 0.12):kind == .noise ? 0.42:0.65
        case .soft:kind == .chroma ? (key?.pull.softness ?? 0.2):0.3
        case .spread:kind == .gradient ? 1:0.5
        case .expand:kind == .outline || kind == .grow ? 6:0
        case .speed:0.5
        default:0
        }
    }
    public func curve(_ p:Parameter) -> ScalarCurve { curves[p.rawValue] ?? ScalarCurve(base(p)) }
    public func value(_ p:Parameter,_ time:Double) -> Double { (curves[p.rawValue]?.sample(time) ?? base(p)).clamped(to:p.limits) }
    public mutating func set(_ p:Parameter,_ value:Double) { curves[p.rawValue] = ScalarCurve(value.clamped(to:p.limits)) }
    public mutating func animate(_ p:Parameter,_ time:Double,_ v:Double,ease:Easing? = nil) {
        var c = curve(p);c.set(time,v.clamped(to:p.limits),ease:ease);curves[p.rawValue] = c
    }
    public func validate() throws {
        let rgb = [primary,secondary].flatMap { [$0.r,$0.g,$0.b,$0.a] }
        guard rgb.allSatisfy({ (0...1).contains($0) }),mapping.count == 4,
              (0...24000).contains(left),(0...24000).contains(top),name.count < 256,group.count < 128,
              (kind == .mask) == (contour != nil),contour?.valid != false,
              (kind == .chroma) == (key != nil),key?.links.isEmpty != false,key?.still == nil,
              key?.keys.isEmpty != false,curves.allSatisfy({ name,curve in
                  guard let p = Parameter(rawValue:name),settings.contains(p) else { return false }
                  return curve.valid(p.limits)
              }),layer == nil || kind == .layer,
              Port.allCases.allSatisfy({ self[$0] == nil || ports.contains($0) })
        else { throw StudioError("「\(label)」の接続・色・値またはキーフレームが正しくありません。") }
        try key?.validate()
    }
}
