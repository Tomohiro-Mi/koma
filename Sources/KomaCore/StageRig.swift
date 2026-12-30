import Foundation
import simd

/// A camera, point source, spot or distant light, in normalized scene units.
/// Local -Z points forward. Imported motion and authored offsets stay separate
/// until the user explicitly converts them to editable world poses.
public struct StageFixture: Codable, Equatable, Sendable, Identifiable {
    public struct Plane:Codable,Equatable,Sendable {
        public enum Placement:String,CaseIterable,Codable,Sendable {
            case wall = "壁",floor = "床"
        }
        public var placement:Placement = .wall
        public var width = 4.0,height = 2.25
        public var offset = 0.0
        public var angle = 42.0
        public var path:AnimatedContour
        public init(_ path:AnimatedContour) { self.path = path }
    }
    public var plane:Plane?
    public var survey:CameraSurvey?
    public enum Kind:String, Codable, CaseIterable, Sendable, Identifiable {
        case perspective = "透視カメラ", orthographic = "平行カメラ", point = "点光源", spot = "スポット", directional = "平行光"
        public var id:String { rawValue }
        public var camera:Bool { self == .perspective || self == .orthographic }
    }
    public struct Pose:Codable, Equatable, Sendable, Identifiable {
        public var id:Double { seconds }
        public var seconds = 0.0
        public var x = 0.0,y = 0.0,z = 0.0
        public var yaw = 0.0,pitch = 0.0,roll = 0.0
        public var angle = 42.0
        public var halfHeight = 1.6
        public var intensity = 1.0
        public var color = RGBA.white
        public var range = 0.0
        public var falloff = 0.25
        public var focus = 4.5
        public var aperture = 0.0
        public var exposure = 0.0
        public init() {}
        public var position:SIMD3<Float> { SIMD3(Float(x),Float(y),Float(z)) }
        public var orientation:simd_quatf {
            let k = Float.pi/180
            let q = simd_quatf(angle:Float(yaw)*k,axis:SIMD3(0,1,0))
            let v = simd_quatf(angle:Float(pitch)*k,axis:SIMD3(1,0,0))
            let w = simd_quatf(angle:Float(roll)*k,axis:SIMD3(0,0,1))
            return q*v*w
        }
        public mutating func set(_ p:SIMD3<Float>,rotation:simd_quatf) {
            x = Double(p.x);y = Double(p.y);z = Double(p.z)
            let m = simd_float3x3(rotation.normalized)
            let a = m.columns.0,b = m.columns.1,c = m.columns.2
            let k = 180/Double.pi
            pitch = asin(Double(-c.y).clamped(to:-1...1))*k
            if hypot(c.x,c.z) > 1e-5 {
                yaw = atan2(Double(c.x),Double(c.z))*k
                roll = atan2(Double(a.y),Double(b.y))*k
            } else {
                yaw = atan2(Double(-a.z),Double(a.x))*k
                roll = 0
            }
        }
        public mutating func unwrap(after p:Pose) {
            func close(_ x:Double,_ y:Double) -> Double { x-360*((x-y)/360).rounded() }
            yaw = close(yaw,p.yaw);pitch = close(pitch,p.pitch);roll = close(roll,p.roll)
        }
        func blend(_ other:Pose,at t:Double,smooth:Bool) -> Pose {
            let r = ((t-seconds)/max(1e-8,other.seconds-seconds)).clamped(to:0...1)
            let f = smooth ? r*r*(3-2*r) : r
            func mix(_ a:Double,_ b:Double) -> Double { a+(b-a)*f }
            var out = self
            let paths:[WritableKeyPath<Self,Double>] = [\.x,\.y,\.z,\.pitch,\.yaw,\.roll,\.angle,\.halfHeight,\.intensity,\.range,\.falloff,\.focus,\.aperture,\.exposure]
            for key in paths { out[keyPath:key] = mix(self[keyPath:key],other[keyPath:key]) }
            out.color = RGBA(mix(color.r,other.color.r),mix(color.g,other.color.g),mix(color.b,other.color.b))
            out.seconds = t
            return out
        }
        var valid:Bool {
            [seconds,x,y,z,pitch,yaw,roll,angle,halfHeight,intensity,color.r,color.g,color.b,range,falloff,focus,aperture,exposure].allSatisfy { abs($0) <= 1e10 }
                && angle > 0 && angle < 180 && halfHeight > 0 && intensity >= 0 && range >= 0
                && (0...1).contains(falloff) && focus > 0 && (0...3).contains(aperture) && abs(exposure) <= 20
        }
    }
    public var id = UUID()
    public var name:String
    public var kind:Kind
    public var enabled = true
    public var pose = Pose()
    public var keys:[Pose] = []
    public var smooth = true
    public var imported:ModelMotion?
    public var aim:UUID?
    public var autoFocus = true
    public init(_ kind:Kind,name:String? = nil) {
        self.kind = kind;self.name = name ?? kind.rawValue
        if kind.camera { pose.z = 4.5 }
        else {
            pose.y = 1.6;pose.x = -1.6;pose.z = 2.6;pose.pitch = -28;pose.yaw = -32
            pose.intensity = kind == .directional ? 1 : 10
        }
    }
    public func sample(at t:Double) -> Pose {
        guard let a = keys.first,let b = keys.last else { return pose }
        if t <= a.seconds { return a }
        if t >= b.seconds { return b }
        var i = 0,j = keys.count-1
        while j > i+1 {
            let m = (i+j)/2
            if keys[m].seconds <= t { i = m } else { j = m }
        }
        return keys[i].blend(keys[j],at:t,smooth:smooth)
    }
    public mutating func setPose(_ p:Pose,at t:Double,record:Bool = false) {
        if !record && keys.isEmpty { pose = p;return }
        var v = p;v.seconds = t
        keys.removeAll { abs($0.seconds-t) < 1e-5 }
        let i = keys.firstIndex(where:{ $0.seconds > t }) ?? keys.endIndex
        keys.insert(v,at:i)
    }
    public mutating func remove(at t:Double) {
        let saved = sample(at:t)
        keys.removeAll { abs($0.seconds-t) < 1e-5 }
        if keys.isEmpty { pose = saved }
    }
}

