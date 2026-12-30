import Foundation
import AVFoundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct SequenceTests {
    @Test func liveInTwoPlaces() async throws {
        let media = try await TimelineTests.source("nested-30")
        var p = TimelineTests.project([media])
        var c = Clip(content:.media(media.id),start:0,duration:30)
        c.sourceStart = 1
        let d = Clip(content:.media(media.id),start:30,duration:30)
        p.tracks[0].clips = [c,d]
        let original = p.activeSequence.id
        let first = try p.makeCompound([c.id,d.id],name:"共通")
        let unit = try #require(p.clip(first)?.sequenceID)
        let next = try p.useSequence(unit,at:60)
        #expect(p.duration == 120)
        #expect(p.renderTimeline.tracks == p.renderTimeline.tracks)
        #expect(try await TimelineTests.codes(p,[0,29,30,59,60,89,90,119]) == [30,59,0,29,30,59,0,29])
        let expected = p
        try p.switchSequence(unit)
        #expect(throws:StudioError.self) { try p.useSequence(original,at:0) }
        p.update(c.id) { $0.sourceStart = 2 }
        try p.switchSequence(original)
        #expect(try await TimelineTests.codes(p,[0,29,60,89]) == [60,89,60,89])
        let stereo = try await Exporter.mixdown(p)
        #expect(abs(stereo.count-384000) < 10)
        #expect(stereo.prefix(8000).contains(where: { abs($0) > 0.1 }))
        #expect(stereo.suffix(8000).contains(where: { abs($0) > 0.1 }))
        p.update(next) { $0.audio.isMuted = true }
        let muted = try await Exporter.mixdown(p)
        #expect(muted.count <= 192000 || muted.dropFirst(192300).allSatisfy { abs($0) < 0.003 })
        let q = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(q.sequenceBank == p.sequenceBank)
        #expect(p.activeSequence.id == expected.activeSequence.id)
        let copies = try p.unpackSequence(first)
        #expect(copies.count == 2)
        #expect(try await TimelineTests.codes(p,[0,29,60,89]) == [60,89,60,89])
    }

    @Test func trimmedNestedAndArchived() async throws {
        let media = try await TimelineTests.source("compound-archive")
        var p = TimelineTests.project([media])
        let c = Clip(content:.media(media.id),start:0,duration:90)
        p.tracks[0].clips = [c]
        let first = try p.makeCompound([c.id],name:"中身")
        p.trim(first,edge:.leading,to:12)
        let part = p.split(first,at:20)
        let right = try #require(part)
        #expect(p.duration == 78)
        let both = try p.makeCompound([first,right],name:"入れ子")
        #expect(try await TimelineTests.codes(p,[0,12,19,20,77]) == [12,24,31,32,89])
        #expect(p.allUsedMedia == [media.id])
        let collected = try await ProjectCollection.prepare(p)
        #expect(collected.files.count == 1)
        #expect(ExportInspection(p,.init()).required == [media.id])
        let key = try #require(p.clip(both)?.sequenceID)
        #expect(throws:StudioError.self) { try p.dropSequence(key) }
        p.update(both) { $0.content = .sequence(UUID()) }
        #expect(throws:StudioError.self) { try p.checkSequenceLinks() }
    }
    @Test func selectedTrackSafety() throws {
        var p = StudioDemo.make()
        let first = try #require(p.videoTracks.first(where:{ !$0.clips.isEmpty })?.clips.first)
        let original = p.activeSequence
        let copy = try p.createSequence("別案",copy:true)
        #expect(p.tracks == original.tracks)
        p.update(first.id) { $0.name = "変更後" }
        try p.switchSequence(original.id)
        #expect(p.tracks == original.tracks)
        try p.dropSequence(copy)
        #expect(p.sequences.count == 1)
        let i = try #require(p.locate(first.id)?.track)
        p.tracks[i].isLocked = true
        #expect(throws:StudioError.self) { try p.makeCompound([first.id],name:"ロック") }
        #expect(p.sequenceBank?.isEmpty == true)
    }
}
