import Foundation

/// The data for textures is part of the project. No dependent files or network lookups at render time.
public struct SurfaceMaps: Codable, Equatable, Sendable {
    public struct Details: Codable,Equatable,Sendable {
        public var unlit = false
        public var blend = false
        public var emissive:Data?
        public var occlusion:Data?
        public var glow = RGBA(0,0,0)
        public var power = 1.0
        public var normalScale = 1.0
        public var occlusionStrength = 1.0
        public var separateAO = false
        public init() {}
    }
    public var properties:Details?
    public var details:Details {
        get { properties ?? Details() }
        set { properties = newValue == Details() ? nil : newValue }
    }
    public var base:Data?
    public var normal:Data?
    /// glTF packing: ambient occlusion (R), roughness (G), metallic (B).
    public var material:Data?
    public var threshold = 0.0
    public var emission = 0.0
    public var tile = 1.0
    public var wire = false
    public init() {}
}
public struct ModelPose: Codable, Hashable, Sendable, Identifiable {
    public var id:Double { seconds }
    public var seconds:Double
    public var x:Double, y:Double, z:Double, scale:Double
    public var pitch:Double, yaw:Double, roll:Double
    public var tint:RGBA
    public init(_ model:Model3D, at t:Double) {
        seconds = t; x = model.x; y = model.y; z = model.z; scale = model.scale
        pitch = model.pitch; yaw = model.yaw; roll = model.roll; tint = model.tint
    }
    public func applied(to m:Model3D) -> Model3D {
        var o = m
        o.x = x; o.y = y; o.z = z; o.scale = scale
        o.pitch = pitch; o.yaw = yaw; o.roll = roll; o.tint = tint
        return o
    }
    func interpolated(_ b:ModelPose, _ t:Double, smooth:Bool) -> ModelPose {
        let k = ((t-seconds)/max(1e-6,b.seconds-seconds)).clamped(to:0...1)
        let f = smooth ? k*k*(3-2*k) : k
        func mix(_ a:Double,_ b:Double) -> Double { a+(b-a)*f }
        var p = self
        for ref:WritableKeyPath<Self,Double> in [\.x,\.y,\.z,\.scale,\.pitch,\.yaw,\.roll] { p[keyPath:ref] = mix(self[keyPath:ref],b[keyPath:ref]) }
        p.tint = RGBA(mix(tint.r,b.tint.r),mix(tint.g,b.tint.g),mix(tint.b,b.tint.b),mix(tint.a,b.tint.a))
        p.seconds = t
        return p
    }
}

public struct ParticleEmitter: Codable,Equatable,Sendable {
    public struct Forces:Codable,Equatable,Sendable {
        public var windX = 0.0,windZ = 0.0,drag = 0.0
        public var collision = false
        public var restitution = 0.55
        public var friction = 0.2
        public var turbulence = 0.0
        public var start = 0.0
        public var oneShot = false
        public init() {}
    }
    public var physics:Forces?
    public var forces:Forces {
        get { physics ?? Forces() }
        set { physics = newValue == Forces() ? nil : newValue }
    }
    public var count = 60
    public var seed = 42
    public var life = 2.6
    public var velocity = 1.6
    public var cone = 42.0
    public var gravity = 1.65
    public var spin = 92.0
    public var radius = 0.16
    public var burst = false
    public init() {}
}

public struct Stage3D: Codable,Equatable,Sendable {
    public enum Ground:String,Codable,CaseIterable,Sendable {
        case none = "なし", floor = "床", shadow = "影だけ"
    }
    public var fixtures:StageRig?
    public var ground:Ground = .none
    public var groundColor = RGBA(hex:"#3A424F")
    public var floorY = -1.05
    public var shadows = false
    public var softness = 1.0
    public var opacity = 0.75
    public var environment:Data?
    public var environmentAngle = 0.0
    public var reflection = 1.0
    public var targetX = 0.0, targetY = 0.0, targetZ = 0.0
    public var orthographic = false
    public var aperture = 0.0
    public var focus = 4.5
    public var fillAngle = 70.0, fillHeight = 22.0, fill = 0.0
    public var fillColor = RGBA(hex:"#80C6FF")
    public init() {}
}

public extension Scene3D {
    var stage:Stage3D {
        get { studio ?? Stage3D() }
        set { studio = newValue == Stage3D() ? nil : newValue }
    }
    func validate() throws {
        try studio?.fixtures?.validate()
        guard models.count <= 4096, Set(models.map(\.id)).count == models.count, (studio?.environment?.count ?? 0) <= 32*1024*1024 else {
            throw StudioError("3D シーンの物体数や環境マップを確認してください。")
        }
        for model in models {
            if let rig = model.animation { try rig.validate(vertices:(model.mesh?.vertices.count ?? 0)/32) }
            let keys = model.poses ?? []
            guard keys.count <= 100000, zip(keys,keys.dropFirst()).allSatisfy({ $0.seconds < $1.seconds }),
                  [model.maps?.base,model.maps?.material,model.maps?.normal,model.maps?.properties?.emissive,model.maps?.properties?.occlusion].allSatisfy({ ($0?.count ?? 0) <= 32*1024*1024 }),
                  model.particles.map({ (1...2000).contains($0.count) && (0.05...180).contains($0.life) }) != false else { throw StudioError("3D のキー、粒子、テクスチャの設定を確認してください。") }
        }
    }
}

public extension Model3D {
    var surface:SurfaceMaps {
        get { maps ?? SurfaceMaps() }
        set { maps = newValue == SurfaceMaps() ? nil : newValue }
    }
    func sample(at t:Double) -> Model3D {
        guard let list = poses,let a = list.first,let b = list.last else { return self }
        if t <= a.seconds { return a.applied(to:self) }
        if t >= b.seconds { return b.applied(to:self) }
        var lo = 0,hi = list.count-1
        while hi-lo > 1 {
            let mid = (lo+hi)/2
            if list[mid].seconds <= t { lo = mid } else { hi = mid }
        }
        return list[lo].interpolated(list[hi],t,smooth:smoothPoses ?? true).applied(to:self)
    }
    mutating func record(at seconds:Double) {
        var list = (poses ?? []).filter { abs($0.seconds-seconds) >= 0.00001 }
        list.append(ModelPose(self,at:seconds))
        poses = list.sorted { $0.seconds < $1.seconds }
    }
    mutating func forget(at seconds:Double) {
        poses?.removeAll { abs($0.seconds-seconds) < 0.00001 }
        if poses?.isEmpty == true { poses = nil }
    }
}
