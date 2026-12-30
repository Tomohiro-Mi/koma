import Foundation
import CoreImage
import simd
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct FixtureTests {
    static func scene(_ dir:URL) throws -> Scene3D {
        let extras = """
        "cameras":[{"type":"perspective","perspective":{"yfov":0.75,"znear":0.1}},
         {"type":"orthographic","orthographic":{"xmag":2.5,"ymag":2.5,"znear":0.1,"zfar":20}}],
        "extensionsRequired":["KHR_lights_punctual"],
        "extensions":{"KHR_lights_punctual":{"lights":[
          {"type":"spot","color":[1,0,0],"intensity":50,"range":20,"spot":{"innerConeAngle":0.35,"outerConeAngle":0.7}}]}},
        """
        let nodes = """
        ,{"name":"move","translation":[0,0,5],"camera":0},
         {"name":"red","translation":[0,0,3],"extensions":{"KHR_lights_punctual":{"light":0}}},
         {"name":"ortho","translation":[0,0,6],"camera":1}
        """
        let f = try ModelMotionTests.fixture(dir,glb:false,rootExtras:extras,nodeExtras:nodes,roots:",4,5")
        var text = try String(contentsOf:f,encoding:.utf8)
        text = text.replacingOccurrences(of:"\"children\":[2]",with:"\"children\":[2,3]")
        try text.write(to:f,atomically:true,encoding:.utf8)
        let input = try ModelImport.read(f)
        var s = Scene3D(try #require(input.models.first))
        s.yaw = 0;s.pitch = 0;s.ambient = 0;s.intensity = 0;s.rim = 0
        s.stage.rig.items = input.fixtures
        s.stage.rig.camera = input.fixtures.first { $0.name == "move" }?.id
        return s
    }

    private func draw(_ s:Scene3D,_ t:Double = 0) throws -> [UInt8] {
        let c = Clip(content:.scene(s),start:0,duration:120)
        let size = CGSize(width:320,height:240)
        let image = try #require(Studio3D.shared.image(s,clip:c,size:size,local:t*30,fps:30,pulse:0))
        var bytes = [UInt8](repeating:0,count:320*240*4)
        FrameRenderer.shared.context.render(image,toBitmap:&bytes,rowBytes:1280,bounds:CGRect(origin:.zero,size:size),format:.RGBA8,colorSpace:ColorSpaces.srgb)
        return bytes
    }
    private func center(_ image:[UInt8]) -> [Int] {
        let p = 4*(120*320+160)
        return image[p..<(p+4)].map(Int.init)
    }
    private func edges(_ a:[UInt8]) throws -> (Int,Int) {
        var left = 320,right = 0
        for i in 0..<320*240 where a[4*i+3] >= 128 {
            left = min(left,i%320);right = max(right,i%320)
        }
        try #require(left < right)
        return (left,right)
    }
    @Test func extractionAndCameraCuts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        var s = try Self.scene(dir)
        try s.validate()
        let rig = s.stage.rig
        let cam = try #require(rig.active(at:0))
        let ortho = try #require(rig.items.first(where:{ $0.kind == .orthographic }))
        #expect(rig.items.count == 3 && cam.imported?.actions.count == 2)
        let start = cam.worldPose(at:0,models:s.models),end = cam.worldPose(at:0.5,models:s.models)
        #expect(abs(end.x-start.x-0.4/sqrt(2.0)) < 1e-5 && abs(start.z-5/sqrt(2.0)) < 1e-5)
        #expect(abs(ortho.pose.halfHeight-2.5/sqrt(2.0)) < 1e-5)
        let baked = try cam.baked(start:0,frames:30,fps:30,stride:3,models:s.models)
        #expect(baked.keys.count == 11 && baked.imported == nil)
        let first = try draw(s),second = try draw(s,0.5)
        let a = try edges(first),b = try edges(second)
        #expect(abs(a.0-b.0) <= 1 && abs(a.1-b.1) <= 1)
        let red = center(first)
        #expect(red[0] > red[1]+100 && red[0] > red[2]+100)
        let index = try #require(rig.items.firstIndex(where:{ $0.id == cam.id }))
        s.stage.rig.items[index] = baked
        let after = try draw(s,0.5)
        #expect(after == second)
        s.stage.rig.cut(at:0.4,to:ortho.id)
        s.stage.rig.cut(at:0.8,to:nil)
        let c = try edges(draw(s,0.5))
        #expect(c.1-c.0 == 95 && c.0 > a.0+20)
        #expect(s.stage.rig.active(at:0.8) == nil)
        #expect(s.stage.rig.active(at:0.39)?.id == cam.id)
        #expect(s.stage.rig.active(at:0.4)?.id == ortho.id)
        var p = TimelineTests.project([])
        p.tracks[0].clips = [s.clip(start:0,duration:60)]
        let saved = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(saved.tracks == p.tracks)
        print("Koma: GLTF moving lens",a,b,"ortho",c,"red",red,"baked",baked.keys.count)
    }
    @Test func materialsLightRangeAndOrder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        var s = try Self.scene(dir)
        let spot = try #require(s.stage.rig.items.firstIndex(where:{ $0.kind == .spot }))
        s.stage.rig.items[spot].pose.range = 0.1
        let dim = try center(draw(s))
        s.stage.rig.items[spot].kind = .point
        s.stage.rig.items[spot].pose.range = 0
        s.stage.rig.items[spot].pose.color = RGBA(0,0,1)
        let blue = try center(draw(s))
        #expect(blue[2] > dim[2]+100 && blue[2] > blue[0]+100)
        s.stage.rig.items[spot].kind = .directional
        s.stage.rig.items[spot].pose.color = RGBA(0,1,0)
        let green = try center(draw(s))
        #expect(green[1] > green[0]+100)
        var m = s.models[0]
        m.tint = RGBA(1,0,0,0.5);m.surface.details.unlit = true;m.surface.details.blend = true
        s.models = [m]
        let clear = try center(draw(s))
        #expect(abs(clear[0]-128) <= 3 && abs(clear[3]-128) <= 2)
        var back = m;back.id = UUID();back.z = -0.2;back.tint = RGBA(0,0,1)
        back.surface.details.blend = false
        s.models = [m,back]
        let mixed = try center(draw(s))
        s.models = [back,m]
        #expect(try center(draw(s)) == mixed)
        #expect(abs(mixed[0]-128) <= 3 && abs(mixed[2]-127) <= 3 && mixed[3] == 255)
        print("Koma: stage, point/parallel, transparent, over blue",blue,green,clear,mixed)
    }
    @Test func freeCameraAndDeterministicPhysics() throws {
        var model = Model3D(.cube)
        model.x = 0.3;model.y = 0.6
        model.record(at:0)
        model.x = 1.3;model.record(at:1)
        var rig = StageFixture(.perspective)
        rig.aim = model.id;rig.pose.roll = 27
        let p = rig.worldPose(at:0.5,models:[model])
        let forward = p.orientation.act(SIMD3(0,0,Float(-p.focus)))
        #expect(simd_length(p.position+forward-SIMD3(0.8,0.6,0)) < 1e-5)
        var scene = Scene3D(model)
        scene.stage.rig.items = [rig];scene.stage.rig.camera = rig.id
        var e = ParticleEmitter()
        e.count = 25;e.burst = true;e.life = 5;e.forces.collision = true;e.gravity = 9.8
        e.forces.windX = -1.5;e.forces.turbulence = 0.05;e.forces.drag = 0.35
        scene.models[0].particles = e
        let start = try draw(scene,1)
        #expect(start.contains { $0 > 100 })
        _ = try draw(scene,1.4)
        #expect(try draw(scene,1) == start)
        scene.models[0].particles?.forces.collision = false
        #expect(try draw(scene,1) != start)
        scene.models[0].particles?.forces.oneShot = true
        #expect(try draw(scene,6).allSatisfy { $0 == 0 })
    }
}
