import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct StageTests {
    private let size = CGSize(width:320,height:180)
    private func draw(_ scene:Scene3D,_ t:Double = 0) throws -> [UInt8] {
        let c = Clip(content:.scene(scene),start:0,duration:120)
        let image = try #require(Studio3D.shared.image(scene,clip:c,size:size,local:t,fps:30,pulse:0))
        var a = [UInt8](repeating:0,count:320*180*4)
        FrameRenderer.shared.context.render(image,toBitmap:&a,rowBytes:1280,bounds:CGRect(origin:.zero,size:size),format:.RGBA8,colorSpace:ColorSpaces.srgb)
        return a
    }
    private func texture(_ color:CIColor) throws -> Data {
        let image = CIImage(color:color).cropped(to:CGRect(x:0,y:0,width:32,height:32))
        return try #require(FrameRenderer.shared.context.pngRepresentation(of:image,format:.RGBA8,colorSpace:ColorSpaces.srgb))
    }

    @Test func materialAndStage() throws {
        try #require(Studio3D.shared.failure == nil,"\(Studio3D.shared.failure ?? "")")
        var m = Model3D(.cube); m.tint = .white
        m.surface.base = try texture(.red); m.surface.emission = 1
        var s = Scene3D(m); s.yaw = 0; s.pitch = 0
        let red = try draw(s)
        s.models[0].surface.base = try texture(.blue)
        let blue = try draw(s)
        let i = (90*320+160)*4
        #expect(Int(red[i]) > Int(red[i+2])+60 && Int(blue[i+2]) > Int(blue[i])+60)
        s.pitch = 25; s.yaw = 30
        s.stage.ground = .shadow
        let before = try draw(s)
        s.stage.shadows = true
        let after = try draw(s)
        let extra = stride(from:3,to:after.count,by:4).filter { before[$0] == 0 && after[$0] > 10 }.count
        #expect(extra > 180)
        s.stage.ground = .floor
        let floor = try draw(s)
        #expect(floor != after)
        s.stage.aperture = 0.12; s.stage.focus = 1.1
        let blurred = try draw(s)
        #expect(blurred != floor)
        s.stage.orthographic = true
        #expect(try draw(s) != blurred)
        s.stage.environment = try texture(.green)
        let env = try draw(s)
        #expect(env != floor)
        s.models[0].surface.wire = true
        #expect(try draw(s) != env)
    }
    @Test func posesAndEmitter() throws {
        var m = Model3D(.diamond)
        m.x = -1; m.record(at:0); m.x = 1; m.record(at:1)
        #expect(m.sample(at:0.5).x == 0)
        let s = Scene3D(m)
        #expect(try draw(s,0) != draw(s,30))
        m.poses = nil; m.x = 0; m.particles = ParticleEmitter()
        let cloud = Scene3D(m)
        let a = try draw(cloud,0)
        #expect(a.contains { $0 > 80 })
        #expect(try draw(cloud,5) != a)
        #expect(try draw(cloud,0) == a)
    }
    @Test func trueHollowType() throws {
        let m = try ExtrudedType.make("O",font:"Helvetica-Bold",depth:0.24)
        let japanese = try ExtrudedType.make("立体文字")
        let jp = try #require(japanese.mesh)
        #expect(jp.triangleCount > 100)
        var s = Scene3D(m); s.yaw = 0; s.pitch = 0
        let a = try draw(s)
        #expect(a[(90*320+160)*4+3] == 0)
        #expect(stride(from:3,to:a.count,by:4).filter { a[$0] > 128 }.count > 600)
        s.yaw = 90
        let side = try draw(s)
        #expect(stride(from:3,to:side.count,by:4).filter { side[$0] > 128 }.count > 150)
    }
    @Test func gltfGLBBoundsAndArchive() throws {
        let dir = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let vectors:[Float] = [-1,-1,0,1,-1,0,0,1,0,0,1,1,1,0.5,0]
        var data = vectors.withUnsafeBytes { Data($0) }
        data += Data([0,1,2,0])
        try data.write(to:dir.appendingPathComponent("data.bin"))
        let image = try texture(.red)
        let doc = """
        {"asset":{"version":"2.0"},"scenes":[{"nodes":[0,1]}],"scene":0,
         "nodes":[{"name":"L","mesh":0,"translation":[-2,0,0]},{"name":"R","mesh":0,"translation":[2,0,0]}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0,"TEXCOORD_0":1},"indices":2,"material":0}]}],
         "buffers":[{"uri":"data.bin","byteLength":64}],
         "bufferViews":[{"buffer":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":24},{"buffer":0,"byteOffset":60,"byteLength":3}],
         "accessors":[{"bufferView":0,"type":"VEC3","componentType":5126,"count":3},{"bufferView":1,"type":"VEC2","componentType":5126,"count":3},{"bufferView":2,"type":"SCALAR","componentType":5121,"count":3}],
         "materials":[{"pbrMetallicRoughness":{"baseColorTexture":{"index":0},"metallicFactor":0.07}}],
         "textures":[{"source":0}],"images":[{"uri":"data:image/png;base64,\(image.base64EncodedString())"}]}
        """
        let file = dir.appendingPathComponent("two.gltf")
        try doc.write(to:file,atomically:true,encoding:.utf8)
        let result = try ModelImport.read(file)
        #expect(result.triangles == 2 && result.models.count == 2)
        #expect(result.models[0].x < -0.4 && result.models[1].x > 0.4)
        #expect(result.models[0].mesh?.textureCoordinates?.count == 24)
        #expect(result.models[0].surface.base == image && result.models[1].metal == 0.07)
        let binary = dir.appendingPathComponent("two.glb")
        var json = Data(doc.replacingOccurrences(of:"\"uri\":\"data.bin\",",with:"").utf8)
        while !json.count.isMultiple(of:4) { json.append(32) }
        var glb = Data()
        func word(_ n:Int) { var x = UInt32(n).littleEndian; withUnsafeBytes(of:&x) { glb.append(contentsOf:$0) } }
        word(0x46546C67); word(2); word(28+json.count+data.count)
        word(json.count); word(0x4E4F534A); glb += json; word(data.count); word(0x004E4942); glb += data
        try glb.write(to:binary)
        let packed = try ModelImport.read(binary)
        #expect(packed.models.map(\.mesh) == result.models.map(\.mesh))
        var p = TimelineTests.project([])
        var s = Scene3D(packed.models[0]); s.models = packed.models
        p.tracks[0].clips = [s.clip(start:0,duration:30)]
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).tracks == p.tracks)
        #expect(try draw(s).contains { $0 > 100 })
        for replacement in ["../data.bin","https://invalid.example/a","missing.bin"] {
            try doc.replacingOccurrences(of:"data.bin",with:replacement).write(to:file,atomically:true,encoding:.utf8)
            #expect(throws:(any Error).self) { try ModelImport.read(file) }
        }
        try glb.dropLast(1).write(to:binary)
        #expect(throws:StudioError.self) { try ModelImport.read(binary) }
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["KOMA_3D_FIXTURES"] != nil))
    func nativeFormats() throws {
        let folder = try #require(ProcessInfo.processInfo.environment["KOMA_3D_FIXTURES"])
        for path in ["panel.usdz","tri.stl","tri.ply"] {
            let result = try ModelImport.read(URL(fileURLWithPath:folder+"/"+path))
            print("Koma: shape",path,result.triangles)
            #expect(result.triangles >= 1)
        }
    }
}
