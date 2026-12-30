import CoreImage
import Foundation
import simd
import Testing
@testable import KomaRender
@testable import KomaCore

@Suite(.serialized,.timeLimit(.minutes(2))) struct LensTests {
    @Test func generatedLines() throws {
        let size = CGSize(width:1920,height:1080)
        for kind in 0..<4 {
            var q = LensProfile.preset(.wide)
            if kind == 1 { q.p1.value = 0.01;q.p2.value = -0.005 }
            if kind>=2 { q.centerX.value = 0.468;q.centerY.value = 0.53 }
            if kind == 3 { q.fisheye = true }
            let model = q.model(at:0,size:size)
            var guides = [LensProfile.Guide]()
            for i in [0.02,0.15,0.23,0.31,0.67,0.73,0.84,0.96] {
                for vertical in [false,true] {
                    let points = (0...30).map { n in
                        let x = Double(n)/30
                        return model.warp(vertical ? SIMD2(i,x):SIMD2(x,i))
                    }
                    guides.append(.init(points))
                }
            }
            var p = LensProfile()
            p.fisheye = q.fisheye
            let result = try p.fit(guides,time:0,size:size,order:2,tangential:kind==1,recenter:kind>=2)
            let estimate = result.profile
            #expect(result.original>10 && result.corrected<1e-6)
            #expect(abs(estimate.k1.value-q.k1.value)<1e-6)
            #expect(abs(estimate.k2.value-q.k2.value)<1e-6)
            #expect(abs(estimate.centerX.value-q.centerX.value)<1e-6)
            #expect(abs(estimate.p2.value-q.p2.value)<1e-6)
            #expect(try estimate.fitting(at:0,size:size)<1)
            #expect(try LensProfile.read(estimate.archive()) == estimate)
            #expect(throws:StudioError.self) { _ = try p.fit([],time:0,size:size) }
        }
    }
    @Test func curvedGridAutomaticAndActualKernels() throws {
        #expect(Kernels.kernel("lensCorrection") != nil)
        let size = CGSize(width:1280,height:720)
        let rect = CGRect(origin:.zero,size:size)
        let raw = try #require(PixelBuffers.draw(1280,720) { ctx in
            ctx.setFillColor(CGColor(gray:0.09,alpha:1));ctx.fill(rect)
            ctx.setFillColor(CGColor(gray:0.96,alpha:1))
            for x in stride(from:20,to:1280,by:155) { ctx.fill(CGRect(x:x-2,y:0,width:5,height:720)) }
            for y in stride(from:26,to:720,by:111) { ctx.fill(CGRect(x:0,y:y-2,width:1280,height:5)) }
        })
        let renderer = FrameRenderer.shared
        for k in [0.0,-0.19,0.082,-0.055] {
            var lens = LensProfile()
            lens.k1.value = k;lens.k2.value = -k*0.22;lens.reversed = true
            let image = renderer.lensPass(raw,lens,time:0,size:size)
            let cg = try #require(renderer.context.createCGImage(image,from:rect))
            let guides = try LensEdges.detect(cg)
            #expect(guides.count>=8)
            let fit = try LensProfile().fit(guides,time:0,size:size,order:2)
            #expect(abs(k-fit.profile.k1.value)<0.018)
            #expect(fit.corrected < 0.35)
            let corrected = renderer.lensPass(image,fit.profile,time:0,size:size)
            let read = CompositePassTests()
            #expect(read.sample(corrected,174,311)[0]>0.78)
            #expect(read.sample(corrected,182,311)[0]<0.24)
        }
    }
}

