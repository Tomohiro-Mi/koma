import Foundation

/// A portable table. Source OCIO configs and their LUT folders are needed only
/// during baking. A project or shared look is self-contained after that.
public struct ColorTable:Codable,Hashable,Sendable {
    public var title:String
    public let size:Int
    public let data:Data // interleaved unpremultiplied RGBA Float32, red first
    public let source:String
    public init(_ title:String,size:Int,data:Data,source:String = "") {
        self.title = title;self.size = size;self.data = data;self.source = source
    }
    public func validate() throws {
        guard (2...65).contains(size),data.count == size*size*size*16,title.count <= 1024,
              data.withUnsafeBytes({ bytes in
                  for i in stride(from:0,to:bytes.count,by:4) {
                      let value = bytes.loadUnaligned(fromByteOffset:i,as:Float.self)
                      if !value.isFinite || abs(value) > 65504 || (i%16 == 12 && value != 1) { return false }
                  }
                  return true
              }) else { throw StudioError("3D LUT の寸法か数値が正しくありません。") }
    }
}
public struct ColorRange:Hashable,Codable,Sendable {
    public var hue = 30.0, width = 30.0, softness = 12.0
    public var satMin = 0.08, satMax = 1.0, satSoft = 0.06
    public var lumMin = 0.0, lumMax = 1.0, lumSoft = 0.06
    public var inverse = false
    public init() {}
    public mutating func pick(_ color:RGBA,plus:Bool = false) {
        let rgb = SIMD3(Float(color.r),Float(color.g),Float(color.b))
        let top = max(0.00001,rgb.max()),bottom = rgb.min()
        let h = Double(ColorMath.hue(rgb)),s = Double((top-bottom)/top),l = color.luminance
        if plus {
            let d = (h-hue+540).truncatingRemainder(dividingBy:360)-180
            if abs(d)+8 > width {
                let grow = (abs(d)+8-width)*0.5
                hue = (hue + (d < 0 ? -grow : grow) + 360).truncatingRemainder(dividingBy:360)
                width = min(180,width+grow)
            }
            satMin = min(satMin,max(0,s-0.1));satMax = max(satMax,min(1,s+0.1))
            lumMin = min(lumMin,max(0,l-0.10));lumMax = max(lumMax,min(1,l+0.10))
        } else {
            hue = h;width = s < 0.08 ? 180 : 18
            satMin = max(0,s-0.22);satMax = min(1,s+0.22)
            lumMin = max(0,l-0.18);lumMax = min(1,l+0.18)
        }
    }
    public func weight(_ color:RGBA) -> Double {
        let rgb = SIMD3(Float(color.r),Float(color.g),Float(color.b))
        let s = Double((rgb.max()-rgb.min())/max(1e-5,rgb.max())),h = Double(ColorMath.hue(rgb))
        let d = abs((h-hue+540).truncatingRemainder(dividingBy:360)-180)
        func band(_ value:Double,_ low:Double,_ high:Double,_ f:Double) -> Double {
            let v = (max(low-value,value-high)/max(f,0.00001)).clamped(to:0...1)
            return 1-v*v*(3-2*v)
        }
        let value = band(d,0,width,softness)*band(s,satMin,satMax,satSoft)*band(color.luminance,lumMin,lumMax,lumSoft)
        return inverse ? 1-value : value
    }
    var valid:Bool {
        (0...360).contains(hue) && (0...180).contains(width) && (0...180).contains(softness)
        && [satMin,satMax,satSoft,lumMin,lumMax,lumSoft].allSatisfy { (0...1).contains($0) } && satMin <= satMax && lumMin <= lumMax
    }
}
public struct GradeWindow:Hashable,Codable,Sendable {
    public var path = AnimatedContour()
    public var feather = 0.05,expand = 0.0
    public var inverse = false
    public init() {}
    var valid:Bool { path.valid && (0...1).contains(feather) && abs(expand) <= 1 }
}

