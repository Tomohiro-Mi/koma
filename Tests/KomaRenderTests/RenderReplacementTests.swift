import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct RenderReplacementTests {
    @Test func freezesPictureOnlyAndRestores() async throws {
        let a = try await TimelineTests.source("replacement")
        var p = TimelineTests.project([a])
        var c = Clip(content:.media(a.id),start:0,duration:18)
        c.sourceStart = 0.5
        var b = Clip(content:.media(a.id),start:18,duration:18)
        b.sourceStart = 2
        p.tracks[0].clips = [c,b]; p.tracks[0].volume = 0.625
        let main = p.activeSequence.id
        let plan = try RenderReplacement(p,selection:[c.id,b.id],name:"テスト")
        let dest = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dest,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dest) }
        let url = dest.appendingPathComponent("fixed.mov")
        var q = try await plan.render(to:url)
        let parent = try #require(q.clip(plan.container))
        let key = try #require(parent.sequenceID), fixed = try #require(parent.renderedVideo)
        #expect(q.allUsedMedia == [a.id,fixed])
        #expect(q.renderTimeline.tracks[0].clips[0].mediaID == fixed)
        #expect(q.media(fixed)?.hasAudio == false)
        #expect(throws:StudioError.self) { try q.removeSources([fixed]) }
        #expect(throws:StudioError.self) { try q.removeSources([a.id]) }
        #expect(throws:StudioError.self) { try q.dropSequence(key) }
        try q.checkSequenceLinks()
        let copy = try await ProjectCollection.prepare(q)
        #expect(copy.files.count == 2)
        let frames = [0,5,17,18,28,35]
        let preview = try await TimelineTests.codes(q,frames)
        let original = try await TimelineTests.codes(p,frames)
        #expect(preview == original)
        let mixA = try await Exporter.mixdown(p), mixB = try await Exporter.mixdown(q)
        #expect(mixA.count == mixB.count && !mixA.isEmpty)
        #expect(zip(mixA,mixB).allSatisfy({ abs($0-$1) < 0.00001 }))
        try q.switchSequence(key)
        q.update(c.id) { $0.sourceStart = 1.5; $0.audio.isMuted = true }
        try q.switchSequence(main)
        q = try ProjectFile.decode(ProjectFile.encode(q))
        #expect(try await TimelineTests.codes(q,frames) == original)
        let edited = try await Exporter.mixdown(q)
        #expect(edited.prefix(20000).allSatisfy({ abs($0) < 0.0001 }))
        #expect(edited.suffix(20000).contains(where:{ abs($0) > 0.02 }))
        try q.setRenderedPicture(plan.container,source:nil)
        #expect(try await TimelineTests.codes(q,[0,17,18,35]) == [45,62,60,77])
        let back = try q.unpackSequence(plan.container)
        #expect(back.count == 2)
        #expect(try await TimelineTests.codes(q,[0,17,18,35]) == [45,62,60,77])
        #expect(throws:StudioError.self) { _ = try RenderReplacement(p,selection:[],name:"") }
        await #expect(throws:(any Error).self) { _ = try await plan.render(to:url) }
    }
}

