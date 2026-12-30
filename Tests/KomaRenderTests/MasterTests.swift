import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(4))) struct MasterTests {
    var fixture:URL? { ProcessInfo.processInfo.environment["KOMA_COLOR_BARS"].map { URL(fileURLWithPath:$0,isDirectory:true) } }

    private func first(_ file:URL,format:OSType) async throws -> CVPixelBuffer {
        let asset = AVURLAsset(url:file)
        let tracks = try await asset.loadTracks(withMediaType:.video)
        let track = try #require(tracks.first)
        let reader = try AVAssetReader(asset:asset)
        let out = AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:format])
        reader.add(out)
        try #require(reader.startReading())
        defer { reader.cancelReading() }
        let sample = try #require(out.copyNextSampleBuffer())
        return try #require(sample.imageBuffer)
    }
    @Test func alphaAndOpaque() async throws {
        let folder = fixture ?? TimelineTests.folder
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var p = TimelineTests.project([])
        var g = GraphicSpec(.ellipse)
        g.width = 0.4;g.height = 0.4;g.fill = .white;g.gradient = false
        let c = Clip(content:.graphic(g),start:0,duration:8)
        p.tracks[0].clips = [c]
        var s = ExportSettings()
        s.format = .prores; s.shortSide = 0;s.evensLoudness = false;s.transparent = true
        #expect(s.validity != nil)
        for format in [ProResFlavor.rgba,.xq] {
            s.proRes = format
            let url = folder.appendingPathComponent("alpha-\(format.rawValue).mov")
            try await Exporter().run(p,s,to:url) { _ in }
            let b = try await first(url,format:kCVPixelFormatType_32BGRA)
            try #require(CVPixelBufferLockBaseAddress(b,.readOnly) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(b,.readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to:UInt8.self))
            let center = base[CVPixelBufferGetBytesPerRow(b)*135+240*4+3]
            print("Koma: ProRes alpha",format.rawValue,base[3],center)
            #expect(base[3] < 3 && center >= 252)
        }
    }
    @Test func gradientRoundTrip() async throws {
        guard let folder = fixture else { return }
        func scan(_ buffer:CVPixelBuffer) throws -> [Int] {
            try #require(CVPixelBufferLockBaseAddress(buffer,.readOnly) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
            let ptr = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer,0)?.assumingMemoryBound(to:UInt16.self))
            let y = CVPixelBufferGetBytesPerRowOfPlane(buffer,0)*32
            return (0..<1024).map { Int(ptr[y+$0] >> 6) }
        }
        for (signal,filename) in [(VideoSignal.rec709,"bt709"),(.hlg,"arib-std-b67"),(.pq,"smpte2084"),(.p3,"bt709")] {
            let file = folder.appendingPathComponent(filename+".mov")
            let item = try #require(await MediaImporter.item(file))
            var p = Project(name:"Ramp",settings:ProjectSettings(width:1024,height:128,fps:24))
            p.media = [item];p.tracks[0].clips = [Clip(content:.media(item.id),start:0,duration:10)]
            let src = try scan(await first(file,format:kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange))
            for format in [ExportSettings.Format.prores,.hevc] {
                var s = ExportSettings();s.format = format;s.quality = .best
                s.shortSide = 0;s.evensLoudness = false;s.signal = signal;s.proRes = .hq
                let url = folder.appendingPathComponent("graded-\(signal.rawValue)-\(format.rawValue)."+format.fileExtension)
                try await Exporter().run(p,s,to:url) { _ in }
                let buffer = try await first(url,format:kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                let row = try scan(buffer)
                let distinct = Set(row).count
                let diffs = zip(src,row).map { abs($0-$1) }
                let avg = Double(diffs.reduce(0,+))/1024
                print("Koma: \(signal.rawValue) \(format.rawValue) steps \(distinct) mean \(avg) max \(diffs.max() ?? -1) samples",[0,128,256,512,768,938,1023].map {row[$0]})
                #expect(distinct > (format == .hevc ? 300 : 500))
                if signal == .p3 {
                    // The 709 (1.96 gamma) gray ramp is converted to the P3 sRGB transfer.
                    #expect(abs(row[512]-541) <= 5)
                } else { #expect(avg < (format == .hevc ? 7.0 : 4.0)) }
                #expect(CVBufferCopyAttachment(buffer,kCVImageBufferColorPrimariesKey,nil) as? String == signal.primaries)
                #expect(CVBufferCopyAttachment(buffer,kCVImageBufferTransferFunctionKey,nil) as? String == signal.transfer)
            }
        }
    }
}
