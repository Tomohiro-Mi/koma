import Foundation
import CoreImage
import Testing
import simd
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct ModelMotionTests {
    // The parent bone translates. All three vertices follow its child,
    // but only the apex gets a morph. The inverse bind cancels the .25 offset.
    static func fixture(_ folder:URL, glb:Bool, sparse:UInt8 = 2, joint:UInt8 = 0,
                        rootExtras:String = "", nodeExtras:String = "", roots:String = "") throws -> URL {
        var data = Data(), views = [String]()
        func add(_ b:Data) {
            while !data.count.isMultiple(of:4) { data.append(0) }
            views.append(#"{"buffer":0,"byteOffset":\#(data.count),"byteLength":\#(b.count)}"#)
            data.append(b)
        }
        func addF(_ f:[Float]) { add(f.withUnsafeBytes { Data($0) }) }
        addF([-1,-1,0,1,-1,0,0,1,0])
        add(Data([joint,0,0,0,0,0,0,0,0,0,0,0]))
        add(Data([255,0,0,0,255,0,0,0,255,0,0,0]))
        addF([1,0,0,0,0,1,0,0,0,0,1,0,-0.25,0,0,1])
        addF([0,1]);addF([0,0,0,0.8,0,0])
        addF([0,1]);add(Data([sparse]));addF([0,0.75,0])
        add(Data([1,2,0,0]))
        let uri = glb ? "" : #""uri":"data:application/octet-stream;base64,\#(data.base64EncodedString())","#
        let json = """
        {"asset":{"version":"2.0"},\(rootExtras)
        "scenes":[{"nodes":[0,1\(roots)]}],"scene":0,
        "nodes":[{"mesh":0,"skin":0},{"children":[2],"name":"parent"},{"name":"arm","translation":[0.25,0,0]}\(nodeExtras)],
        "buffers":[{\(uri)"byteLength":\(data.count)}],"bufferViews":[\(views.joined(separator:","))],
        "accessors":[
        {"bufferView":0,"count":3,"type":"VEC3","componentType":5126,"min":[-1,-1,0],"max":[1,1,0]},
        {"bufferView":1,"count":3,"type":"VEC4","componentType":5121},
        {"bufferView":2,"count":3,"type":"VEC4","componentType":5121,"normalized":true},
        {"bufferView":3,"count":1,"type":"MAT4","componentType":5126},
        {"bufferView":4,"count":2,"type":"SCALAR","componentType":5126,"min":[0],"max":[1]},
        {"bufferView":5,"count":2,"type":"VEC3","componentType":5126},
        {"bufferView":6,"count":2,"type":"SCALAR","componentType":5126},
        {"count":3,"type":"VEC3","componentType":5126,"min":[0,0,0],"max":[0,0.75,0],
        "sparse":{"count":1,"indices":{"bufferView":7,"componentType":5121},"values":{"bufferView":8}}},
        {"bufferView":9,"count":3,"type":"SCALAR","componentType":5121}],
        "meshes":[{"name":"arrow","primitives":[{"attributes":{"POSITION":0,"JOINTS_0":1,"WEIGHTS_0":2},"indices":8,
         "targets":[{"POSITION":7}]}],"weights":[0],"extras":{"targetNames":["上端"]}}],
        "skins":[{"joints":[2],"inverseBindMatrices":3}],
        "animations":[{"name":"move","channels":[{"sampler":0,"target":{"node":1,"path":"translation"}},
        {"sampler":1,"target":{"node":0,"path":"weights"}}],
        "samplers":[{"input":4,"output":5},{"input":4,"output":6}]},
        {"name":"step","channels":[{"sampler":0,"target":{"node":1,"path":"translation"}}],
        "samplers":[{"input":4,"output":5,"interpolation":"STEP"}]}]}
        """
        let file = folder.appendingPathComponent(glb ? "joints.glb":"shape.gltf")
        if glb {
            var doc = Data(json.utf8)
            while !doc.count.isMultiple(of:4) { doc.append(32) }
            var b = Data()
            func word(_ i:Int) { var x = UInt32(i).littleEndian; withUnsafeBytes(of:&x) { b.append(contentsOf:$0) } }
            word(0x46546C67);word(2);word(28+doc.count+data.count)
            word(doc.count);word(0x4e4f534a);b += doc
            word(data.count);word(0x004e4942);b += data
            try b.write(to:file)
        } else { try Data(json.utf8).write(to:file) }
        return file
    }
    private func box(_ s:Scene3D,_ t:Double) throws -> CGRect {
        let size = CGSize(width:400,height:300)
        let c = Clip(content:.scene(s),start:0,duration:100)
        let im = try #require(Studio3D.shared.image(s,clip:c,size:size,local:t*30,fps:30,pulse:0))
        var a = [UInt8](repeating:0,count:400*300*4)
        FrameRenderer.shared.context.render(im,toBitmap:&a,rowBytes:1600,bounds:CGRect(origin:.zero,size:size),format:.RGBA8,colorSpace:ColorSpaces.srgb)
        var x = 400,y = 300,r = 0,b = 0
        for i in 0..<120000 where a[i*4+3] > 100 {
            x = min(x,i%400);y = min(y,i/400);r = max(r,i%400);b = max(b,i/400)
        }
        try #require(r>x && b>y)
        return CGRect(x:x,y:y,width:r-x+1,height:b-y+1)
    }
    @Test func skinMorphAndPersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        for binary in [false,true] {
            let file = try Self.fixture(dir,glb:binary)
            let parsed = try ModelImport.read(file)
            var m = try #require(parsed.models.first)
            var a = try #require(m.animation)
            #expect(a.names == ["上端"] && a.joints.count == 1 && a.actions.count == 2)
            a.playback.loop = .once
            let state = try #require(a.sampled(at:0.5))
            #expect(abs(state.palette[3].x-0.4/sqrt(2)) < 0.00001 && state.weights == [0.5])
            m.animation = a
            var s = Scene3D(m);s.yaw = 0;s.pitch = 0;s.distance = 4.5
            let rest = try box(s,0),mid = try box(s,0.5),end = try box(s,1)
            print("Koma: motion",file.pathExtension,rest,mid,end)
            #expect(abs(end.width-rest.width) <= 2)
            #expect(abs((end.minX-rest.minX)/rest.width-0.4) < 0.025)
            #expect(abs(end.height/rest.height-1.375) < 0.03)
            #expect(abs(mid.minX-(rest.minX+end.minX)*0.5) <= 2)
            a.playback.selected = 1
            m.animation = a; s.models = [m]
            #expect(try box(s,0.9) == rest)
            a.setMorph([0],at:0,keyframe:true);a.setMorph([1],at:1,keyframe:true)
            #expect(a.animatedWeights(at:0.75) == [0.75])
            s.models[0].animation = a
            var p = TimelineTests.project([])
            p.tracks[0].clips = [s.clip(start:0,duration:90)]
            let data = try ProjectFile.encode(p)
            try FileManager.default.removeItem(at:file)
            let saved = try ProjectFile.decode(data)
            let scene = try #require(saved.tracks[0].clips[0].scene)
            #expect(scene == s)
            #expect(try box(scene,1) == end)
            a.playback.selected = -1
            a.removeMorph(at:1);a.removeMorph(at:0)
            s.models[0].animation = a
            #expect(try box(s,1) == rest)
        }
    }
    @Test func timingAndInvalidRig() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let bad = try Self.fixture(dir,glb:true,sparse:3)
        #expect(throws:StudioError.self) { try ModelImport.read(bad) }
        let out = try Self.fixture(dir,glb:false,joint:1)
        #expect(throws:StudioError.self) { try ModelImport.read(out) }
        var playback = ModelMotion.Playback()
        playback.rate = 2;playback.offset = -0.25
        #expect(playback.position(0,duration:1) == 0.75)
        playback.loop = .bounce
        #expect(playback.position(0.75,duration:1) == 0.75)
        playback.reverse = true
        #expect(playback.position(0.75,duration:1) == 0.25)
        let q = ModelMotion.Channel(0,.rotation,.linear,times:[0,2],dimensions:4,values:[0,0,0,1,0,0,1,0])
        let v = q.value(at:1)
        #expect(abs(v[2]-sqrt(0.5)) < 1e-5 && abs(v[3]-sqrt(0.5)) < 1e-5)
        let bend = ModelMotion.Channel(0,.weights,.cubic,times:[0,2],dimensions:1,values:[0,0,1,0,1,0])
        #expect(bend.value(at:1) == [0.75])
    }
}