public struct ColorZones:Hashable,Codable,Sendable {
    public var exposure = 0.0, saturation = 0.0
    public var center = 0.0, width = 2.0, softness = 1.0 // stops relative to 18% gray
    public var red = 0.0, green = 0.0, blue = 0.0
    public init() {}
    var valid:Bool {
        abs(exposure) <= 12 && abs(center) <= 16 && abs(saturation) <= 2 && width > 0 && width <= 32
        && (0...16).contains(softness) && [red,green,blue].allSatisfy { abs($0) <= 4 }
    }
}
public struct ColorChannels:Hashable,Codable,Sendable {
    public var red = SIMD3<Double>(1,0,0),green = SIMD3<Double>(0,1,0),blue = SIMD3<Double>(0,0,1)
    public var constant = SIMD3<Double>.zero
    public init() {}
    public var valid:Bool { [red,green,blue,constant].allSatisfy { $0.min() >= -32 && $0.max() <= 32 } }
}
public struct ColorKey:Hashable,Codable,Sendable,Identifiable {
    public var id:Double { seconds }
    public var seconds:Double
    public var strength:Double
    public var adjustment:ColorAdjust
    public var decision:ColorDecision
    public var zone:ColorZones
}
public struct GradeNode:Hashable,Codable,Sendable,Identifiable {
    public enum Kind:String,CaseIterable,Codable,Sendable {
        case balance = "基本補正", zone = "明るさの範囲", hue = "色相カーブ", channels = "RGB ミキサー"
        case cdl = "ASC CDL", lut = "LUT・OCIO", combine = "合流", matte = "マット", alpha = "切り抜き"
    }
    public enum Mix:String,CaseIterable,Codable,Sendable {
        case normal = "通常",add = "加算",multiply = "乗算",screen = "スクリーン",difference = "差の絶対値",light = "明",dark = "暗",luminosity = "輝度のみ",color = "色のみ"
    }
    public var id = UUID()
    public var label = ""
    public var kind:Kind
    public var input:UUID?
    public var second:UUID?
    public var mix:Mix = .normal
    public var enabled = true
    public var strength = 1.0
    public var adjustment = ColorAdjust()
    public var decision = ColorDecision()
    public var zone = ColorZones()
    public var channels = ColorChannels()
    public var key:ColorRange?
    public var window:GradeWindow?
    public var table:ColorTable?
    public var keys:[ColorKey] = []
    public init(_ kind:Kind = .balance) { self.kind = kind; if kind == .combine { strength = 0.5 } }
    public var name:String { label.isEmpty ? kind.rawValue : label }
    var spatial:Bool {
        window != nil || kind == .matte || kind == .alpha ||
        (kind == .balance && (adjustment.sharpen != 0 || adjustment.bloom != 0 || adjustment.vignette != 0 || adjustment.grain != 0))
    }
    private func snapshot(_ seconds:Double) -> ColorKey {
        ColorKey(seconds:seconds,strength:strength,adjustment:adjustment,decision:decision,zone:zone)
    }
    public mutating func record(_ seconds:Double) {
        let key = snapshot(seconds)
        forget(seconds);keys.append(key);keys.sort { $0.seconds < $1.seconds }
    }
    public mutating func forget(_ seconds:Double) { keys.removeAll { abs($0.seconds-seconds) < 1e-6 } }
    public func sample(_ seconds:Double) -> Self {
        guard let first = keys.first,let last = keys.last else { return self }
        let a:ColorKey,b:ColorKey
        if seconds <= first.seconds { a = first;b = first }
        else if seconds >= last.seconds { a = last;b = last }
        else {
            var lo = 0,hi = keys.count-1
            while hi > lo+1 {
                let m = (lo+hi)/2
                if keys[m].seconds <= seconds { lo = m } else { hi = m }
            }
            a = keys[lo];b = keys[hi]
        }
        let f = (seconds-a.seconds)/max(1e-9,b.seconds-a.seconds)
        func lerp(_ x:Double,_ y:Double) -> Double { x+(y-x)*f }
        var result = self
        result.strength = lerp(a.strength,b.strength)
        for p in ColorAdjust.fields {
            result.adjustment[keyPath:p] = lerp(a.adjustment[keyPath:p],b.adjustment[keyPath:p])
        }
        for p:WritableKeyPath<ColorZones,Double> in [\.exposure,\.saturation,\.center,\.width,\.softness,\.red,\.green,\.blue] {
            result.zone[keyPath:p] = lerp(a.zone[keyPath:p],b.zone[keyPath:p])
        }
        for p:WritableKeyPath<ColorDecision,SIMD3<Double>> in [\.slope,\.offset,\.power] {
            result.decision[keyPath:p] = a.decision[keyPath:p]+(b.decision[keyPath:p]-a.decision[keyPath:p])*f
        }
        result.decision.saturation = lerp(a.decision.saturation,b.decision.saturation)
        return result
    }
    func validate() throws {
        func valid(_ v:ColorKey) -> Bool {
            abs(v.seconds) <= 1e10 && (0...1).contains(v.strength) && v.decision.valid && v.zone.valid &&
            ColorAdjust.fields.allSatisfy { abs(v.adjustment[keyPath:$0]) <= 100 }
        }
        guard label.count <= 1024, key?.valid != false,window?.valid != false,channels.valid,
              valid(snapshot(0)),keys.count <= 50000,keys.allSatisfy(valid),zip(keys,keys.dropFirst()).allSatisfy({ $0.seconds < $1.seconds }) else {
            throw StudioError("ノードの補正値、キー、または範囲を確認してください。")
        }
        try table?.validate()
    }
}

