import Foundation
import Testing
import AVFoundation
import CoreImage
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct TimeMapRenderTests {
    @Test func directionHoldAndPitch() async throws {
        let m = try await TimelineTests.source("timemap",tone:410)
        var p = TimelineTests.project([m])
        let c = Clip(content:.media(m.id),start:0,duration:120)
        p.tracks[0].clips = [c]
        let keys:[TimeMap.Knot] = [.init(0,0.5),.init(0.25,1.5),.init(0.5,0.5),.init(0.75,0.5),.init(1,2.5)]
        let expected = Array(15...44)+Array((16...45).reversed())+Array(repeating:15,count:30)+Array(stride(from:15,to:75,by:2))
        for linked in [false,true] {
            try p.setTimeMap(c.id,knots:keys,frames:120,reverseSound:true,varispeed:linked)
            let f = [0,27,29,30,31,32,44,59,60,61,83,89,90,91,93,119]
            #expect(try await TimelineTests.codes(p,f) == f.map { expected[$0] })
            var x = [Float]()
            let range = try await AudioDelivery.prepare(p,nil)
            try AudioDelivery.stream(CompositionBuilder.build(p),range:range,flag:.init(),progress:{_ in}) { x.append(contentsOf:$0) }
            try #require(x.count == 384000)
            for (k,target) in [410.0,410,0,linked ? 820:410].enumerated() {
                var rms = 0.0,rate = 0.0
                for i in (k*48000+8000)..<(k*48000+40000) {
                    let v = Double(x[2*i]);rms += v*v
                    if v > 0 && x[2*i-2] <= 0 { rate += 1.5 }
                }
                #expect(abs(rate-target) < 2)
                #expect(target == 0 ? rms < 0.000001:sqrt(rms/32000) > 0.13)
            }
            if linked { #expect(try await decoded(p) == expected) }
        }
        try p.setTimeMap(c.id,knots:[.init(0,4),.init(1,0)],frames:120)
        #expect(try await decoded(p) == Array((0..<120).reversed()))
    }
    private func decoded(_ p:Project) async throws -> [Int] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mp4")
        defer { try? FileManager.default.removeItem(at:url) }
        var settings = ExportSettings()
        settings.shortSide = 270
        try await Exporter().run(p,settings,to:url) { _ in }
        let asset = AVURLAsset(url:url)
        let tracks = try await asset.loadTracks(withMediaType:.video)
        let track = try #require(tracks.first)
        let rd = try AVAssetReader(asset:asset)
        let output = AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        rd.add(output)
        try #require(rd.startReading())
        var result = [Int]()
        let context = CIContext(options:[.cacheIntermediates:false])
        while let sample = output.copyNextSampleBuffer() {
            guard let pixel = sample.imageBuffer else { throw StudioError("no frame") }
            let ci = CIImage(cvPixelBuffer:pixel)
            guard let cg = context.createCGImage(ci,from:ci.extent) else { throw StudioError("no image") }
            result.append(SampleMedia.decode(cg))
        }
        #expect(rd.status == .completed)
        return result
    }
    @Test func stereoReversesInBlocksWithoutDroppingSamples() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".caf"),count = 460800
        defer { try? FileManager.default.removeItem(at:file) }
        let fmt = AVAudioFormat(standardFormatWithSampleRate:48000,channels:2)!
        let buf=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:AVAudioFrameCount(count))!
        buf.frameLength=buf.frameCapacity
        for i in 0..<count {
          buf.floatChannelData![0][i] = Float((i*97+i*i*7) % 1091)/2700-0.2
          buf.floatChannelData![1][i] = Float((i*23+i*i*3) % 863)/2200-0.2
        }
        do {let writer=try AVAudioFile(forWriting:file,settings:fmt.settings.merging([AVLinearPCMIsNonInterleaved:false],uniquingKeysWith:{ _,b in b }));try writer.write(from:buf)}
        guard let item=await MediaImporter.item(file) else {throw StudioError("bad")}
        var p=Project(name:"Reverse",settings:.init(width:480,height:270,fps:30));p.media=[item]
        let c=Clip(content:.media(item.id),start:0,duration:288);p.tracks[2].clips=[c]
        try p.setTimeMap(c.id,knots:[.init(0,9.6),.init(1,0)],frames:288,varispeed:true)
        let built=await CompositionBuilder.prepare(p);#expect(built.isEmpty)
        let r = try #require(ReverseSound(p.clip(c.id)!,item:item,fps:30))
        let pcm=try AVAudioFile(forReading:r.asset!.asset.url)
        let data=AVAudioPCMBuffer(pcmFormat:pcm.processingFormat,frameCapacity:AVAudioFrameCount(count))!
        try pcm.read(into:data)
        let time=try await AudioDelivery.prepare(p,nil)
        var x=[Float]();try AudioDelivery.stream(CompositionBuilder.build(p),range:time,flag:.init(),progress:{_ in}){x.append(contentsOf:$0)}
        try #require(Int(data.frameLength) == count && x.count == 2*count)
        for channel in 0..<2 {
            var raw:Float = 0,mixed:Float = 0
            for i in 0..<count {
                let value = buf.floatChannelData![channel][count-1-i]
                raw = max(raw,abs(data.floatChannelData![channel][i]-value))
                // The project mix deliberately ramps in/out around the edges.
                if i > 2000 && i < count-2000 { mixed = max(mixed,abs(x[2*i+channel]-value)) }
            }
            #expect(raw == 0 && mixed < 0.000001)
        }
    }
}
