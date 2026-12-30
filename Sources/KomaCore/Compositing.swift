import CoreGraphics
import Foundation

/// All coordinates use the project frame, origin at upper left. Tangents are relative
/// to the anchor so repositioning a knot preserves the incoming and outgoing curves.
public struct CurveKnot: Codable, Hashable, Sendable {
    public var x:Double, y:Double
    public var inX = 0.0, inY = 0.0, outX = 0.0, outY = 0.0
    public init(_ x:Double,_ y:Double) { self.x = x; self.y = y }
    public func blend(_ b:Self,_ f:Double) -> Self {
        var r = self
        for k: WritableKeyPath<Self,Double> in [\.x,\.y,\.inX,\.inY,\.outX,\.outY] { r[keyPath:k] += (b[keyPath:k]-self[keyPath:k])*f }
        return r
    }
    var valid:Bool { [x,y,inX,inY,outX,outY].allSatisfy { abs($0) <= 12 } }
}

public struct Contour: Codable, Hashable, Sendable {
    public enum Shape:String, CaseIterable, Codable, Sendable {
        case ellipse = "楕円", box = "四角", bezier = "自由曲線", subject = "被写体"
    }
    public var shape:Shape
    public var points:[CurveKnot]
    public init(_ shape:Shape = .ellipse, rect:UnitRect = UnitRect(0.3,0.28,0.4,0.44)) {
        self.shape = shape
        points = [CurveKnot(rect.x,rect.y),CurveKnot(rect.x+rect.w,rect.y),CurveKnot(rect.x+rect.w,rect.y+rect.h),CurveKnot(rect.x,rect.y+rect.h)]
    }
    public var bounds:UnitRect {
        let l = points.map(\.x).min() ?? 0, r = points.map(\.x).max() ?? 0
        let t = points.map(\.y).min() ?? 0, b = points.map(\.y).max() ?? 0
        return UnitRect(l,t,max(0.0001,r-l),max(0.0001,b-t))
    }
    public func placed(in r:UnitRect) -> Contour {
        var next = self
        let a = bounds, sx = r.w/a.w, sy = r.h/a.h
        for i in next.points.indices {
            var p = next.points[i]
            p.x = r.x+(p.x-a.x)*sx; p.y = r.y+(p.y-a.y)*sy
            p.inX *= sx; p.outX *= sx; p.inY *= sy; p.outY *= sy
            next.points[i] = p
        }
        return next
    }
    public func path(size:CGSize, flipped:Bool = false, closed:Bool = true) -> CGPath {
        let p = CGMutablePath()
        func xy(_ x:Double,_ y:Double) -> CGPoint { .init(x:x*size.width,y:(flipped ? 1-y : y)*size.height) }
        if shape == .ellipse || shape == .subject {
            let b = bounds, origin = xy(b.x, flipped ? b.y+b.h : b.y)
            p.addEllipse(in:.init(origin:origin,size:.init(width:b.w*size.width,height:b.h*size.height)))
        } else if let first = points.first {
            p.move(to:xy(first.x,first.y))
            for i in 0..<(closed ? points.count : points.count-1) {
                let a = points[i], b = points[(i+1)%points.count]
                if shape == .bezier {
                    p.addCurve(to:xy(b.x,b.y),control1:xy(a.x+a.outX,a.y+a.outY),control2:xy(b.x+b.inX,b.y+b.inY))
                } else { p.addLine(to:xy(b.x,b.y)) }
            }
            if closed { p.closeSubpath() }
        }
        return p
    }
    public mutating func round(_ i:Int,amount:Double = 0.19) {
        guard points.indices.contains(i) else { return }
        let a = points[(i+points.count-1)%points.count], b = points[(i+1)%points.count]
        let x = (b.x-a.x)*amount, y = (b.y-a.y)*amount
        points[i].inX = -x; points[i].inY = -y; points[i].outX = x; points[i].outY = y
    }
    var valid:Bool { (3...512).contains(points.count) && points.allSatisfy(\.valid) }
}

