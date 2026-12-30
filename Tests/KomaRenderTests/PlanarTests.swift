import CoreImage
import Foundation
import Testing
import simd
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct PlanarTests {
    @Test func fitsWithOutliers() throws {
        let h = simd_double3x3(rows:[.init(1.021,0.045,0.033),.init(-0.029,0.968,0.007),.init(0.082,-0.017,1)])
        var pairs = [PlanarSolve.Pair]()
        for j in 0..<7 { for i in 0..<9 {
            let a = SIMD2(0.2+Double(i)*0.075,0.12+Double(j)*0.091)
            var b = try #require(PlanarSolve.project(h,a))
            if (i+j*9)%4 == 0 { b += SIMD2(0.07,-0.13) }
            pairs.append(.init(a:a,b:b))
        } }
        let solution = try #require(PlanarSolve.solve(pairs,size:SIMD2(1280,720)))
        #expect(solution.inliers == 47)
        #expect(solution.error < 0.00001)
        let p = SIMD2(0.22,0.7)
        let expected = try #require(PlanarSolve.project(h,p)), predicted = try #require(solution.point(p))
        #expect(simd_length(expected-predicted) < 1e-7)
        let flat = (0..<22).map { k in PlanarSolve.Pair(a:SIMD2(Double(k),0),b:SIMD2(Double(k),0)) }
        #expect(PlanarSolve.solve(flat,size:SIMD2(11,9)) == nil)
    }

    @Test func tracksVideoBelowInsert() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mov")
        defer { try? FileManager.default.removeItem(at:url) }
        let size = CGSize(width:320,height:180)
        let base = try #require(PixelBuffers.draw(320,180) { ctx in
            ctx.setFillColor(CGColor(gray:0.15,alpha:1));ctx.fill(CGRect(origin:.zero,size:size))
            for i in 0..<230 {
                let x = (i*171+i*i*53)%292,y = (i*29+i*i*7)%158
                ctx.setFillColor(CGColor(gray:i%3 == 0 ? 0.98 : 0.63,alpha:1))
                ctx.fill(CGRect(x:x+4,y:y+6,width:i%11+3,height:i%9+2))
            }
        })
        try await SampleMedia.movie(url,size:size,seconds:1,fps:12,tone:0) { t,s in
            let i = (t*12).rounded()
            return base.transformed(by:CGAffineTransform(translationX:2*i,y:-i)).cropped(to:CGRect(origin:.zero,size:s))
        }
        let item = try #require(await MediaImporter.item(url))
        var p = TimelineTests.project([item],fps:12)
        p.settings = .init(width:320,height:180,fps:12)
        let bg = Clip(content:.media(item.id),start:0,duration:12)
        let overlay = Clip(content:.background(BackgroundSpec(.solid,RGBA(1,0,0))),start:0,duration:12)
        p.tracks[0].clips = [bg];p.tracks[1].clips = [overlay]
        let start = Contour(.box,rect:UnitRect(0.14,0.13,0.61,0.58))
        let solved = try await PlanarTracker.pin(p,insert:overlay.id,outline:AnimatedContour(start),from:0,through:11)
        #expect(solved.count == 12 && solved.weak.count <= 2)
        let last = solved.warp.value(at:11.0/12)
        let delta = zip(last.points,start.points).map { hypot(($0.x-$1.x)*320-22,($0.y-$1.y)*180-11) }
        print("Planar video corner errors",delta,solved.residual)
        #expect(delta.allSatisfy({$0 < 2.6}))
        let back = try await PlanarTracker.pin(p,insert:overlay.id,outline:solved.warp,from:11,through:0)
        let initial = back.warp.value(at:0)
        print("Planar roundtrip",zip(initial.points,start.points).map { hypot(($0.x-$1.x)*320,($0.y-$1.y)*180) })
        #expect(zip(initial.points,start.points).allSatisfy({ hypot($0.x-$1.x,$0.y-$1.y) < 0.02 }))
        p.update(overlay.id) { $0.rig.warp = back.warp }
        _ = try ProjectFile.decode(ProjectFile.encode(p))
        await #expect(throws:StudioError.self) { _ = try await PlanarTracker.pin(p,insert:bg.id,outline:solved.warp,from:0,through:11) }
    }
}

