import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct TeamSpaceTests {
    @Test func sequenceLockAndHistory() async throws {
        let m = try await TimelineTests.source("team-a")
        let alt = try await TimelineTests.source("team-b",fps:60)
        var p = TimelineTests.project([m,alt])
        let clip = Clip(content:.media(m.id),start:0,duration:24)
        p.tracks[0].clips = [clip]
        p.tracks[0].clips[0].takes = [SourceTake(media:alt.id,start:0.75)]
        let main = p.activeSequence.id
        let other = try p.createSequence("非公開メモ")
        try p.switchSequence(main)
        let parent = try p.makeCompound([clip.id],name:"内側")
        let child = try #require(p.clip(parent)?.sequenceID)
        _ = try p.comment("共有しない",author:"手元",at:0)
        p.previewOptions = ProxyOptions(); p.previewOptions?.directory = "/tmp/not-for-sharing"
        p.media[0].attachedProxy = "/tmp/unused.mov"
        let dest = TimelineTests.folder.appendingPathComponent(UUID().uuidString+".komateam")
        defer { try? FileManager.default.removeItem(at:dest) }
        let team = try TeamSpace.create(p,at:dest)
        var lease:TeamSpace.Checkout? = try team.createReel(author:"映像 1")
        let rev1 = try await lease!.commit(p,note:"編集開始")
        #expect(rev1.index == 1 && rev1.copied > 0 && rev1.reused == 0)
        #expect(try team.board(rev1.reel).owner == "映像 1")
        #expect(throws:StudioError.self) { _ = try team.checkout(rev1,author:"音") }
        lease = nil
        #expect(try team.board(rev1.reel).owner == nil)
        let participants = try TeamSpace(dest)
        let read1 = try await participants.fetch(rev1)
        #expect(read1.activeSequence.id == main && read1.sequenceBank?.map(\.id) == [child])
        #expect(read1.review == nil && read1.previewOptions == nil && read1.media[0].attachedProxy == nil)
        #expect(read1.media.allSatisfy({$0.path.contains(".komateam/Media/")}))
        let encoded = try Data(contentsOf:dest.appendingPathComponent(rev1.id.uuidString+".komasnapshot"))
        #expect(!String(decoding:encoded,as:UTF8.self).contains(TimelineTests.folder.path))
        #expect(!String(decoding:encoded,as:UTF8.self).contains(other.uuidString))
        var local = p
        let localRef = try local.includeTeamRevision(read1)
        #expect(localRef != main)
        #expect(local.activeSequence.links.first != child)
        #expect(try await TimelineTests.codes(local,[0,12,23]) == [0,12,23])
        #expect(local.media.count == 4)
        try local.switchSequence(main)
        #expect(local.activeSequence == p.activeSequence)
        var second:TeamSpace.Checkout? = try participants.checkout(rev1,author:"音")
        var edit = read1
        edit.update(parent) { $0.audio.volume = 0.25 }
        edit.markers.append(Marker(frame:8,name:"確認"))
        let independent = try team.createReel(author:"同時編集")
        let another = try await independent.commit(edit,note:"別の章")
        #expect(another.reused == rev1.copied && another.copied == 0)
        #expect(try participants.board(another.reel).owner != nil)
        let rev2 = try await second!.commit(edit,note:"音量")
        #expect(rev2.index == 2 && rev2.previous == rev1.id)
        #expect(rev2.copied == 0 && rev2.reused == rev1.copied)
        await #expect(throws:StudioError.self) { _ = try await second!.commit(edit,note:"古い版") }
        second = nil
        #expect(throws:StudioError.self) { _ = try team.checkout(rev1,author:"古い版") }
        #expect(try team.list().count == 2)
        let old = try await team.fetch(rev1), new = try await team.fetch(rev2)
        #expect(old.activeSequence != new.activeSequence)
        #expect(new.markers.map(\.name) == ["確認"])
        let msg = try team.post(on:rev2,author:"確認者",text:"声を上げる",frame:8,marker:.note)
        let board = try participants.board(rev1.reel)
        #expect(board.owner == nil && board.history == [rev2,rev1] && board.messages == [msg])
        #expect(throws:StudioError.self) { _ = try team.post(on:rev1,author:"A",text:"外",frame:100,marker:nil) }
        try Data([1,2,3]).write(to:old.media[0].url)
        await #expect(throws:(any Error).self) { _ = try await team.fetch(rev1) }
        #expect(try FileIdentity.Stat(m.url).size > 3)
    }
    @Test func racingWritersAndUnsafeReference() async throws {
        let media = try await TimelineTests.source("share-lock")
        var p = TimelineTests.project([media])
        p.tracks[0].clips = [Clip(content:.media(media.id),start:0,duration:30)]
        let dir = TimelineTests.folder.appendingPathComponent(UUID().uuidString+".komateam")
        defer { try? FileManager.default.removeItem(at:dir) }
        let t = try TeamSpace.create(p,at:dir)
        let initial = try await t.createReel(author:"0").commit(p,note:"")
        let winners = await withTaskGroup(of:TeamSpace.Checkout?.self) { g in
            for k in 0..<12 { g.addTask { try? TeamSpace(dir).checkout(initial,author:"担当 \(k)") } }
            var locks = [TeamSpace.Checkout]()
            for await winner in g { if let winner { locks.append(winner) } }
            return locks
        }
        #expect(winners.count == 1)
        let x = try await t.fetch(initial)
        let path = x.media[0].url
        try FileManager.default.removeItem(at:path)
        try FileManager.default.createSymbolicLink(at:path,withDestinationURL:media.url)
        await #expect(throws:(any Error).self) { _ = try await t.fetch(initial) }
        try Data("bad".utf8).write(to:dir.appendingPathComponent(initial.id.uuidString+".komasnapshot"))
        await #expect(throws:StudioError.self) { _ = try await winners.first?.commit(p,note:"") }
        #expect(try t.list() == [initial])
    }
}

