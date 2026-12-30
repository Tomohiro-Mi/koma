import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(3))) struct LayerRigTests {
    private func card(_ color:RGBA, duration:Int = 60) -> Clip {
        Clip(content:.background(BackgroundSpec(.solid,color)),start:0,duration:duration,name:"card")
    }
    private let size = CGSize(width:320,height:180)
    private func render(_ p:Project, _ frame:Double = 0) -> CIImage {
        FrameRenderer.shared.render(RenderPlan(p),frame:frame,size:size) { _ in nil }
    }
    private func pixel(_ image:CIImage,_ x:Int,_ y:Int) -> [UInt8] {
        var data = [UInt8](repeating:0,count:4)
        FrameRenderer.shared.context.render(image,toBitmap:&data,rowBytes:4,bounds:CGRect(x:x,y:179-y,width:1,height:1),format:.RGBA8,colorSpace:ColorSpaces.srgb)
        return data
    }
    @Test func matteAndParentWithSplitNestedSource() throws {
        var c = card(RGBA(1,0,0)), key = card(.white)
        var region = RegionEffect()
        region.path = AnimatedContour(Contour(.box,rect:UnitRect(0.1,0.20,0.3,0.30)))
        region.feather = 0; region.mode = .keep
        key.rig.regions = [region]
        var mask = LayerMatte(key.id)
        c.rig.matte = mask
        var p = TimelineTests.project([])
        p.tracks[0].clips = [c]; p.tracks[1].clips = [key]
        try p.validateLayers()
        let a = render(p)
        #expect(pixel(a,60,55)[0] > 244 && pixel(a,60,55)[1] < 10)
        #expect(pixel(a,55,140)[0] < 10)
        mask.mode = .inverseLuma; c.rig.matte = mask; p.tracks[0].clips = [c]
        let b = render(p)
        #expect(pixel(b,60,55)[0] < 12 && pixel(b,55,140)[0] > 240)
        let split = p.split(key.id,at:20)
        let second = try #require(split)
        #expect(pixel(render(p,30),60,55)[0] < 12)
        var cycle = key.rig; cycle.parent = RigLink(c.id)
        #expect(throws:StudioError.self) { try p.setRig(second,cycle) }
        let id = try p.makeCompound([c.id,key.id,second],name:"matte group")
        #expect(pixel(render(p,32),60,55)[0] < 12)
        #expect(pixel(render(p,32),55,140)[0] > 240)
        let done = try p.unpackSequence(id)
        #expect(done.count == 3)
        #expect(pixel(render(p,39),60,55)[0] < 12)
        let copied = p.duplicate(done)
        #expect(copied.count == 3)
        #expect(pixel(render(p,95),60,55)[0] < 12)
        #expect(pixel(render(p,95),55,140)[0] > 240)
    }
    @Test func expressionAndPerspective() throws {
        let f = try MotionExpression("if(time<1, ease(0,1,time), value + 2^3^2 + pingpong(time,1))")
        #expect(f.evaluate(value:0,time:0.5,fps:30,duration:4) == 0.5)
        #expect(f.evaluate(value:3,time:1.5,fps:30,duration:4) == 515.5)
        #expect(throws:StudioError.self) { try MotionExpression("1 + 2()") }
        #expect(throws:StudioError.self) { try MotionExpression("foo(2)") }
        #expect(throws:StudioError.self) { try MotionExpression(String(repeating:"-",count:60)+"2") }
        let protect = try MotionExpression("sqrt(-1)")
        #expect(protect.evaluate(value:10,time:0,fps:30,duration:1) == 10)
        var p = TimelineTests.project([])
        var c = card(RGBA(1,0,0))
        c.rig.formulas = [Modulation(.opacity,"0.5 + 0.5*sin(time*pi)")]
        c.rig.warp = AnimatedContour(Contour(.box,rect:UnitRect(0.25,0.1,0.5,0.5)))
        p.tracks[0].clips = [c]
        let a = render(p,15)
        #expect(pixel(a,155,60)[0] > 245)
        #expect(pixel(a,40,50)[0] < 20)
        #expect(pixel(a,150,140)[0] < 20)
        #expect(pixel(render(p,45),155,60)[0] < 10)
        _ = p.split(c.id,at:23)
        #expect(pixel(render(p,45),155,60)[0] < 10)
    }
    @Test func motionBlurAveragesMovingEdges() throws {
        var p = TimelineTests.project([])
        var c = card(RGBA(1,0,0))
        c.rig.formulas = [Modulation(.x,"0.25 + (frame - 5)*0.12")]
        c.rig.shutter = 1
        p.tracks[0].clips = [c]
        let a = render(p,5)
        #expect((65...192).contains(Int(pixel(a,80,90)[0])))
        #expect(pixel(a,10,60)[0] < 10 && pixel(a,125,80)[0] > 245)
        var child = card(RGBA(0,1,0))
        child.rig.parent = RigLink(c.id)
        child.transform.scale = 0.15
        p.tracks[1].clips = [child]
        #expect(pixel(render(p,5),240,90)[1] > 240)
    }
    @Test func fillsPatchAndTracksRenderedVideo() async throws {
        let url = TimelineTests.folder.appendingPathComponent(UUID().uuidString+".mov")
        try FileManager.default.createDirectory(at:TimelineTests.folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:url) }
        try await SampleMedia.movie(url,size:size,seconds:1,fps:30,tone:0) { t,s in
            let base = CIImage(color:.blue).cropped(to:CGRect(origin:.zero,size:s))
            return CIImage(color:.red).cropped(to:CGRect(x:48+120*t,y:90,width:32,height:36)).composited(over:base)
        }
        let item = try #require(await MediaImporter.item(url))
        var p = TimelineTests.project([item])
        p.settings = ProjectSettings(width:320,height:180,fps:30)
        var c = Clip(content:.media(item.id),start:0,duration:30)
        var region = RegionEffect()
        region.path = AnimatedContour(Contour(.box,rect:UnitRect(0.14,0.28,0.12,0.24)))
        region.mode = .fill; region.feather = 0
        c.rig.regions = [region]
        p.tracks[0].clips = [c]
        let motion = try await RegionTracker.track(p,clipID:c.id,regionID:region.id,from:0,method:.patch)
        #expect(motion.points.count == 30)
        var back = p
        back.update(c.id) { $0.rig.regions[0].path.track = motion }
        let reverse = try await RegionTracker.track(back,clipID:c.id,regionID:region.id,from:29,through:0,method:.patch)
        #expect(reverse.points.count == 30)
        #expect(abs((reverse.points.first?.x ?? 0)-0.2) < 0.04)
        #expect(reverse.points.last?.seconds == motion.points.last?.seconds)
        #expect(abs((motion.points.last?.x ?? 0)-0.5625) < 0.04)
        let frame = CIImage(color:.red).cropped(to:CGRect(x:48,y:90,width:32,height:36))
            .composited(over:CIImage(color:.blue).cropped(to:CGRect(origin:.zero,size:size)))
        let clean = FrameRenderer.shared.regionPass(frame,c,RenderPlan(p),0,size)
        let color = pixel(clean,61,73)
        #expect(color[0] < 25 && color[2] > 220)
        let vision = try await RegionTracker.track(p,clipID:c.id,regionID:region.id,from:0,method:.subject)
        #expect(vision.points.count == 30)
        #expect(abs((vision.points.last?.x ?? 0)-0.5625) < 0.08)
    }
}
