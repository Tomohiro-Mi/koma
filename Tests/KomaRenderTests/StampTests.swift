import Foundation
import AVFoundation
import Testing
import CoreImage
import ImageIO
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(3))) struct StampTests {
    @Test func captureFrameNumbersAndAudio() async throws {
        let m=try await TimelineTests.source("sequence-video",seconds:2)
        var p=TimelineTests.project([m])
        p.tracks[0].clips=[Clip(content:.media(m.id),start:0,duration:60)]
        var stamp=ReviewStamp()
        stamp.text="社内確認";stamp.number=true;stamp.sourceTime=true;stamp.sourceName=true
        p.settings.timecodeOffset=108000
        let plan=RenderPlan(p,stamp:stamp)
        let label=stamp.label(plan,13)
        #expect(label.contains("01:00:00:13") && label.contains("SRC 00:00:00:13") && label.contains("sequence-video"))
        var options=ImageSeries()
        options.settings.range=13..<19;options.audio=true;options.alpha=false
        let folder=TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        try await options.write(p,to:folder)
        let frames=try (1...6).map { i in
            let src=try #require(CGImageSourceCreateWithURL(folder.appendingPathComponent(options.filename(i)) as CFURL,nil))
            let im=try #require(CGImageSourceCreateImageAtIndex(src,0,nil))
            return SampleMedia.decode(im)
        }
        let wave=try AVAudioFile(forReading:folder.appendingPathComponent("Mix.wav"))
        print("Koma: image series range",frames,"PCM frames",wave.length)
        #expect(frames==Array(13..<19) && wave.length==9600)
    }

    @Test func movieAlphaAndPartial() async throws {
        let folder=(ProcessInfo.processInfo.environment["KOMA_FRAMES"].map { URL(fileURLWithPath:$0) } ?? TimelineTests.folder)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var p=TimelineTests.project([])
        var g=GraphicSpec(.ellipse);g.width=0.4;g.height=0.4;g.gradient=false;g.fill = .white
        p.tracks[0].clips=[Clip(content:.graphic(g),start:0,duration:8)]
        var settings=ExportSettings();settings.shortSide=0;settings.stamp=ReviewStamp();settings.evensLoudness=false
        for format in [ExportSettings.Format.alpha,.prores,.h264] {
            settings.format=format
            settings.range=format == .alpha ? nil : 2..<6
            settings.proRes = .rgba
            let file=folder.appendingPathComponent("stamped-\(format.rawValue)."+format.fileExtension)
            let exporter=Exporter()
            let watchdog=Task { try await Task.sleep(for:.seconds(15));exporter.cancel() }
            defer { watchdog.cancel() }
            try await exporter.run(p,settings,to:file) { _ in }
            let asset=AVURLAsset(url:file)
            let track=try #require(try await asset.loadTracks(withMediaType:.video).first)
            let reader=try AVAssetReader(asset:asset)
            let output=AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
            reader.add(output);try #require(reader.startReading())
            var count=0
            while let sample=output.copyNextSampleBuffer(),let b=sample.imageBuffer {
                try #require(CVPixelBufferLockBaseAddress(b,.readOnly)==kCVReturnSuccess)
                defer { CVPixelBufferUnlockBaseAddress(b,.readOnly) }
                if count==0 && format == .alpha {
                    let ptr=try #require(CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to:UInt8.self))
                    #expect(ptr[3] < 4 && ptr[135*CVPixelBufferGetBytesPerRow(b)+240*4+3]>250)
                    var marked=0
                    for y in 0..<55 { for x in 0..<220 where ptr[y*CVPixelBufferGetBytesPerRow(b)+4*x+3]>48 { marked += 1 } }
                    print("Koma: HEVC alpha corner/center",ptr[3],ptr[135*CVPixelBufferGetBytesPerRow(b)+240*4+3],"stamp pixels",marked)
                    #expect(marked>50)
                }
                count+=1
            }
            print("Koma: movie count",format.rawValue,count)
            #expect(count==(settings.range?.count ?? p.duration))
        }
    }
}
