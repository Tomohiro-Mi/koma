import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(3))) struct ImageSeriesTests {
    @Test func alphaFormatsSequenceAndGaps() async throws {
        let custom = ProcessInfo.processInfo.environment["KOMA_FRAMES"]
        let root=(custom.map { URL(fileURLWithPath:$0) } ?? TimelineTests.folder).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { if custom == nil { try? FileManager.default.removeItem(at:root) } }
        var p=TimelineTests.project([])
        var g=GraphicSpec(.rectangle)
        g.width=0.5;g.height=0.5;g.fill = .white;g.gradient=false
        p.tracks[0].clips=[Clip(content:.graphic(g),start:0,duration:8)]
        var s=ImageSeries()
        s.settings.range=2..<6;s.prefix="日没_";s.first=99;s.digits=4
        for kind in ImageSeries.Kind.allCases {
            s.kind=kind
            let dir=root.appendingPathComponent(kind.rawValue)
            try await s.write(p,to:dir)
            let first=dir.appendingPathComponent(s.filename(99))
            let names=try FileManager.default.contentsOfDirectory(atPath:dir.path)
            #expect(names.count == 4 && names.contains("日没_0102."+kind.suffix))
            let ci=try #require(CIImage(contentsOf:first))
            var rgba=[Float](repeating:0,count:4)
            func read(_ x:Double,_ y:Double) -> Float {
                FrameRenderer.wide.context.render(ci,toBitmap:&rgba,rowBytes:16,bounds:CGRect(x:x,y:y,width:1,height:1),format:.RGBAf,colorSpace:ColorSpaces.srgb)
                return rgba[3]
            }
            let corner=read(0,0),center=read(240,135)
            print("Koma: image sequence",kind.rawValue,corner,center,ci.extent.size)
            #expect(corner == (kind == .jpeg ? 1 : 0) && center>0.99)
            if kind == .png16 || kind == .tiff || kind == .png {
                let src=try #require(CGImageSourceCreateWithURL(first as CFURL,nil))
                let cg=try #require(CGImageSourceCreateImageAtIndex(src,0,nil))
                #expect(cg.bitsPerComponent == (kind == .png ? 8 : 16))
            }
            var files=try await ImageSeries.inspect(first)
            #expect(files.count == 4 && files.frames.count == 4 && files.first == 99)
            if kind != .png16 && kind != .exr { continue }
            try FileManager.default.removeItem(at:dir.appendingPathComponent(s.filename(100)))
            files=try await ImageSeries.inspect(first)
            #expect(files.missing == 1)
            #expect(throws:(any Error).self) { try files.ordered(.error) }
            #expect(try files.ordered(.skip).count == 3)
            #expect(try files.ordered(.hold)[1] == first)
            let result=root.appendingPathComponent(kind.rawValue+".mov")
            try await ImageSeries.convert(files,fps:24,missing:.clear,to:result)
            let movie=AVURLAsset(url:result)
            let track=try #require(try await movie.loadTracks(withMediaType:.video).first)
            let reader=try AVAssetReader(asset:movie)
            let output=AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
            reader.add(output)
            try #require(reader.startReading())
            var alpha=[UInt8]()
            while let sample=output.copyNextSampleBuffer(),let b=sample.imageBuffer {
                try #require(CVPixelBufferLockBaseAddress(b,.readOnly) == kCVReturnSuccess)
                defer { CVPixelBufferUnlockBaseAddress(b,.readOnly) }
                let ptr=try #require(CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to:UInt8.self))
                #expect(ptr[3] < 3)
                alpha.append(ptr[135*CVPixelBufferGetBytesPerRow(b)+240*4+3])
            }
            print("Koma: ProRes 4444 sequence",kind.rawValue,alpha)
            #expect(alpha == [255,0,255,255])
            let seconds=try await movie.load(.duration).seconds
            #expect(abs(seconds-4/24.0)<0.00001)
            await #expect(throws:(any Error).self) { try await s.write(p,to:dir) }
        }
        s.prefix="../"
        await #expect(throws:(any Error).self) { try await s.write(p,to:root.appendingPathComponent("out")) }
    }
}
