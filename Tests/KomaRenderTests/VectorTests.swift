import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct VectorTests {
    let size = CGSize(width:320,height:180)
    private func pixel(_ image:CIImage,_ x:Int,_ y:Int) -> [UInt8] {
        var data = [UInt8](repeating:0,count:4)
        FrameRenderer.shared.context.render(image,toBitmap:&data,rowBytes:4,bounds:CGRect(x:x,y:179-y,width:1,height:1),format:.RGBA8,colorSpace:ColorSpaces.srgb)
        return data
    }
    private func frame(_ p:Project,_ f:Double) -> CIImage {
        FrameRenderer.shared.render(RenderPlan(p),frame:f,size:size) { _ in nil }
    }
    @Test func arcAndAnimation() throws {
        let circle = VectorSubpath.circle(aspect:16/9)
        let curve = circle.route(in:size)
        #expect(abs(curve.length-2*Double.pi*0.34*180) < 0.3)
        #expect(abs(curve.sample(0.25).point.x-221.2) < 0.1)
        #expect(abs(circle.reversed().route(in:size).sample(0.25).point.x-98.8) < 0.1)
        var route = MotionRoute()
        route.path = VectorSubpath([CurveKnot(0.2,0.25),CurveKnot(0.8,0.25)])
        route.loop = .alternate;route.duration = 1
        #expect(route.position(at:1.5) == 0.5)
        var c = Clip(content:.graphic(GraphicSpec(.ellipse)),start:0,duration:90,name:"test")
        c.graphic?.fill = .white;c.graphic?.gradient = false;c.graphic?.width = 0.15;c.graphic?.height = 0.15
        c.rig.route = route
        var p = TimelineTests.project([]);p.tracks[0].clips = [c]
        #expect(pixel(frame(p,0),64,45)[0] > 240)
        #expect(pixel(frame(p,0),160,45)[0] < 10)
        #expect(pixel(frame(p,15),160,45)[0] > 240)
        _ = p.split(c.id,at:19)
        #expect(pixel(frame(p,30),256,45)[0] > 240)
        #expect(pixel(frame(p,45),160,45)[0] > 240)
    }
    @Test func lettersDrawOnRoute() throws {
        var route = MotionRoute()
        route.mode = .letters;route.path = VectorSubpath([CurveKnot(0.1,0.25),CurveKnot(0.9,0.25)])
        route.duration = 2;route.ease = false
        let text = TitleSpec(elements:[.text("Koma 動画",font:"HiraginoSans-W7",size:0.10)])
        var c = Clip(content:.title(text),start:0,duration:90,name:"Text")
        c.rig.route = route
        var p = TimelineTests.project([]);p.tracks[0].clips = [c]
        func center(_ frame:CIImage) -> CGPoint {
            var pixels = [UInt8](repeating:0,count:320*180*4)
            FrameRenderer.shared.context.render(frame,toBitmap:&pixels,rowBytes:320*4,bounds:CGRect(origin:.zero,size:size),format:.RGBA8,colorSpace:ColorSpaces.srgb)
            var sum = 0.0,x = 0.0,y = 0.0
            for i in 0..<(320*180) where pixels[4*i] > 125 { sum += 1; x += Double(i%320);y += Double(i/320) }
            return CGPoint(x:x/max(1,sum),y:y/max(1,sum))
        }
        // A complete bitmap is laid out top row first. Check that against
        // a one-line Core Image region addressed from the bottom left.
        let sample = frame(p,15)
        #expect((65..<150).contains { pixel(sample,$0,45)[0] > 125 })
        #expect(!(65..<150).contains { pixel(sample,$0,135)[0] > 125 })
        let a = center(sample),b = center(frame(p,45))
        print("Koma: text path",a,b)
        #expect(abs(a.y-45) < 5 && abs(b.y-45) < 5)
        #expect(abs(b.x-a.x-128) < 1)
    }
    @Test func svgRoundTripAndRasters() throws {
        let data = Data(##"""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 320 180">
          <defs><linearGradient id="r"><stop offset="0" stop-color="#f00"/><stop offset="100%" stop-color="blue"/></linearGradient></defs>
          <g transform="translate(10 20) scale(2)">
            <rect x="0" y="0" width="80" height="25" rx="3" fill="url(#r)"/>
            <path id="A" d="M0 35h60v35H0Z M10 45h40v10H10Z" fill="#0f0" fill-rule="evenodd"/>
          </g>
          <circle cx="240" cy="50" r="20" style="fill:#ff0;stroke:none"/>
          <path id="stroke" fill="none" d="M200 81 l.5-.6 h1 V82 q10 20 20 0t20 0 c0-5 10 5 10 0s5 2 10 0 a5 5 45 0 1 10 0" stroke="#888"/>
          <path d="M180 145 L300 145" stroke="white" stroke-width="8" fill="none"/>
        </svg>
        """##.utf8)
        let parsed = try SVGArtwork.read(data,canvas:size,fit:1.0)
        #expect(parsed.notes.isEmpty && parsed.artwork.shapes.count == 5)
        let data2 = try SVGArtwork.write(parsed.artwork,canvas:size)
        let next = try SVGArtwork.read(data2,canvas:size,fit:1)
        #expect(next.notes.isEmpty)
        for art in [parsed.artwork,next.artwork] {
            var g = GraphicSpec(.path);g.art = art
            let image = try #require(GraphicRenderer.image(g,size:size,time:0,progress:1,pulse:0))
            #expect(pixel(image,16,32)[0] > 235 && pixel(image,164,32)[2] > 235)
            #expect(pixel(image,16,120)[1] > 240 && pixel(image,64,120)[3] == 0)
            #expect(pixel(image,240,50)[0] > 240 && pixel(image,266,50)[3] == 0)
            #expect(pixel(image,288,145)[0] > 240)
            let mid = try #require(GraphicRenderer.image(g,size:size,time:1,progress:0.5,pulse:0))
            #expect(pixel(mid,200,145)[0] > 240 && pixel(mid,288,145)[3] == 0)
        }
    }
    @Test func malformedImport() throws {
        for bad in ["M 0 0 H 4 Z 7","A12 8 0 1 0 4 3","M10 10 q x","M 0,0 a 1 3 4 2 0 3 1","M1e999,1 10,10","M1 1x10 10"] {
            let s = "<svg viewBox=\"0 0 10 10\"><path d=\"\(bad)\"/></svg>"
            #expect(throws:StudioError.self) { try SVGArtwork.read(Data(s.utf8),canvas:size) }
        }
        let external = "<!DOCTYPE svg [<!ENTITY n 'x'>]><svg viewBox=\"0 0 10 10\"><circle r=\"1\"/></svg>"
        #expect(throws:StudioError.self) { try SVGArtwork.read(Data(external.utf8),canvas:size) }
    }
}
