import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct UnitHostTests {
    @Test func appleDelayAndBounce() async throws {
        let choices = InsertEffect.available()
        let choice = try #require(choices.first { $0.code == kAudioUnitSubType_Delay && $0.system })
        var insert = try await InsertEffect.describe(choice)
        print("Koma: Apple Audio Units",choices.filter(\.system).count,"delay",insert.parameters.map { "\($0.id) \($0.name)" })
        for i in insert.parameters.indices {
            switch UInt32(insert.parameters[i].id) {
            case kDelayParam_WetDryMix: insert.parameters[i].value = 100
            case kDelayParam_DelayTime: insert.parameters[i].value = 0.15
            case kDelayParam_Feedback: insert.parameters[i].value = 0
            default: break
            }
        }
        var p = try await SoundDesignTests.impulse()
        let old = p.tracks[2].clips[0]
        p.update(old.id) { $0.audio.volume = 0.7;$0.setKeyframe(.volume,at:3,value:0.73) }
        let dir = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let a = dir.appendingPathComponent("dry.wav"),b = dir.appendingPathComponent("echo.wav")
        try await AudioBake.source(p,id:old.id,to:a)
        try await InsertEffect.apply([insert],source:a,destination:b,tail:0.2)
        let f = try AVAudioFile(forReading:b)
        #expect(f.length == 105600)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:48000))
        try f.read(into:buffer)
        let l = try #require(buffer.floatChannelData?[0])
        let peaks = (0..<48000).filter { abs(l[$0])>0.08 }
        let onset = try #require(peaks.first)
        print("Koma: AU delay first impulse",onset)
        #expect(abs(onset-19200)<=4)
        let item = try #require(await MediaImporter.item(b))
        let fresh = try AudioBake.place(item,in:&p,original:old.id,includeTail:true)
        #expect(p.clip(old.id)?.audio.isMuted == true && p.clip(fresh)?.duration == 66)
        #expect(p.clip(fresh)?.audio.volume == 0.7 && p.clip(fresh)?.keyframes["volume"] != nil)
        let played = try await Exporter.mixdown(p)
        #expect(played[23800...24200].map(abs).max() ?? 1 < 0.01)
        await #expect(throws:(any Error).self) { try await InsertEffect.apply([insert],source:a,destination:b) }
    }
}

