import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct DialogueTests {
    @Test func insertAndRestore() async throws {
        var p = try await SoundDesignTests.impulse()
        let original = p.media[0]
        p.tracks[2].clips[0].audio.role = .voice
        var locked = p.tracks[2].clips[0]; locked.id = UUID()
        p.tracks[3].clips = [locked]; p.tracks[3].isLocked = true
        var rec = original; rec.id = UUID(); rec.name = "録り直し"
        let id = try p.punchIn(rec,range:15..<45,lag:0.002)
        let take = try #require(p.clip(id))
        #expect(take.range == 15..<45 && take.sourceStart == 0.002 && take.audio.ducksMusic)
        #expect(take.takes?.first?.media == original.id && take.takes?.first?.start == 0.5)
        #expect(p.tracks[3].clips == [locked])
        #expect(p.tracks[2].clips.map(\.range) == [0..<15,15..<45,45..<60])
        let saved = try ProjectFile.decode(ProjectFile.encode(p))
        try p.audition(id,media:original.id)
        #expect(p.clip(id)?.mediaID == original.id && p.clip(id)?.sourceStart == 0.5)
        try p.audition(id,media:rec.id)
        #expect(p.clip(id)?.mediaID == rec.id && p.clip(id)?.sourceStart == 0.002)
        #expect(!saved.tracks[3].clips[0].audio.isMuted)
        var same = p
        #expect(throws:(any Error).self) { _ = try same.punchIn(rec,range:15..<45,lag:2.3,replacing:locked.id) }
        #expect(p == same)
        #expect(throws:(any Error).self) { _ = try same.punchIn(rec,range:15..<45,lag:0.2,replacing:locked.id) }
        #expect(p == same)
    }
    @Test func cutOnlyAvailableFrames() async throws {
        var p = try await SoundDesignTests.impulse()
        var m = p.media[0]; m.id = UUID(); m.duration = 0.4
        p.tracks[2].clips[0].audio.role = .voice
        let id = try p.punchIn(m,range:15..<45,lag:0.1)
        #expect(p.clip(id)?.range == 15..<24)
        #expect(p.tracks[2].clips.map(\.range) == [0..<15,15..<24,24..<60])
        m.id = UUID()
        let extra = try p.punchIn(m,range:12..<24,lag:0,replaceVoice:false)
        #expect(p.clip(id)?.isEnabled == true && p.clip(extra)?.range == 12..<24)
    }
}

