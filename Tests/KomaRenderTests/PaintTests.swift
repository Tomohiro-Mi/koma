import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct PaintTests {
    private let u = CompositePassTests()
    private func mark(_ mode:PaintLayer.Stroke.Mode,_ x:Double,_ y:Double,_ size:Double = 0.12)->PaintLayer.Stroke {
        var v = PaintLayer.Stroke()
        v.record(x:x,y:y,force:1,elapsed:0)
        v.mode = mode;v.color = RGBA(1,0,0);v.softness = 0;v.diameter = size
        return v
    }
    @Test func drawingDurationAndAlpha() throws {
        var p = PaintLayer()
        var stroke = mark(.brush,0.15,0.25,0.18)
        stroke.record(x:0.85,y:0.25,force:1,elapsed:1)
        stroke.timing = .write;stroke.time = 1;stroke.span = 2
        p.strokes = [stroke]
        func img(_ time:Double)->CIImage {
            u.r.paintPass(u.image(.black),p,time:time,size:u.size,regions:[],reference:{ _ in nil })
        }
        #expect(u.sample(img(0.8),49,135)[0]<0.01)
        #expect(u.sample(img(2),150,135)[0]>0.99)
        #expect(u.sample(img(2),238,135)[0]<0.01)
        #expect(u.sample(img(3),255,135)[0]>0.99)
        let erase = mark(.restore,0.5,0.25)
        var hole = mark(.hole,0.75,0.25)
        hole.timing = .frame;hole.time = 3;hole.span = 1/30
        p.strokes += [erase,hole]
        #expect(u.sample(img(3),160,135)[0]<0.01)
        #expect(u.sample(img(3),160,135)[3]>0.99)
        #expect(u.sample(img(3),240,135)[3]<0.01)
        #expect(u.sample(img(3+1/30),240,135)[3]>0.99)
        #expect(u.sample(img(3),140,135)[0]>0.99)
        p.transparent = true
        #expect(u.sample(img(3),160,135)[3]<0.01)
        #expect(u.sample(img(3),140,135)[0]>0.99)
        #expect(try PaintLayer.read(p.archive()) == p)
        let q = p.timed { $0*3-2 }
        #expect(q.strokes[0].span == 6)
        #expect(q.strokes[0].time == 1)
    }
    @Test func pressureAndClones() throws {
        var p = PaintLayer()
        var stroke = mark(.brush,0.15,0.75,0.2)
        stroke.pressure = true;stroke.points[0].z = 0.1;stroke.record(x:0.85,y:0.75,force:1,elapsed:0.5)
        p.strokes = [stroke]
        let input = u.image(RGBA(0,1,0)).cropped(to:CGRect(x:23,y:120,width:18,height:30)).composited(over:u.image(.black))
        func img()->CIImage { u.r.paintPass(input,p,time:0,size:u.size,regions:[],reference:{ _ in u.image(.white) }) }
        #expect(u.sample(img(),50,36)[0]<0.01)
        #expect(u.sample(img(),262,36)[0]>0.99)
        var clone = mark(.clone,0.75,0.5,0.3)
        clone.source = SIMD2(0.1,0.25)
        p.strokes.append(clone)
        #expect(u.sample(img(),240,90)[1]>0.99)
        #expect(u.sample(img(),221,90)[1]<0.01)
        p.strokes[1].copyScale = 3
        #expect(u.sample(img(),221,90)[1]>0.99)
        p.strokes[1].sample = .other;p.strokes[1].layer = UUID()
        #expect(u.sample(img(),240,90)[0]>0.99)
        #expect(try PaintLayer.read(p.archive()).strokes[1].layer == nil)
        p.strokes[0].points[0].z = -.infinity
        #expect(throws:StudioError.self) { try p.validate() }
    }
    @Test func maintainColourAcrossBatches() throws {
        var p = PaintLayer()
        p.strokes = (0..<124).map { i in
            mark(.brush,Double(i%16)/16,Double(i/16)/10,0.05)
        }
        p.strokes.append(mark(.restore,0.5,0.5,0.07))
        let image = u.r.paintPass(u.image(.black),p,time:0,size:u.size,regions:[],reference:{ _ in nil })
        #expect(u.sample(image,160,90)[0]<0.01)
        #expect(u.sample(image,200,90)[0]>0.99)
        #expect(u.sample(image,40,162)[0]>0.99)
    }
}
