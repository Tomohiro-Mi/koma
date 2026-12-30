import CoreImage
import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(3))) struct PlateTests {
    let size = CGSize(width:320,height:180)
    func rgba(_ image:CIImage,_ x:Int,_ y:Int) -> [UInt8] {
        var a = [UInt8](repeating:0,count:4)
        FrameRenderer.shared.context.render(image,toBitmap:&a,rowBytes:4,bounds:CGRect(x:x,y:y,width:1,height:1),format:.RGBA8,colorSpace:ColorSpaces.srgb)
        return a
    }
    func temp() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        return dir
    }
    @Test func repairRecoversConcealedStripe() async throws {
        let dir = try temp()
        defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("move.mov")
        try await SampleMedia.movie(url,size:size,seconds:1,fps:12,tone:0) { t,s in
            let base = CIImage(color:.blue).cropped(to:CGRect(origin:.zero,size:s))
            let stripe = CIImage(color:.green).cropped(to:CGRect(x:106,y:78,width:12,height:24)).composited(over:base)
            return CIImage(color:.red).cropped(to:CGRect(x:48+(t*12).rounded()*8,y:70,width:32,height:40)).composited(over:stripe)
        }
        let item = try #require(await MediaImporter.item(url))
        var p = TimelineTests.project([item],fps:12)
        p.settings = ProjectSettings(width:320,height:180,fps:12)
        var c = Clip(content:.media(item.id),start:0,duration:12)
        var r = RegionEffect()
        func outline(_ i:Double) -> Contour { Contour(.box,rect:UnitRect((44+i*8)/320,66/180.0,40/320.0,48/180.0)) }
        r.path = AnimatedContour(outline(0))
        r.path.record(outline(0),at:0);r.path.record(outline(11),at:11.0/12)
        r.feather = 0.004;r.mode = .fill
        c.rig.regions = [r];p.tracks[0].clips = [c]
        var settings = PlatePass.Settings()
        settings.radius = 5;settings.work = 2..<10
        let pass = try PlatePass(p,clipID:c.id,region:r,settings:settings)
        let preview = try await pass.preview(at:6)
        let color = rgba(CIImage(cgImage:preview),112,90)
        print("Temporal plate preview",color)
        #expect(color[0] < 35 && color[1] > 210 && color[2] < 35)
        let result = try await pass.write(to:dir.appendingPathComponent("repair.mov"))
        #expect(result.fallback == 0 && result.range.count == 8 && result.unmatched == 0)
        let added = try pass.install(result,in:&p)
        #expect(p.clip(c.id)?.rig.regions.first?.enabled == false)
        #expect(p.tracks[1].clips.first?.id == added)
        let q = try ProjectFile.decode(ProjectFile.encode(p))
        let output = try await Exporter.still(q,frame:6), image = CIImage(cgImage:output)
        let restored = rgba(image,112,90), neighbor = rgba(image,101,90), background = rgba(image,15,18)
        print("Temporal plate",restored,neighbor,background)
        #expect(restored[1] > 180 && restored[0] < 50)
        #expect(neighbor[2] > 180 && neighbor[0] < 50)
        #expect(background[2] > 180 && background[0] < 50)
        await #expect(throws:StudioError.self) { _ = try await pass.write(to:result.item.url) }
    }

    @Test func cacheMaskAndPaint() async throws {
        let dir = try temp()
        defer { try? FileManager.default.removeItem(at:dir) }
        var p = Project(name:"paint",settings:ProjectSettings(width:320,height:180,fps:24))
        var c = Clip(content:.background(BackgroundSpec(.solid,RGBA(1,0,0))),start:0,duration:6)
        var r = RegionEffect()
        r.mode = .keep;r.path = AnimatedContour(Contour(.box,rect:UnitRect(0.25,0.25,0.5,0.5)));r.feather = 0
        r.strokes = [
            MaskStroke(points:[SIMD2<Float>(0.5,0.5)],diameter:0.14,subtract:true,from:0.04,until:0.16),
            MaskStroke(points:[SIMD2<Float>(0.07,0.75),SIMD2<Float>(0.41,0.75)],diameter:0.08,follow:false)
        ]
        r.edgeContrast = 0.3;c.rig.regions = [r];p.tracks[0].clips = [c]
        var settings = PlatePass.Settings()
        settings.output = .matte
        let pass = try PlatePass(p,clipID:c.id,region:r,settings:settings)
        let movie = try await pass.write(to:dir.appendingPathComponent("matte.mov"))
        let painted = CIImage(cgImage:try await pass.preview(at:2))
        #expect(rgba(painted,160,90)[0] < 5)
        #expect(rgba(painted,33,45)[0] > 240)
        #expect(rgba(painted,33,135)[0] < 10)
        #expect(rgba(painted,117,90)[0] > 240)
        let layer = try pass.install(movie,in:&p)
        #expect(layer == p.tracks[0].clips.first?.rig.matte?.source)
        let still = CIImage(cgImage:try await Exporter.still(p,frame:2))
        let before = CIImage(cgImage:try await Exporter.still(p,frame:0))
        #expect(rgba(still,160,90)[0] < 40 && rgba(before,160,90)[0] > 210)
        #expect(rgba(still,120,90)[0] > 210)
        _ = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(FileManager.default.fileExists(atPath:movie.item.path))
    }

    @Test func recoversTranslation() {
        let b = CIImage(color:.black).cropped(to:CGRect(origin:.zero,size:size))
        var x = b
        for i in 0..<20 {
            x = CIImage(color:i%2 == 0 ? .green : .white)
                .cropped(to:CGRect(x:(i*29)%278+9,y:(i*47)%130+11,width:19,height:21)).composited(over:x)
        }
        let next = x.transformed(by:CGAffineTransform(translationX:7,y:-4)).cropped(to:b.extent)
        let first = PlateMotion(x,size:size), last = PlateMotion(next,size:size)
        let found = last.align(first,moving:true)
        #expect(abs((found?.dx ?? 0)*320/Double(last.width)-7) < 1.3)
        #expect(abs((found?.dy ?? 0)*180/Double(last.height)+4) < 1.3)
    }
}

