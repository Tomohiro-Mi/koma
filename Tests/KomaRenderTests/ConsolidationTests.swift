import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct ConsolidationTests {
    @Test func disjointCutsAndAlternates() async throws {
        var a = try await TimelineTests.source("two-islands",seconds:12)
        a.log = MediaLog()
        a.log?.ranges = [LoggedRange("前半",start:0,end:3),LoggedRange("後半",start:9,end:10)]
        a.beatMap = BeatMap.regular(bpm:120,duration:12)
        a.useFrom = 1; a.useTo = 3
        let b = try await TimelineTests.source("other-angle",seconds:9,fps:60)
        let extra = try await TimelineTests.source("unused")
        var p = TimelineTests.project([a,b,extra])
        var x = Clip(content:.media(a.id),start:0,duration:28)
        x.sourceStart = 1.25; x.takes = [.init(media:b.id,start:4.2)]
        x.audio.patch.offset = 14400
        var y = Clip(content:.media(a.id),start:28,duration:21)
        y.sourceStart = 9; y.speed = 2; y.transition = TransitionSpec(type:"pushLeft",duration:8)
        var z = Clip(content:.media(a.id),start:49,duration:10)
        z.sourceStart = 9.5; z.isFrozen = true
        p.tracks[0].clips = [x,y,z]
        let main = p.activeSequence.id
        try p.createSequence("B 版",copy:true)
        p.tracks[0].clips[0].isReversed = true
        let base = p, hash = try await FileIdentity.verified(a.url)
        let dest = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dest,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dest) }
        let plan = try MediaConsolidation(p,handles:0.25)
        #expect(plan.sources == 2 && plan.pieces == 3)
        let result = try await plan.save(into:dest)
        print("Consolidation",result.sliced,result.segments,result.before,result.after,result.full)
        #expect(result.before > result.after)
        try #require(result.sliced == 2 && result.segments == 3)
        let moved = dest.appendingPathComponent("移動後")
        try FileManager.default.moveItem(at:result.file.deletingLastPathComponent(),to:moved)
        let manifest = try await CopyReceipt.verify(in:moved)
        #expect(manifest.files.count == 3)
        var q = try ProjectFile.load(moved.appendingPathComponent(result.file.lastPathComponent))
        #expect(q.media.count == 3 && !q.media.contains(where:{$0.id == extra.id}))
        let alternate = try #require(q.tracks[0].clips[0].takes?.first)
        #expect(alternate.media == b.id && alternate.start < 1 && alternate.start > 0.24)
        #expect(q.tracks[0].clips[1].mediaID != q.tracks[0].clips[0].mediaID)
        #expect(q.tracks[0].clips[1].mediaID == q.tracks[0].clips[2].mediaID)
        #expect(q.media[0].log?.ranges.map(\.name) == ["前半"])
        #expect(q.media[1].log?.ranges.map(\.name) == ["後半"])
        #expect(q.media[1].beatMap!.beats.allSatisfy { $0 >= 0 && $0 <= q.media[1].duration })
        for _ in 0...1 {
            let frames = [0,1,10,19,23,24,27,29,31,32,41,48,49,58]
            let expected = try await TimelineTests.codes(p,frames)
            let actual = try await TimelineTests.codes(q,frames)
            #expect(actual == expected)
            try p.switchSequence(main); try q.switchSequence(main)
        }
        #expect(try await FileIdentity.verified(a.url) == hash)
        #expect(base.media == p.media)
    }

    @Test func almostWholeAndFailure() async throws {
        let a = try await TimelineTests.source("short-usage")
        var p = TimelineTests.project([a])
        p.tracks[0].clips = [Clip(content:.media(a.id),start:0,duration:120)]
        let dest = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dest,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dest) }
        let result = try await MediaConsolidation(p,handles:0).save(into:dest)
        #expect(result.before == result.after && result.full.count == 1)
        let copy = try ProjectFile.load(result.file)
        #expect(copy.tracks == p.tracks)
        #expect(throws: (any Error).self) { _ = try MediaConsolidation(p,handles:Double.nan) }
        p.media = []
        #expect(throws: (any Error).self) { _ = try MediaConsolidation(p,handles:1) }
    }
}

