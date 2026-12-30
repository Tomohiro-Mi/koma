import Foundation
import KomaCore
import simd

struct StageView {
    typealias Value = SIMD4<Float>
    var camera:Value,screen:Value,focus:Value
    var eye = Value.zero,across = Value.zero,up = Value.zero,back = Value.zero
    var lights:[Value] = []
    var aperture:Double
    var orthographic:Bool
    var basis:[Value] { [eye,across,up,back] }
    init(_ s:Scene3D,time:Double,camera:Value,screen:Value,focus:Value) {
        self.camera = camera;self.screen = screen;self.focus = focus
        let stage = s.stage
        self.aperture = stage.aperture
        self.orthographic = stage.orthographic
        let angle = camera.x,tilt = camera.y
        let v = SIMD3<Float>(sin(angle)*cos(tilt),sin(tilt),cos(angle)*cos(tilt))
        eye = Value(SIMD3(focus.x,focus.y,focus.z)+camera.z*v,0)
        back = Value(v,1)
        if let active = stage.rig.active(at:time) {
            let p = active.worldPose(at:time,models:s.models),q = p.orientation
            eye = Value(p.position,1)
            across = Value(q.act(SIMD3(1,0,0)),0)
            up = Value(q.act(SIMD3(0,1,0)),0)
            back = Value(q.act(SIMD3(0,0,1)),Float(exp2(p.exposure.clamped(to:-20...20))))
            // glTF's yfov (and ymag) are vertical even for a portrait project.
            self.screen.x = screen.x/screen.y
            self.screen.y = 1
            orthographic = active.kind == .orthographic
            self.screen.w = orthographic ? 1 : 0
            self.camera.w = orthographic ? Float(p.halfHeight) : Float(tan(p.angle*Double.pi/360))
            self.camera.z = 1
            self.focus.w = Float(max(0.01,p.focus))
            aperture = p.aperture
        }
        for item in stage.rig.items where !item.kind.camera && item.enabled && lights.count < 24*4 {
            let p = item.worldPose(at:time,models:s.models)
            let kind = item.kind == .point ? 1 : item.kind == .spot ? 2 : 0
            let outer = p.angle*Double.pi/360
            let inner = outer*(1-p.falloff)
            lights.append(Value(p.position,Float(kind)))
            lights.append(Value(p.orientation.act(SIMD3(0,0,-1)),Float(p.range)))
            lights.append(Value(Float(p.color.r),Float(p.color.g),Float(p.color.b),Float(p.intensity)))
            lights.append(Value(Float(cos(outer)),Float(cos(inner)),0,0))
        }
        across.w = Float(lights.count/4)
        if lights.isEmpty { lights.append(.zero) }
    }
    func depth(_ p:Value) -> Float {
        (eye.x-p.x)*back.x + (eye.y-p.y)*back.y + (eye.z-p.z)*back.z
    }
}
