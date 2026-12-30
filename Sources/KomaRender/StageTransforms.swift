import Foundation
import simd
import KomaCore

public extension StageFixture {
    /// Imported nodes retain their exact hierarchy and take. Authored controls
    /// are offsets in that frame until the user turns the animation into keys.
    func worldPose(at t:Double,models:[Model3D]) -> Pose {
        var p = sample(at:t)
        if let a = imported,let sampled = a.sampled(at:t) {
            let n = sampled.world[a.node]
            func xyz(_ v:SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x,v.y,v.z) }
            let pt = (xyz(n.columns.3)-xyz(a.reference))/a.reference.w
            if let q = Self.axes(back:xyz(n.columns.2),up:xyz(n.columns.1)) {
                p.set(pt+q.act(p.position),rotation:q*p.orientation)
            }
        }
        if let aim,let model = models.first(where:{ $0.id == aim })?.sample(at:t) {
            var target = SIMD3<Float>(Float(model.x),Float(model.y),Float(model.z))
            if let state = model.animation?.sampled(at:t),state.joints == 1 {
                let v = state.palette[3],k = Float.pi/180
                let r = simd_quatf(angle:Float(model.roll)*k,axis:SIMD3(0,0,1))
                let y = simd_quatf(angle:Float(model.yaw+model.spin*t)*k,axis:SIMD3(0,1,0))
                let x = simd_quatf(angle:Float(model.pitch)*k,axis:SIMD3(1,0,0))
                target += (r*y*x).act(SIMD3(v.x,v.y,v.z)*Float(model.scale))
            }
            let delta = p.position-target
            if let q = Self.axes(back:delta,up:SIMD3(0,1,0)) {
                let roll = simd_quatf(angle:Float(p.roll)*Float.pi/180,axis:SIMD3(0,0,1))
                p.set(p.position,rotation:q*roll)
                if autoFocus { p.focus = max(0.01,Double(simd_length(delta))) }
            }
        }
        return p
    }

    private static func axes(back z:SIMD3<Float>,up:SIMD3<Float>) -> simd_quatf? {
        guard simd_length_squared(z) > 1e-12 else { return nil }
        let back = simd_normalize(z)
        var right = simd_cross(up,back)
        if simd_length_squared(right) < 1e-10 {
            right = simd_cross(abs(back.z) < 0.9 ? SIMD3(0,0,1) : SIMD3(1,0,0),back)
        }
        guard simd_length_squared(right) > 1e-12 else { return nil }
        let x = simd_normalize(right),y = simd_cross(back,x)
        return simd_quatf(simd_float3x3(columns:(x,y,back))).normalized
    }

    func baked(start:Double,frames:Int,fps:FrameRate,stride step:Int,models:[Model3D]) throws -> StageFixture {
        guard (1...1000).contains(fps),(1...5_000_000).contains(frames),
              (1...10000).contains(step), (frames-1)/step < 99998 else { throw StudioError("カメラ・照明の変換は 10 万点以内にしてください。") }
        var out = self
        out.imported = nil;out.aim = nil;out.keys = [];out.smooth = false
        func append(_ index:Int) throws {
            let t = start+Double(index)/Double(fps)
            var p = worldPose(at:t,models:models)
            p.seconds = t
            if let prev = out.keys.last { p.unwrap(after:prev) }
            out.keys.append(p)
        }
        for f in stride(from:0,to:frames,by:step) {
            try Task.checkCancellation()
            try append(f)
        }
        if !(frames-1).isMultiple(of:step) { try append(frames-1) }
        if let start = out.keys.first { out.pose = start }
        return out
    }
}
