import CoreImage
import CoreGraphics
import Foundation
import simd
import Testing
@testable import KomaCore
@testable import KomaRender

private typealias S=SurveyMath
private typealias V=SIMD3<Double>
private typealias XY=SIMD2<Double>
private struct SurveyData {
 var state:UInt64=458
 mutating func random()->Double { state=state &* 6551447675321 &+ 6327139; return Double(state>>33)/2147483648.0-0.5 }
 var scene=[V]()
 init(_ count:Int) {
    for _ in 0..<count { let z=5+random()*5;scene.append(V(random()*1.33*z,random()*0.8*z,z)) }
 }
 static func pose(_ f:Double)->S.Pose {
    let r=S.rotation(V(0.035*sin(f*7),0.149*f,-0.026*f))
    let pos=V(f*0.79,0.1*f,-0.13*f*f)
    return S.Pose(r:r,t:-(r*pos))
 }
 mutating func row(_ f:Double,_ sigma:Double,_ outlier:Double=0,tripod:Bool=false)->[S.Sample] {
    var pose=Self.pose(f)
    if tripod { pose.t = .zero }
    var a=[S.Sample]()
    for i in scene.indices {
        var x=pose.project(scene[i])!
        let noise = XY(random(),random())*sigma/1000
        x += noise
        if random()+0.5<outlier { x=XY(random(),random()) }
        a.append(S.Sample(id:i,point:x))
    }
    return a
 }
}
private struct SurveyFixture {
    typealias V=SIMD3<Double>
    static func make(_ url:URL) async throws -> Project {
        let size=CGSize(width:640,height:360)
        let vfov=46.0
        let focal=180/tan(vfov * .pi/360)
        try await SampleMedia.movie(url,size:size,seconds:1.5,fps:20,tone:0) { sec,sz in
            let t = sec*20/29
            let x = simd_double3x3(simd_quatd(angle:t*0.047,axis:V(0,1,0)))
            let center=V(0.63*t,0.10*t,-0.04*t)
            return PixelBuffers.draw(640,360) { ctx in
                ctx.setFillColor(CGColor(gray:0.13,alpha:1))
                ctx.fill(CGRect(origin:.zero,size:size))
                for j in 0..<10 { for i in 0..<18 {
                    let k = 19*j+i
                    let z = 3.3+Double((k*k*197+i*11+31*j)%367)*0.0125
                    let a = Double(i*36+15+k%5),b = Double(j*36+12+(k*7%11))
                    let world = V((a-320)*z/focal,(b-180)*z/focal,z)
                    let u=x*(world-center)
                    let cx=320+focal*u.x/u.z
                    let cy=180+focal*u.y/u.z
                    ctx.setFillColor(CGColor(gray:0.6+Double(k%3)*0.17,alpha:1))
                    ctx.fill(CGRect(x:cx-6,y:cy-5,width:11+Double(k%5),height:10+Double((k*37)%7)))
                    ctx.setFillColor(CGColor(gray:0.2,alpha:1))
                    ctx.fill(CGRect(x:cx-3,y:cy-3,width:4+Double(k%3),height:5))
                } }
            }!
        }
        let m = await MediaImporter.item(url)!
        var p=Project(name:"カメラ",settings:ProjectSettings(width:640,height:360,fps:20))
        p.media=[m]
        p.tracks[0].clips=[Clip(content:.media(m.id),start:0,duration:30,name:"カメラテスト")]
        return p
    }
}

