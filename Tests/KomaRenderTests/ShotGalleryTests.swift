import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct ShotGalleryTests {
    @Test func finalColorsAndReferenceIsolation() async throws {
        let dark = Clip(content:.background(BackgroundSpec(.solid,RGBA(0.20,0.21,0.22))),start:0,duration:20)
        let light = Clip(content:.background(BackgroundSpec(.solid,RGBA(0.49,0.52,0.55))),start:20,duration:20)
        let cover = Clip(content:.background(BackgroundSpec(.solid,.white)),start:0,duration:40)
        var p = TimelineTests.project([])
        p.tracks[0].clips = [dark,light];p.tracks[1].clips = [cover]
        let a = try await ShotGallery.sample(p,id:dark.id), b = try await ShotGallery.sample(p,id:light.id)
        #expect(a.stats.brightness < 0.3 && b.stats.brightness > 0.4)
        let found = try ShotGallery.match([a,b],reference:.shot(light.id))
        #expect(found.count == 1 && found[dark.id] != nil)
        let original = p
        p.tracks[0].isLocked = true
        #expect(throws:StudioError.self) { try ShotGallery.apply(found,to:&p) }
        #expect(p.clip(dark.id) == dark)
        p = original
        try ShotGallery.apply(found,to:&p)
        #expect(p.clip(light.id) == light)
        let c = try await ShotGallery.sample(p,id:dark.id)
        #expect(abs(c.stats.brightness-b.stats.brightness) < abs(a.stats.brightness-b.stats.brightness))
        let median = try ShotGallery.match([a,b],reference:.median)
        #expect(median.count == 2)
        let sample = try ShotGallery.match([a],reference:.still(b.image))
        #expect(sample[dark.id]?.adjustment.exposure ?? 0 > 0)
    }
    @Test func chartProjectionAndFit() throws {
        let rect = Contour(.box,rect:UnitRect(0,0,1,1))
        let ref = try ColorChart.picture()
        let neutral = try ColorChart.calibrate(ref,corners:rect)
        #expect(neutral.before < 0.003)
        let target = ColorChart.sample
        let colors = target.map { RGBA($0.r*0.73+0.07,$0.g*0.89+0.02,$0.b*0.91+$0.r*0.04) }
        let biased = try ColorChart.picture(colors)
        let result = try ColorChart.calibrate(biased,corners:rect)
        #expect(result.before > 0.05 && result.after < 0.005)
        print("Koma: chart RMSE",result.before,result.after)
        var g = ColorGraph();g.nodes = [result.node]
        let size = CGSize(width:1800,height:1200)
        let corrected = FrameRenderer.shared.colorGraph(CIImage(cgImage:biased),g,seconds:0,size:size)
        let output = try #require(FrameRenderer.shared.cgImage(corrected,size:size))
        let check = try ColorChart.calibrate(output,corners:rect)
        #expect(check.before < 0.005)
        var broken = rect;broken.points.swapAt(1,2)
        #expect(throws:StudioError.self) { try ColorChart.centers(broken) }
        #expect(throws:StudioError.self) { try ColorChart.fit(Array(repeating:.black,count:24),target:target) }
        let csv = "R,G,B\n"+target.map { c in [c.r,c.g,c.b].map { String(Int(($0*255).rounded())) }.joined(separator:",") }.joined(separator:"\n")
        #expect(try ColorChart.read(Data(csv.utf8)) == target)
    }
}
