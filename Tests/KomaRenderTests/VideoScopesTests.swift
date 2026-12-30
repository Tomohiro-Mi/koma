import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import KomaRender

@Suite struct VideoScopesTests {
    @Test func fullRangeValuesAndRowPadding() throws {
        let s: [UInt8] = [0,0,0,255, 255,255,255,255, 255,0,0,0,
                          0,0,255,255, 0,255,0,255, 255,255,255,0]
        let v = try #require(s.withUnsafeBufferPointer { VideoScopes.analyze($0.baseAddress!, width: 2, height: 2, row: 12) })
        #expect(v.samples == 4)
        #expect(v.nearBlack == 0.25 && v.nearWhite == 0.25)
        #expect(abs(v.average - (1+0.2126+0.7152)/4) < 0.00001)
        #expect(v.meanRGB == SIMD3<Double>(0.5, 0.5, 0.25))
        #expect(v.waveform.width == 240 && v.parade.width == 240 && v.chroma.width == v.chroma.height)
        let data = try #require(v.waveform.dataProvider?.data)
        let rgba = data as Data
        #expect(rgba[(119*240+60)*4+1] > 60 && rgba[180*4+1] > 60)
        #expect(rgba[(119*240+180)*4+1] < 30)
    }

    @Test func uniformFrameSamplingIsBounded() throws {
        var optional: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 1080, 1920, kCVPixelFormatType_32BGRA, nil, &optional)
        let source = try #require(optional)
        #expect(status == kCVReturnSuccess)
        CVPixelBufferLockBaseAddress(source, [])
        memset(CVPixelBufferGetBaseAddress(source)!, 128, CVPixelBufferGetBytesPerRow(source)*1920)
        CVPixelBufferUnlockBaseAddress(source, [])
        let v = try #require(VideoScopes.analyze(source))
        #expect(v.samples == 360*216 && v.nearBlack == 0 && v.nearWhite == 0)
        #expect(abs(v.average - 128/255.0) < 0.000001)
    }
}
