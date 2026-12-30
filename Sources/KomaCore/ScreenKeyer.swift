import Foundation

/// The reference and inside / outside mattes name logical layers. A split on
/// the timeline keeps those links; a time with no reference must pass through.
public struct ScreenKeyer:Codable,Hashable,Sendable {
    public enum Mode:String,Codable,CaseIterable,Sendable {
        case hue = "色域",screen = "スクリーン",luma = "輝度",difference = "背景差分"
    }
    public enum View:String,Codable,CaseIterable,Sendable {
        case output = "合成",source = "入力",before = "元マット",alpha = "マット",fringe = "縁",spill = "色かぶり",check = "市松"
    }
    public enum Preset:String,CaseIterable,Sendable {
        case green = "緑",blue = "青",hair = "髪と透過",black = "黒を抜く",white = "白を抜く",difference = "無人の背景"
    }
    public struct Pull:Codable,Hashable,Sendable {
        public var color = RGBA(0.06,0.82,0.14)
        public var threshold = 0.12
        public var softness = 0.20
        public var floor = 0.025
        public var ceiling = 0.975
        public var gamma = 1.0
        public var spill = 0.8
        public var shrink = 0.0
        public var blur = 0.55
        public var rebuild = 0.0
        public init() {}
        var valid:Bool {
            [threshold,softness,floor,ceiling,spill,rebuild].allSatisfy { (0...1).contains($0) } &&
            (0.1...8).contains(gamma) && ceiling-floor >= 0.00001 &&
            (-64...64).contains(shrink) && (0...64).contains(blur) && ScreenKeyer.valid(color)
        }
        func interpolated(_ b:Self,_ f:Double) -> Self {
            func mix(_ x:Double,_ y:Double) -> Double { x+(y-x)*f }
            var v = self
            v.color = color.mixed(with:b.color,f)
            v.threshold = mix(threshold,b.threshold);v.softness = mix(softness,b.softness)
            v.floor = mix(floor,b.floor);v.ceiling = mix(ceiling,b.ceiling)
            v.gamma = mix(gamma,b.gamma);v.spill = mix(spill,b.spill)
            v.shrink = mix(shrink,b.shrink);v.blur = mix(blur,b.blur);v.rebuild = mix(rebuild,b.rebuild)
            return v
        }
    }
    public struct Key:Codable,Hashable,Sendable,Identifiable {
        public var seconds:Double
        public var pull:Pull
        public var id:Double { seconds }
        public init(_ s:Double,_ p:Pull) { seconds = s;pull = p }
    }
    public var enabled = true
    public var mode = Mode.hue
    public var view = View.output
    public var invert = false
    public var pull = Pull()
    public var keys = [Key]()
    public var samples = [RGBA]()
    public var shadows = 0.4
    public var denoise = 0.0
    public var median = false
    public var balance = 0.5
    public var protectLights = 0.3
    public var spillRange = 0.85
    public var tint = RGBA(0.5,0.5,0.5)
    public var still:Data?
    public var plate:UUID?
    public var hidePlate = true
    public var keep:LayerMatte?
    public var remove:LayerMatte?
    public init(_ preset:Preset = .green) {
        switch preset {
        case .green:samples = [RGBA(0,1,0)]
        case .blue:pull.color = RGBA(0.025,0.12,0.88);samples = [RGBA(0,0,1)]
        case .hair:
            mode = .screen;pull.threshold = 0.012;pull.softness = 0.98;pull.rebuild = 0.85
            pull.floor = 0.01;pull.ceiling = 0.99;pull.blur = 0.15;shadows = 0.08
        case .black,.white:
            mode = .luma;invert = preset == .white;pull.spill = 0
            pull.threshold = invert ? 0.80:0.015;pull.softness = 0.18;pull.blur = 0
        case .difference:
            mode = .difference;pull.threshold = 0.035;pull.softness = 0.075;pull.spill = 0
            denoise = 0.75
        }
    }
    public var links:[UUID] { [plate,keep?.source,remove?.source].compactMap { $0 } }
    public var concealed:[UUID] {
        let usingPlate = mode != .luma && hidePlate
        return [usingPlate ? plate:nil,keep?.hideSource == true ? keep?.source:nil,
                remove?.hideSource == true ? remove?.source:nil].compactMap { $0 }
    }
    public mutating func remap(_ map:(UUID)->UUID) {
        if let id = plate { plate = map(id) }
        if let id = keep?.source { keep?.source = map(id) }
        if let id = remove?.source { remove?.source = map(id) }
    }
    public mutating func record(_ time:Double,_ value:Pull) {
        keys.removeAll { abs($0.seconds-time) < 0.000001 }
        keys.append(Key(time,value));keys.sort { $0.seconds < $1.seconds }
    }
    public func sample(_ t:Double) -> Pull {
        guard let a = keys.first, let b = keys.last else { return pull }
        if t <= a.seconds { return a.pull }
        if t >= b.seconds { return b.pull }
        var l = 0,r = keys.count-1
        while r > l+1 { let i = (l+r)/2;if keys[i].seconds <= t { l = i } else { r = i } }
        let x = keys[l],y = keys[r]
        return x.pull.interpolated(y.pull,(t-x.seconds)/max(y.seconds-x.seconds,1e-10))
    }
    private static func valid(_ color:RGBA) -> Bool {
        [color.r,color.g,color.b,color.a].allSatisfy { (0...1).contains($0) }
    }
    public func validate() throws {
        guard (still?.count ?? 0) <= 12*1024*1024,pull.valid,keys.count <= 20000,keys.allSatisfy({ abs($0.seconds) < 1e10 && $0.pull.valid }),
              zip(keys,keys.dropFirst()).allSatisfy({ $0.seconds < $1.seconds }),
              samples.count <= 7,samples.allSatisfy(Self.valid),Self.valid(tint),
              [balance,shadows,protectLights,spillRange].allSatisfy({ (0...1).contains($0) }),
              (0...32).contains(denoise) else { throw StudioError("キーのマット、色、境界や時間の設定を確認してください。") }
    }
}