@Suite(.serialized,.timeLimit(.minutes(3))) struct SurveyTests {
    private func features(_ noise:Double,_ ratio:Double,pivot:Bool = false) -> FeatureTracks {
        var f = SurveyData(96)
        let n = 22,focal = 540/tan(51.3*Double.pi/360)
        var frames = [[FeatureTracks.Dot]]()
        for i in 0..<n {
            let a = f.row(Double(i)/Double(n-1),noise,ratio,tripod:pivot)
            frames.append(a.map { .init($0.id,$0.point.x*focal+960,$0.point.y*focal+540) })
        }
        return FeatureTracks(frames,width:1920,height:1080,fps:30)
    }
    @Test func estimateIntrinsicsAndRotationOnly() throws {
        for pivot in [false,true] {
            var settings = SurveySolve.Options()
            settings.angle = pivot ? 51.3:42
            settings.pivot = pivot;settings.autoLens = !pivot
            let input = features(0.38,0.053,pivot:pivot)
            let file = input.csv()
            let read = try FeatureTracks.parse(file,width:1920,height:1080,fps:30,length:22)
            #expect(read == input)
            let output = try SurveySolve.reconstruct(input,settings:settings)
            #expect(output.camera.keys.count == input.frames.count)
            #expect(abs(output.angle-51.3)<1.4 && output.survey.rms<0.6)
            #expect(output.survey.rejected >= 50 && output.survey.observations > 1600)
            #expect(output.survey.pivot == pivot)
            if pivot {
                #expect(output.camera.keys.allSatisfy { simd_distance($0.position,SIMD3<Float>(0,0,4.5)) < 0.0001 })
                settings.pivot = false
                let flat = features(0.06,0,pivot:true)
                #expect(throws:StudioError.self) { try SurveySolve.reconstruct(flat,settings:settings) }
            }
        }
        var invalid = features(0,0)
        invalid.frames[0].append(invalid.frames[0][0])
        #expect(throws:StudioError.self) { try invalid.validate() }
        #expect(throws:StudioError.self) {
            try FeatureTracks.parse(Data("frame,id,x,y\n0,1,nan,2\n".utf8),width:100,height:200,fps:30,length:10)
        }
    }
    @Test func worldAnchorAndConversion() throws {
        let input = features(0,0)
        var settings = SurveySolve.Options();settings.angle = 51.3;settings.first = 0;settings.last = 21
        let result = try SurveySolve.reconstruct(input,settings:settings)
        #expect(result.survey.points.count == 96 && result.survey.rms < 0.001)
        let cam = result.camera
        var align = SurveyOutput.Alignment();align.marks = [0,1,2];align.distance = 3;align.scaled = true
        let floor = try SurveyOutput.align(cam,align)
        let points = try #require(floor.survey?.points)
        #expect(simd_length(points[0].point)<1e-7)
        #expect(simd_distance(points[1].point,V(3,0,0))<1e-6)
        #expect(abs(points[2].point.y)<1e-6 && floor.pose.y>0)
        align.surface = .wall
        let wall = try SurveyOutput.align(cam,align)
        let wallPoints = try #require(wall.survey?.points)
        #expect(abs(wallPoints[2].point.z)<1e-6 && wall.pose.z>0)
        for f in [0,8,21] {
            let original = input.frames[f]
            let placed = SurveyOutput.targets(floor,frame:f)
            #expect(placed.count>62)
            for a in placed {
                let pixel = try #require(original.first { $0.id == a.id })
                #expect(hypot(pixel.x-a.x*1920,pixel.y-a.y*1080)<0.008)
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).gltf")
        defer { try? FileManager.default.removeItem(at:url) }
        try SurveyOutput.gltf(floor).write(to:url)
        let imported = try ModelImport.read(url)
        #expect(imported.models.isEmpty && imported.fixtures.count == 1)
        let fixture = try #require(imported.fixtures.first)
        for key in floor.keys {
            let pose = fixture.worldPose(at:key.seconds,models:[])
            #expect(simd_distance(key.position,pose.position)<1e-5)
            #expect(abs(simd_dot(key.orientation.vector,pose.orientation.vector))>0.99999)
        }
        #expect(String(decoding:result.survey.ply(),as:UTF8.self).contains("element vertex 96"))
    }
    @Test func measuredVideoToStage() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at:url) }
        var p = try await SurveyFixture.make(url)
        let original = p.tracks[0].clips[0]
        let tracks = try await SurveyScanner.capture(p,clip:original.id,settings:.init())
        #expect(tracks.count > 1500)
        var options = SurveySolve.Options();options.angle = 46
        let output = try await SurveyScanner.solve(tracks,settings:options)
        let camera = output.camera
        let a = try #require(camera.keys.first),b = try #require(camera.keys.last)
        let actual = a.orientation.inverse*b.orientation
        let expected = simd_quatf(angle:0.047,axis:SIMD3(0,1,0))
        let diff = (actual*expected.inverse).angle*180/Float.pi
        print("Survey frames",camera.keys.count,"points",output.survey.points.count,"errors",output.survey.rms,"angle",diff)
        #expect(output.missing.isEmpty && output.survey.rms<0.55 && diff<0.4)
        var model = Model3D(.sphere);model.scale = 0.25
        let id = try SurveyOutput.place(camera,in:&p,clip:original.id,start:0,model:model)
        #expect(p.clip(original.id) == original)
        let copy = try ProjectFile.decode(ProjectFile.encode(p))
        let clip = try #require(copy.clip(id))
        let saved = try #require(SurveyOutput.localized(clip,fps:copy.fps))
        #expect(saved.camera.keys == camera.keys && saved.camera.survey == output.survey)
        #expect(saved.start == 0 && saved.camera.survey?.fps == 20)
        _ = try await Exporter.still(copy,frame:14)
        let newID = try SurveyOutput.place(camera,in:&p,clip:id,start:0,model:model,replace:saved.camera.id)
        #expect(newID == id && p.clip(id)?.scene?.stage.rig.items.count == 1)
        let split = p.split(id,at:8)
        let tail = try #require(split)
        let trimmed = try #require(p.clip(tail))
        #expect(SurveyOutput.localized(trimmed,fps:p.fps)?.start == 0)
        #expect(throws:CancellationError.self) {
            try SurveySolve.reconstruct(tracks,settings:options,check:{ throw CancellationError() })
        }
    }
}

