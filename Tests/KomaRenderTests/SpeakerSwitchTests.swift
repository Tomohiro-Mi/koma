import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

struct SpeakerSwitchTests {
    @Test func speechFeedsSwitchButProgramMixDoesNot() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
        defer { try? FileManager.default.removeItem(at:path) }
        let sampleRate = 24000, n = 9 * sampleRate
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate:Double(sampleRate),channels:2))
        do {
            let out = try AVAudioFile(forWriting:path,settings:format.settings)
            let b = try #require(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n)))
            b.frameLength = AVAudioFrameCount(n)
            let lanes = try #require(b.floatChannelData)
            for i in 0..<n {
                let t = Double(i)/Double(sampleRate)
                let x = Float(0.25*sin(331*t*2*Double.pi))
                lanes[0][i] = t < 2 || (4..<6).contains(t) ? x : 0.0001
                lanes[1][i] = ((2..<5).contains(t) || (1.05..<1.15).contains(t) || t > 7.5) ? x : 0.0001
            }
            try out.write(from:b)
        }
        let sources = (0...2).map { MediaItem(kind:.video,path:path.path,name:"\($0)",duration:9,width:640,height:360,fps:30,hasAudio:true) }
        var cam = try #require(Multicam(sources,fps:30))
        cam.listen(to:1)
        var opt = SpeakerSwitch.Options(cam)
        opt.inputs = [0:.init(0,side:.left),1:.init(0,side:.right)]
        opt.wide = 2; opt.hold = 0.7; opt.lead = 0.1; opt.silence = 0.5
        let edited = try await SpeakerSwitch.propose(cam,options:opt)
        print("STEREO SWITCH",edited.cuts.map { "\($0.frame)=\($0.camera)" })
        #expect(edited.cuts.map(\.camera) == [0,1,2,0,2,1])
        #expect(edited.cuts.count == 6 && abs(edited.cuts[1].frame-57) <= 2)
        #expect(edited.soundChannels == cam.soundChannels && edited.offsets == cam.offsets)
        let timeline = edited.preview(output:ProjectSettings(width:640,height:360,fps:30))
        #expect(timeline.mainTrack?.clips.allSatisfy({$0.takes?.count == 2}) == true)
        #expect(timeline.duration == 270)
        #expect(timeline.audioTracks.flatMap(\.clips).map(\.mediaID) == [sources[1].id])
        opt.inputs[1]?.side = .left
        await #expect(throws:StudioError.self) { _ = try await SpeakerSwitch.propose(cam,options:opt) }
        #expect(throws:StudioError.self) { try cam.replaceCuts([(frame:1,camera:0)]) }
        #expect(throws:StudioError.self) { try cam.replaceCuts([(frame:0,camera:0),(frame:270,camera:0)]) }
    }
}

