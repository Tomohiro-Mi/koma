import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct ArrangeTests {
    @Test func shorterLongerAndVariableGrid() throws {
        let x = [Float](repeating:0.12,count:16000)
        let map = BeatMap.regular(bpm:120,duration:16)
        for size in [60,180,278,424,480,532,720,1260,1800] {
            let plan = try MusicArrange.find(samples:x,rate:1000,beats:map,source:0..<16,frames:size,fps:30,keep:0.9)
            #expect(plan.fragments.first?.source.lowerBound == 0 && plan.fragments.last?.source.upperBound == 16)
            #expect(plan.fragments.last?.target.upperBound == size && plan.fragments.map(\.target.count).reduce(0,+) == size)
            #expect(plan.fragments.allSatisfy { $0.speed > 0.78 && $0.speed < 1.2 })
            if size == 720 { #expect(plan.repeats > 0) }
            if size == 180 { #expect(plan.fragments.count == 2) }
        }
    }
    @Test func copiesAndKeepsTheMusicEditable() async throws {
        var p = try await SoundDesignTests.impulse()
        p.media[0].beatMap = BeatMap.regular(bpm:120,duration:2)
        p.tracks[2].clips[0].audio.role = .music
        p.tracks[2].clips[0].setKeyframe(.volume,at:0,value:0.6)
        p.tracks[2].clips[0].setKeyframe(.volume,at:48,value:0.8)
        let initial = p.activeSequence, clip = p.tracks[2].clips[0]
        let plan = try await ArrangeAnalysis.analyze(p,clip:clip.id,frames:90,keep:0.2,group:1,variant:0)
        let result = try p.arrangeMusic(clip.id,plan:plan,start:0)
        #expect(result.count == 2 && p.duration == 90 && p.sequences.count == 2)
        #expect(result.allSatisfy { p.clip($0)?.hasKeyframes(.volume) == true && p.clip($0)?.groupID != nil })
        let s = try await Exporter.mixdown(p)
        #expect(abs(s.count-288000)<16 && (s.map(abs).max() ?? 0) > 0.4)
        try p.switchSequence(initial.id)
        #expect(p.activeSequence == initial)
    }
    @Test func correctStereoEnvelope() async throws {
        let p = try await SoundDesignTests.impulse()
        var patch = AudioPatch()
        patch.routing = .left
        let a = try #require(await Waveforms.shared.load(p.media[0],patch:patch))
        patch.routing = .right
        let b = try #require(await Waveforms.shared.load(p.media[0],patch:patch))
        #expect((a.max() ?? 0) > 2*(b.max() ?? 1) && (b.max() ?? 0) > 0.01)
    }
}