public struct ColorGraph:Hashable,Codable,Sendable {
    public var enabled = true
    public enum Input:String,CaseIterable,Codable,Sendable {
        case auto = "素材に合わせる",rec709 = "Rec.709",p3 = "Display P3",hlg = "BT.2100 HLG",pq = "BT.2100 PQ",encoded = "元の符号値・Log"
    }
    public var interpretation:Input?
    public var source:Input {
        get { interpretation ?? .auto }
        set { interpretation = newValue == .auto ? nil : newValue }
    }
    public var encodedVideo:Bool {
        get { source == .encoded }
        set { source = newValue ? .encoded : .auto }
    }
    public var nodes:[GradeNode] = []
    public init() {}
    public var output:UUID? { nodes.last?.id }
    public var active:Set<UUID> {
        guard let result = output,enabled else { return [] }
        var used = Set([result])
        for node in nodes.reversed() where used.contains(node.id) {
            if let a = node.input { used.insert(a) }
            if node.enabled && node.kind == .combine,let b = node.second { used.insert(b) }
        }
        return used
    }
    public func validate() throws {
        var seen = Set<UUID>(),bytes = 0
        guard nodes.count <= 64 else { throw StudioError("カラーノードは 64 個までです。") }
        for node in nodes {
            guard [node.input,node.second].compactMap({$0}).allSatisfy(seen.contains),seen.insert(node.id).inserted else {
                throw StudioError("ノードの入力は、番号が手前のノードか元の絵から選んでください。")
            }
            bytes += node.table?.data.count ?? 0
            if bytes > 64*1024*1024 { throw StudioError("このグラフの LUT は合計 64 MB までです。") }
            try node.validate()
        }
    }
    @discardableResult public mutating func append(_ kind:GradeNode.Kind = .balance,from id:UUID? = nil) -> UUID {
        var node = GradeNode(kind);node.input = id ?? output
        if kind == .combine { node.second = nodes.dropLast().last?.id }
        nodes.append(node);return node.id
    }
    /// Insert after a node and reroute all downstream consumers, preserving the
    /// unmodified branch of a split. Parallel adds a second processor and mixer.
    @discardableResult public mutating func insert(_ kind:GradeNode.Kind,after id:UUID,parallel:Bool = false) -> UUID {
        guard let i = nodes.firstIndex(where:{$0.id == id}) else { return append(kind) }
        var v = GradeNode(kind); v.input = parallel ? nodes[i].input : id
        var join = GradeNode(.combine);join.input = id;join.second = v.id
        let out = parallel ? join.id : v.id
        for j in nodes.indices where j > i {
            if nodes[j].input == id { nodes[j].input = out }
            if nodes[j].second == id { nodes[j].second = out }
        }
        nodes.insert(v,at:i+1)
        if parallel { nodes.insert(join,at:i+2) }
        return v.id
    }
    public mutating func remove(_ id:UUID) {
        guard let i = nodes.firstIndex(where:{$0.id == id}) else { return }
        let replacement = nodes.remove(at:i).input
        for j in nodes.indices {
            if nodes[j].input == id { nodes[j].input = replacement }
            if nodes[j].second == id { nodes[j].second = replacement }
        }
    }
    public func canBake(at seconds:Double) throws {
        try validate()
        let used = active
        for n in nodes where used.contains(n.id) && n.enabled {
            if n.sample(seconds).spatial { throw StudioError("「\(n.name)」は画面位置や透明度に依存します。ウィンドウや空間効果を外すか、ルックとして保存してください。") }
            if n.kind == .lut && n.table == nil { throw StudioError("「\(n.name)」に LUT を指定してください。") }
        }
    }
    public func archive() throws -> Data { try validate(); return try JSONEncoder().encode(self) }
    public static func read(_ data:Data) throws -> Self {
        guard data.count <= 96*1024*1024 else { throw StudioError("ルックファイルが大きすぎます。") }
        let value = try JSONDecoder().decode(Self.self,from:data)
        try value.validate()
        return value
    }
}

