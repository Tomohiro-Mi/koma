import CoreGraphics
import Foundation
import simd
import Testing
@testable import KomaCore
@testable import KomaRender

struct CameraMatchTests {
    let size = CGSize(width:1920,height:1080)
    private func projection(_ p:StageFixture.Pose,_ plane:StageFixture.Plane) -> Contour {
        let half = Float(plane.width/2),high = Float(plane.height/2)
        let tangent = tan(Float(p.angle)*Float.pi/360)
        var c = Contour(.box)
        c.points = [SIMD2<Float>(-half,high),SIMD2(half,high),SIMD2(half,-high),SIMD2(-half,-high)].map { point in
            let origin = Float(plane.offset)
            let world = plane.placement == .floor ? SIMD3(point.x,origin,-point.y) : SIMD3(point.x,point.y,origin)
            let rel = p.orientation.inverse.act(world-p.position)
            let f = -0.5/(rel.z*tangent)
            return CurveKnot(0.5+Double(f*rel.x)*size.height/size.width,0.5-Double(f*rel.y))
        }
        return c
    }
    @Test func calibrationAndPose() throws {
        for floor in [false,true] {
            var plane = StageFixture.Plane(AnimatedContour(Contour(.box)))
            plane.width = 3.5;plane.height = 2;plane.angle = 51.72
            plane.placement = floor ? .floor : .wall
            plane.offset = floor ? -0.2 : -0.4
            var poses = [StageFixture.Pose]()
            for i in 0...20 {
                var p = StageFixture.Pose()
                p.x = 1.5-Double(i)*0.08;p.y = floor ? 4.1:1.15;p.z = floor ? 3.3:5.5
                p.pitch = floor ? -50:-13;p.yaw = 15-Double(i)*0.65;p.roll = Double(i)*0.4;p.angle = plane.angle
                let c = projection(p,plane)
                plane.path.record(c,at:Double(i)/30)
                poses.append(p)
            }
            let value = try CameraMatch.estimateAngle(plane,aspect:size.width/size.height)
            #expect(abs(value-plane.angle) < 0.001)
            let fit = try CameraMatch.fit(plane,size:size)
            #expect(fit.camera.keys.count == 21 && fit.rms < 0.0005)
            var maxError:Float = 0
            for (p,q) in zip(fit.camera.keys,poses) {
                maxError = max(maxError,simd_length(p.position-q.position))
                #expect(abs(simd_dot(p.orientation.vector,q.orientation.vector)) > 0.999999)
            }
            #expect(maxError < 0.0001)
            var scene = try fit.applying(to:Scene3D(Model3D(.cube)))
            #expect(scene.stage.rig.active(at:0)?.plane == plane)
            plane.path.keys[2].contour.points[2].y += 0.004
            let adjusted = try CameraMatch.fit(plane,size:size,replacing:fit.camera.id)
            scene = try adjusted.applying(to:scene)
            #expect(scene.stage.rig.items.count == 1 && adjusted.worstTime == 2/30.0)
            print("Koma: calibrated",plane.placement.rawValue,"vfov",value,"RMS px",fit.rms,"max position",maxError,"perturbed",adjusted.worst)
        }
    }
    @Test func unknownFocalAndDegenerate() throws {
        var plane = StageFixture.Plane(AnimatedContour(Contour(.box,rect:UnitRect(0.2,0.2,0.6,0.6))))
        #expect(throws:StudioError.self) { try CameraMatch.estimateAngle(plane,aspect:16/9.0) }
        let v = try CameraMatch.fit(plane,size:size)
        #expect(v.rms < 1e-6 && v.camera.pose.position.z > 0)
        plane.path.base.points.swapAt(1,2)
        #expect(throws:StudioError.self) { try CameraMatch.fit(plane,size:size) }
    }
}
