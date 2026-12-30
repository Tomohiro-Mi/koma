import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct ScreenKeyerTests {
    let size = CGSize(width:320,height:180)
    let r = FrameRenderer.shared
    let screen = RGBA(0.02,0.85,0.13)
    func image(_ c:RGBA) -> CIImage {
        CIImage(color:CIColor(red:c.r,green:c.g,blue:c.b,alpha:c.a)).cropped(to:CGRect(origin:.zero,size:size))
    }
    func sample(_ image:CIImage,x:Int = 160,y:Int = 90) -> [Double] {
        var data = [Float](repeating:0,count:4)
        r.context.render(image,toBitmap:&data,rowBytes:16,bounds:CGRect(x:x,y:y,width:1,height:1),format:.RGBAf,colorSpace:ColorSpaces.srgb)
        return data.map(Double.init)
    }
    func key(_ c:RGBA,_ spec:ScreenKeyer,_ ref:RGBA? = nil) -> [Double] {
        sample(r.screenKey(image(c),spec,time:0,size:size,reference:{ _ in ref.map(image) }))
    }
    @Test func recoversHairAndGlassCoverage() throws {
        #expect(Kernels.kernel("screenPull") != nil && Kernels.kernel("screenFinish") != nil)
        var k = ScreenKeyer(.hair)
        let neutral = RGBA(0.8,0.8,0.8)
        k.pull.color = screen;k.pull.rebuild = 1;k.pull.floor = 0;k.pull.ceiling = 1
        k.pull.threshold = 0;k.pull.softness = 1;k.shadows = 0
        var alpha = 0.0,rgb = 0.0
        for f in stride(from:0.0,through:1,by:0.025) {
            let got = key(screen.mixed(with:neutral,f),k)
            alpha = max(alpha,abs(got[3]-f))
            for c in got.prefix(3) { rgb = max(rgb,abs(c-0.8*f)) }
        }
        print("Screen matte, 41 known alpha values. Peak alpha error",alpha,"premultiplied RGB",rgb)
        #expect(alpha < 0.002 && rgb < 0.002)
        let red = RGBA(1,0,0,0.22)
        #expect(abs(key(red,k)[3]-0.22)<0.002)
        k.view = .alpha
        #expect(abs(key(red,k)[0]-0.22)<0.002 && key(red,k)[3] > 0.998)
        k.view = .fringe
        #expect(key(screen.mixed(with:neutral,0.5),k)[0] > 0.999)
        k.view = .before
        #expect(abs(key(screen.mixed(with:neutral,0.5),k)[0]-0.5)<0.002)
    }
    @Test func keyTypesAndSpill() throws {
        let blue = RGBA(0.02,0.08,0.94)
        var k = ScreenKeyer(.green)
        #expect(key(screen,k)[3]<0.001 && key(blue,k)[3]>0.999)
        var grass = k
        grass.pull.color = RGBA(0.20,0.584,0.22);grass.samples = [RGBA(0.334,0.722,0.267)]
        #expect(key(RGBA(0.14,0.22,0.35),grass)[3]>0.999 && key(.black,grass)[3]>0.999)
        k.samples = [blue]
        #expect(key(blue,k)[3]<0.001 && key(screen,k)[3]<0.001)
        k.invert = true
        #expect(key(blue,k)[3]>0.999 && key(.black,k)[3]<0.001)
        #expect(key(blue,ScreenKeyer(.blue))[3]<0.001)
        #expect(key(RGBA(0,1,0),ScreenKeyer(.green))[3] < 0.001)
        #expect(key(RGBA(0,0,1),ScreenKeyer(.blue))[3] < 0.001)
        #expect(key(.black,ScreenKeyer(.black))[3]<0.001 && key(.white,ScreenKeyer(.black))[3]>0.999)
        #expect(key(.black,ScreenKeyer(.white))[3]>0.999 && key(.white,ScreenKeyer(.white))[3]<0.001)
        var diff = ScreenKeyer(.difference)
        diff.plate = UUID()
        #expect(key(screen,diff,nil)[3]>0.99 && key(screen,diff,screen)[3]<0.001 && key(blue,diff,screen)[3]>0.998)
        var spill = ScreenKeyer(.green)
        spill.pull.spill = 1;spill.spillRange = 1;spill.protectLights = 0
        let cast = RGBA(0.46,0.56,0.49)
        let corrected = key(cast,spill)
        #expect(corrected[3] > 0.99 && corrected[1] < 0.50)
        spill.view = .spill
        #expect(key(cast,spill)[1] > 0.06)
        spill.view = .check;spill.median = true;spill.pull.shrink = 7.5
        #expect(key(screen,spill)[3] > 0.999)
        var invalid = spill;invalid.pull.floor = 1
        #expect(throws:StudioError.self) { try invalid.validate() }
    }
    @Test func linkedMasksAndTime() throws {
        var p = TimelineTests.project([])
        let c = Clip(content:.background(.init(.solid,screen)),start:0,duration:90)
        var white = Clip(content:.background(.init(.solid,.white)),start:0,duration:90)
        var r = RegionEffect()
        r.mode = .keep;r.feather = 0;r.path = AnimatedContour(Contour(.box,rect:UnitRect(0.1,0.1,0.6,0.8)))
        white.rig.regions = [r]
        var hole = white;hole.id = UUID()
        r.path = AnimatedContour(Contour(.box,rect:UnitRect(0.4,0.2,0.2,0.6)))
        hole.rig.regions = [r]
        p.tracks[0].clips = [c];p.tracks[1].clips = [white]
        let lane = p.addTrack(.video);p.tracks[lane].clips = [hole]
        var k = ScreenKeyer(.green)
        k.keep = LayerMatte(white.id,mode:.luma);k.remove = LayerMatte(hole.id)
        k.record(0,k.pull);k.pull.spill = 0.0;k.record(2,k.pull)
        #expect(abs(k.sample(1).spill-0.4)<0.001)
        var rig = c.rig;rig.keyer = k;try p.setRig(c.id,rig)
        p.split(c.id,at:25);p.split(white.id,at:30)
        let pid = p.tracks[0].clips[1].id
        let still = self.r.render(RenderPlan(p),frame:35,size:size) { _ in nil }
        #expect(sample(still,x:70)[1]>0.80 && sample(still,x:160)[1]<0.01 && sample(still,x:282)[1]<0.01)
        let clip = try #require(p.clip(pid))
        let spill = try #require(clip.rig.keyer?.sample(clip.designTime(5,fps:30)).spill)
        #expect(abs(spill-0.4)<0.00001)
        var cycle = hole.rig;cycle.parent = RigLink(c.id)
        #expect(throws:StudioError.self) { try p.setRig(hole.id,cycle) }
        _ = try ProjectFile.decode(ProjectFile.encode(p))
        let compound = try p.makeCompound(Set(p.tracks.flatMap(\.clips).map(\.id)),name:"Key")
        #expect(sample(self.r.render(RenderPlan(p),frame:32,size:size) { _ in nil },x:70)[1] > 0.8)
        _ = try p.unpackSequence(compound)
        let clone = p.duplicate(Set(p.tracks.flatMap(\.clips).map(\.id)))
        #expect(clone.count == 5)
        try p.validateLayers()
        #expect(sample(self.r.render(RenderPlan(p),frame:127,size:size) { _ in nil },x:70)[1] > 0.8)
    }
    @Test func cleanPlateAndSwatches() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("plate.mov")
        try await SampleMedia.movie(url,size:size,seconds:1,fps:12,tone:0) { time,size in
            let rect = CGRect(origin:.zero,size:size)
            let base = CIImage(color:.green).cropped(to:rect)
            let side = CIImage(color:.blue).cropped(to:CGRect(x:160,y:0,width:160,height:180)).composited(over:base)
            if time < 0.5 { return side }
            return CIImage(color:.red).cropped(to:CGRect(x:90,y:50,width:140,height:80)).composited(over:side)
        }
        let item = try #require(await MediaImporter.item(url))
        var p = TimelineTests.project([item],fps:12)
        p.settings = ProjectSettings(width:320,height:180,fps:12)
        let c = Clip(content:.media(item.id),start:0,duration:12)
        let cover = Clip(content:.background(.init(.solid,.white)),start:0,duration:12)
        p.tracks[0].clips = [c];p.tracks[1].clips = [cover]
        let before = try await Exporter.still(p,frame:1,isolate:c.id)
        let swatches = ScreenSampling.swatches(before,in:CGRect(x:0,y:0,width:1,height:1))
        #expect(swatches.contains { $0.g > 0.9 && $0.b < 0.1 })
        #expect(swatches.contains { $0.b > 0.9 && $0.g < 0.1 })
        var k = ScreenKeyer(.difference)
        k.still = try await ScreenSampling.plate(p,for:c.id,at:1)
        p.tracks[1].clips = []
        p.update(c.id) { $0.rig.keyer = k }
        let ready = try ProjectFile.decode(ProjectFile.encode(p))
        let final = CIImage(cgImage:try await Exporter.still(ready,frame:9))
        let left = sample(final,x:32),right = sample(final,x:284),middle = sample(final,x:175)
        print("Embedded plate, background and foreground RGB",left,right,middle)
        #expect(left[1] < 0.05 && right[2] < 0.05 && middle[0] > 0.9)
    }
}