public struct ContourKey: Hashable, Codable, Sendable, Identifiable {
    public var seconds:Double
    public var contour:Contour
    public init(seconds:Double,contour:Contour) { self.seconds = seconds; self.contour = contour }
    public var id:Double { seconds }
}
public struct AnimatedContour: Hashable, Codable, Sendable {
    public var base:Contour
    public var keys:[ContourKey] = []
    public var track:MotionTrail?
    public init(_ base:Contour = Contour()) { self.base = base }
    public mutating func record(_ shape:Contour,at seconds:Double) {
        keys.removeAll { abs($0.seconds-seconds) < 1e-5 }
        keys.append(ContourKey(seconds:seconds,contour:shape))
        keys.sort { $0.seconds < $1.seconds }
    }
    public func value(at seconds:Double) -> Contour {
        // Manual corrections override the tracked position at a key. Tracking is preserved
        // on either side by interpolating only the correction, in tracked rectangle space.
        let box = track?.sample(at:seconds)?.rect
        func relative(_ key:ContourKey) -> Contour {
            guard let reference = track?.sample(at:key.seconds)?.rect, let box else { return key.contour }
            let r = key.contour.bounds
            let sx = box.w/max(0.001,reference.w), sy = box.h/max(0.001,reference.h)
            return key.contour.placed(in:UnitRect(box.x+(r.x-reference.x)*sx, box.y+(r.y-reference.y)*sy, r.w*sx, r.h*sy))
        }
        guard let first = keys.first, let last = keys.last else {
            return box.map { base.placed(in:$0) } ?? base
        }
        if seconds <= first.seconds { return relative(first) }
        if seconds >= last.seconds { return relative(last) }
        var lo = 0, hi = keys.count-1
        while hi > lo+1 {
            let m = (hi+lo)/2
            if keys[m].seconds <= seconds { lo = m } else { hi = m }
        }
        var c = relative(keys[lo])
        let b = relative(keys[hi])
        guard b.shape == c.shape,b.points.count == c.points.count else { return c }
        let t = (seconds-keys[lo].seconds)/max(1e-6,keys[hi].seconds-keys[lo].seconds)
        c.points = zip(c.points,b.points).map { $0.blend($1,t) }
        return c
    }
    var valid:Bool {
        base.valid && keys.count <= 100_000 && keys.allSatisfy { $0.contour.valid && abs($0.seconds) <= 1e10 }
        && zip(keys,keys.dropFirst()).allSatisfy { $0.seconds < $1.seconds }
        && track?.valid != false && track?.points.allSatisfy({ $0.rect.w > 0 && $0.rect.h > 0 }) != false
    }
}

/// Paint corrections in coordinates relative to the animated contour, or in
/// normalized canvas coordinates. Time is the design time used by path keys.
public struct MaskStroke: Hashable, Codable, Sendable, Identifiable {
    public var id = UUID()
    public var points: [SIMD2<Float>]
    public var subtract: Bool
    public var follow: Bool
    public var diameter: Double
    public var from: Double?
    public var until: Double?
    public init(points:[SIMD2<Float>],diameter:Double,subtract:Bool = false,follow:Bool = true,from:Double? = nil,until:Double? = nil) {
        self.points = points;self.diameter = diameter;self.subtract = subtract;self.follow = follow
        self.from = from;self.until = until
    }
    public func active(at t:Double) -> Bool { (from ?? -.infinity) <= t && t < (until ?? .infinity) }
    var valid:Bool {
        !points.isEmpty && points.count <= 16000 && (0.0001...2).contains(diameter) &&
        points.allSatisfy({abs($0.x) <= 1000 && abs($0.y) <= 1000}) &&
        abs(from ?? 0) <= 1e10 && abs(until ?? 0) <= 1e10 && (from ?? -.infinity) < (until ?? .infinity)
    }
}

public struct RegionEffect: Hashable, Codable, Sendable, Identifiable {
    public enum Mode:String,CaseIterable,Codable,Sendable {
        case keep = "内側を残す", erase = "穴を開ける", blur = "ぼかし", pixelate = "モザイク"
        case patch = "複製で修復", fill = "周囲で補完", darken = "暗くする", light = "明るくする", grayscale = "白黒"
    }
    public var id = UUID()
    public var enabled = true
    public var mode:Mode = .blur
    public var path = AnimatedContour()
    public var inverse = false
    public var feather = 0.015
    public var amount = 0.65
    public var expand = 0.0
    public var patchX = 0.15, patchY = 0.0
    public var strokes:[MaskStroke]?
    public var edgeContrast:Double?
    public var validPainting:Bool {
        guard (0...1).contains(edgeContrast ?? 0) else { return false }
        guard let strokes else { return true }
        return strokes.count <= 2048 && strokes.allSatisfy(\.valid) && strokes.reduce(0,{ $0+$1.points.count }) <= 400000
    }
    public init() {}
}
public enum MatteMode:String,Codable,CaseIterable,Sendable {
    case alpha = "アルファ", luma = "輝度", inverseAlpha = "アルファ反転", inverseLuma = "輝度反転"
    public var inverted:Bool { self == .inverseAlpha || self == .inverseLuma }
}
public struct LayerMatte: Codable,Hashable,Sendable {
    public var source:UUID
    public var mode:MatteMode
    public var hideSource = true
    public init(_ source:UUID,mode:MatteMode = .alpha) { self.source = source; self.mode = mode }
}

