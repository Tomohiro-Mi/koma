import Foundation
import AVFoundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct WaveTests {
    @Test func channelAssignments() async throws {
        var p = try await MixerTests().session("wave")
        var music = SpeakerSend()
        music.front = 0.5; music.rear = 0.75; music.side = 0.15; music.lfe = 1
        p.mix[.music].speakers = music
        p.mix.duckAmount = 0
        let persistent = ProcessInfo.processInfo.environment["KOMA_WAVE_OUTPUT"]
        let folder = persistent.map { URL(fileURLWithPath:$0) } ?? TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { if persistent == nil { try? FileManager.default.removeItem(at:folder) } }
        for layout in WaveLayout.allCases {
            let file = folder.appendingPathComponent("test-"+layout.rawValue+".wav")
            let bits = layout == .five ? 16 : 24
            let stats = try await AudioDelivery.wave(p,to:file,layout:layout,bits:bits,range:15..<75,origin:108000,replace:persistent != nil)
            let f = try AVAudioFile(forReading:file)
            #expect(f.length == 96000 && f.fileFormat.channelCount == stats.names.count && stats.clipped == 0)
            let data = try Data(contentsOf:file)
            #expect(data.count == 96000*stats.names.count*bits/8+(try #require(data.range(of:Data("data".utf8)))).upperBound+4)
            let offset = (try #require(data.range(of:Data("bext".utf8)))).upperBound+4+338
            let sample:UInt64 = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:offset,as:UInt64.self) }
            #expect(sample == 48000*3600)
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:96000))
            try f.read(into:pcm)
            let channels = try #require(pcm.floatChannelData)
            let peaks = stats.names.indices.map { c -> Float in
                let v = UnsafeBufferPointer(start:channels[c]+37000,count:18000)
                return v.map(abs).max() ?? 0
            }
            print("Koma: BWF",layout.rawValue,stats.names,bits,peaks)
            if layout == .five || layout == .seven {
                #expect(abs(peaks[0]-0.125)<0.01 && abs(peaks[2]-0.25)<0.01 && peaks[3]<0.004)
                #expect(abs(peaks[4]-0.1875)<0.01)
                if layout == .seven { #expect(abs(peaks[6]-0.0375)<0.004) }
            }
            if layout == .stems { #expect(peaks.allSatisfy { abs($0-0.25)<0.01 }) }
        }
    }
    @Test func rf64Size() throws {
        let size = 48000*3600*4
        let header = try WaveHeader.make(names:WaveLayout.seven.names([]),mask:0x63F,bits:24,frames:size,origin:0,description:"Test")
        #expect(header.prefix(4) == Data("RF64".utf8))
        let riff:UInt64 = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:20,as:UInt64.self) }
        let pcm:UInt64 = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:28,as:UInt64.self) }
        #expect(pcm == UInt64(size*24) && riff == UInt64(header.count-8)+pcm)
    }
}