public struct StageRig:Codable, Equatable, Sendable {
    public struct Cut:Codable, Equatable, Sendable, Identifiable {
        public var id:Double { seconds }
        public var seconds:Double
        public var camera:UUID?
    }
    public var items:[StageFixture] = []
    public var camera:UUID?
    public var cuts:[Cut] = []
    public init() {}
    public func selected(at t:Double) -> UUID? {
        if let cut = cuts.last(where:{ $0.seconds <= t+1e-7 }) { return cut.camera }
        return camera
    }
    public func active(at t:Double) -> StageFixture? {
        guard let id = selected(at:t) else { return nil }
        return items.first { $0.id == id && $0.kind.camera && $0.enabled }
    }
    public mutating func cut(at t:Double,to id:UUID?) {
        cuts.removeAll { abs($0.seconds-t) < 1e-5 }
        cuts.append(Cut(seconds:t,camera:id))
        cuts.sort { $0.seconds < $1.seconds }
    }
    public mutating func remove(_ id:UUID) {
        if camera == id { camera = nil }
        cuts.removeAll { $0.camera == id }
        items.removeAll { $0.id == id }
    }
    public func validate() throws {
        let err = StudioError("3D シーンのカメラ、照明、動作キーを確認してください。カメラは 32 台、追加の照明は 24 灯までです。")
        let ids = Set(items.filter { $0.kind.camera }.map(\.id))
        guard items.count <= 56,ids.count <= 32,items.count-ids.count <= 24,Set(items.map(\.id)).count == items.count,
              camera.map({ids.contains($0)}) != false,cuts.count <= 100000,
              cuts.allSatisfy({ abs($0.seconds) <= 1e9 && $0.camera.map({ids.contains($0)}) != false }),
              zip(cuts,cuts.dropFirst()).allSatisfy({$0.seconds < $1.seconds}) else { throw err }
        for item in items {
            guard item.pose.valid,item.keys.count <= 100000,item.keys.allSatisfy(\.valid),
                  zip(item.keys,item.keys.dropFirst()).allSatisfy({$0.seconds < $1.seconds}) else { throw err }
            try item.survey?.validate()
            if let p = item.plane {
                guard (0.001...1e5).contains(p.width),(0.001...1e5).contains(p.height),abs(p.offset) <= 1e5,
                      p.angle > 0,p.angle < 180,p.path.base.points.count == 4,p.path.keys.count <= 100000,
                      p.path.keys.allSatisfy({ $0.contour.points.count == 4 }) else { throw err }
            }
            if let rig = item.imported {
                guard rig.joints.isEmpty,rig.defaults.isEmpty else { throw err }
                try rig.validate(vertices:1)
            }
        }
    }
}
public extension Stage3D {
    var rig:StageRig {
        get { fixtures ?? StageRig() }
        set { fixtures = newValue == StageRig() ? nil : newValue }
    }
}