public struct RigLink: Hashable,Codable,Sendable {
    public enum Relation:String,CaseIterable,Codable,Sendable {
        case transform = "位置・回転・拡大", position = "位置だけ", track = "マスクの動き", center = "マスクの中心に配置"
    }
    public var source:UUID
    public var relation:Relation = .transform
    public var region:UUID?
    public init(_ source:UUID) { self.source = source }
}
public struct Replicator: Hashable,Codable,Sendable {
    public var copies = 1
    public var dx = 0.08, dy = 0.0, rotation = 0.0, scale = 1.0, opacity = 0.9
    public init() {}
}
public struct LayerRig: Codable,Hashable,Sendable {
    public var regions:[RegionEffect] = []
    public var warp:AnimatedContour?
    public var route:MotionRoute?
    public var overrides:InstanceValues?
    public var controls:LayerControls?
    public var portrait:Portrait?
    public var lens:LensProfile?
    public var paint:PaintLayer?
    public var pins:PinMesh?
    public var graph:CompositeGraph?
    public var keyer:ScreenKeyer?
    public var matte:LayerMatte?
    public var parent:RigLink?
    public var formulas:[Modulation] = []
    public var shutter = 0.0
    public var repeatLayer = Replicator()
    public init() {}
    public var links:[UUID] { [matte?.source,parent?.source].compactMap { $0 } + (keyer?.links ?? []) + (graph?.links ?? []) + (controls?.sources ?? []) + (paint?.links ?? []) }
    public var isEmpty:Bool { self == LayerRig() }
    func validate() throws {
        try portrait?.validate()
        try lens?.validate()
        try paint?.validate()
        try pins?.validate()
        try controls?.validate()
        try overrides?.validate()
        try graph?.validate()
        try keyer?.validate()
        guard regions.count <= 32, Set(regions.map(\.id)).count == regions.count,
              regions.allSatisfy({ r in r.path.valid && r.validPainting && (0...1).contains(r.feather) && (0...1).contains(r.amount) &&
                  abs(r.expand) <= 1 && abs(r.patchX) <= 3 && abs(r.patchY) <= 3 }),
              route?.valid != false, warp?.valid != false, warp.map({ $0.base.points.count == 4 && $0.keys.allSatisfy({ $0.contour.points.count == 4 }) }) != false,
              (0...2).contains(shutter), (1...64).contains(repeatLayer.copies), (0.05...5).contains(repeatLayer.scale),
              (0...1).contains(repeatLayer.opacity), abs(repeatLayer.dx) <= 10,abs(repeatLayer.dy) <= 10,abs(repeatLayer.rotation) <= 3600,
              formulas.count <= 16, Set(formulas.map(\.channel)).count == formulas.count
        else { throw StudioError("レイヤーのマスク、位置、または繰り返しの値を確認してください。") }
        for f in formulas { _ = try MotionExpression(f.source) }
    }
}

public extension Clip {
    var layerKey:UUID { layerFamily ?? id }
    var rig:LayerRig {
        get { composite ?? LayerRig() }
        set { composite = newValue.isEmpty ? nil : newValue }
    }
    mutating func remapLayerKeys(_ map:(UUID)->UUID) {
        composite?.paint?.remap(map)
        composite?.keyer?.remap(map)
        composite?.graph?.remap(map)
        composite?.controls?.remap(map)
        if let family = layerFamily { layerFamily = map(family) }
        if let target = composite?.matte?.source { composite?.matte?.source = map(target) }
        if let target = composite?.parent?.source { composite?.parent?.source = map(target) }
    }
}

public extension Project {
    /// Missing links after a delete remain editable. Cycles are always rejected, even
    /// through the other half of a split layer or a mixture of matte and parenting links.
    func validateLayers() throws {
        var edges = [UUID:Set<UUID>]()
        for t in tracks { for c in t.clips {
            guard let rig = c.composite else { continue }
            try rig.validate()
            edges[c.layerKey,default:[]].formUnion(rig.links)
        } }
        var depths = [UUID:Int](), stack = Set<UUID>()
        func visit(_ id:UUID) throws -> Int {
            if let d = depths[id] { return d }
            guard stack.insert(id).inserted, stack.count <= 16 else { throw StudioError("合成レイヤーの参照が循環しているか、16 段を超えています。") }
            var depth = 1
            for key in edges[id] ?? [] { depth = max(depth,1+(try visit(key))) }
            guard depth <= 16 else { throw StudioError("参照は 16 段までです。") }
            stack.remove(id); depths[id] = depth
            return depth
        }
        for id in edges.keys { _ = try visit(id) }
    }
    mutating func setRig(_ id:UUID, _ rig:LayerRig) throws {
        guard let loc = locate(id), !tracks[loc.track].isLocked, tracks[loc.track].kind == .video else {
            throw StudioError("ロックされていない映像トラックのクリップを選んでください。")
        }
        var p = self
        p.update(id) { $0.rig = rig }
        try p.validateLayers()
        self = p
    }
}
