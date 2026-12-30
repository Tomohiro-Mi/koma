import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct SoundDesignTests {
    static func impulse(last: Bool = false) async throws -> Project {
        try FileManager.default.createDirectory(at:TimelineTests.folder,withIntermediateDirectories:true)
        let path = TimelineTests.folder.appendingPathComponent("pulse-\(UUID()).wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate:48000,channels:2))
        do {
            let f = try AVAudioFile(forWriting:path,settings:format.settings)
            let b = try #require(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:96000))
            b.frameLength = 96000
            let channels = try #require(b.floatChannelData)
            for i in 0..<2 { channels[i].initialize(repeating:0,count:96000) }
            for offset in [12000,60000] {
                channels[0][offset] = 0.8; channels[1][offset] = -0.3
                channels[0][offset+1] = -0.01
            }
            if last { channels[0][44000] = 0.72 }
            try f.write(from:b)
        }
        let m = try #require(await MediaImporter.item(path))
        var p = TimelineTests.project([m])
        p.tracks[2].clips = [Clip(content:.media(m.id),start:0,duration:60)]
        return p
    }
    @Test func exactOffsetAndWiring() async throws {
        var p = try await Self.impulse()
        var observations = [Int]()
        for n in [0,1,-1,127,-317,1200,-2201] {
            p.tracks[2].clips[0].audio.patch.offset = n
            p.tracks[2].clips[0].audio.patch.routing = .swap
            p.tracks[2].clips[0].audio.patch.inverted = true
            let s = try await Exporter.mixdown(p)
            let at = try #require(s.firstIndex(where:{ abs($0) > 0.1 }))
            observations.append(at/2-12000)
            #expect(at == 2*(12000+n),"sample offset \(n) -> \(at/2 - 12000)")
            #expect(abs(s[at]-0.3)<0.001 && abs(s[at+1]+0.8)<0.001)
        }
        print("Koma: PCM offsets",observations)
        p.tracks[2].clips[0].audio.patch.stream = 1
        await #expect(throws: ExportError.self) { _ = try await Exporter.mixdown(p) }
    }
    @Test func ridesAndRepeat() async throws {
        var p = try await Self.impulse()
        p.mix[.original].insert(.init(sample:0,decibels:-6.0206,pan:-1,hold:true))
        p.mix[.original].insert(.init(sample:48000,decibels:0,pan:1))
        p.mix[.original].insert(.init(sample:96000,decibels:0,pan:-1))
        p.mix[.original].rack.echo = 0.4
        p.mix[.original].rack.time = 0.1
        p.mix[.original].rack.feedback = 0.5
        let saved = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(saved.mix == p.mix)
        let s = try await Exporter.mixdown(saved)
        #expect(abs(s[24000]-0.4) < 0.001 && abs(s[24001]) < 0.001)
        #expect(abs(s[33600]-0.16) < 0.001 && abs(s[33601]) < 0.001)
        #expect(abs(s[43201]-0.08) < 0.001)
        #expect(abs(s[120000]-0.4) < 0.001 && abs(s[120001]+0.3) < 0.001)
        let v = saved.mix[.original].reading(at:60000)
        #expect(abs(v.pan-0.5) < 0.0001)
        p.mix[.original].rack.room = 0.6
        p.mix[.original].rack.ceiling = -12
        p.mix[.original].rack.highPass = 80
        let processed = try await Exporter.mixdown(p)
        #expect(processed.allSatisfy { $0.isFinite && abs($0) < 0.252 })
        #expect(processed[26500..<31000].filter { abs($0)>0.01 }.count >= 2)
        p.mix[.original].bypass = true
        let raw = try await Exporter.mixdown(p)
        #expect(abs(raw[24000]-0.8) < 0.001)
        #expect(abs(raw[33600]) < 0.001)
    }
    @Test func inputTrimAndFrequency() async throws {
        var s = ChannelStrip(); s.rack.gate = -40; s.rack.sibilance = 0.9
        var r = RackProcessor(s,rate:48000)
        let quiet = (0..<4800).map { _ in r.input(0.001,0.001).0 }
        #expect(quiet.allSatisfy { abs($0) < 0.00001 })
        func run(_ hz:Double) -> Double {
            r.reset(); var peak = 0.0
            for i in 0..<48000 {
                let l = sin(2*Double.pi*hz*Double(i)/48000)*0.5
                let p = r.input(l,l).0
                if i > 12000 { peak = max(peak,abs(p)) }
            }
            return peak
        }
        #expect(run(8000) < 0.3)
        #expect(run(200) > 0.48)
    }
    @Test func tailAcrossGap() async throws {
        var p = try await Self.impulse(last:true)
        let m = p.media[0]
        p.tracks[2].clips[0].duration = 30
        p.tracks[3].clips = [Clip(content:.media(m.id),start:45,duration:15)]
        p.mix[.original].rack.echo = 0.5
        p.mix[.original].rack.time = 0.25
        p.mix[.original].rack.feedback = 0
        let s = try await Exporter.mixdown(p)
        #expect(s.count >= 112002)
        if s.count > 112000 { #expect(abs(s[112000]-0.36) < 0.002,"residual \(s[112000])") }
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["KOMA_TIMECODE"] != nil))
    func alternateInput() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["KOMA_TIMECODE"])
        let item = try #require(await MediaImporter.item(URL(fileURLWithPath:"\(root)/streams.mov")))
        var p = TimelineTests.project([item])
        var c = Clip(content:.media(item.id),start:0,duration:60)
        c.audio.patch.stream = 1; p.tracks[0].clips = [c]
        let samples = try await Exporter.mixdown(p)
        #expect(TimelineTests.level(samples,1430,0.3,1.8)>0.06)
        #expect(TimelineTests.level(samples,380,0.3,1.8)<0.002)
    }
}

