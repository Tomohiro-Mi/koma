import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(3))) struct SessionRoomTests {
    let fm = FileManager.default
    func group() async throws -> [SessionTake] {
        let a = try await TimelineTests.source("presenter-A",seconds:1.5)
        let b = try await TimelineTests.source("presenter-B",seconds:1.5,tone:610)
        let start = Date(timeIntervalSince1970:1_600_000_000)
        return [.init(person:"画面",item:a,began:start,tracks:1,marks:[0.68]),.init(person:"カメラ",item:b,began:start.addingTimeInterval(0.2),tracks:1,marks:[0.48])]
    }
    @Test func exchangeIndependentTakes() async throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let room = try SessionRoom.create(in:root,title:"対談",scheduled:Date(),fps:30)
        let guest = try SessionRoom.open(room.directory)
        #expect(room == guest)
        let tracks = try await group()
        async let a = room.publish(tracks[0])
        async let b = guest.publish(tracks[1])
        let output = try await [a,b]
        let list = try await room.list()
        #expect(list.items == output && list.pending.isEmpty)
        var local = [SessionTake]()
        for take in list.items { local.append(try await room.receive(take,into:root)) }
        let offsets = try await SessionTake.offsets(local,fps:30,sync:.wall)
        #expect(offsets == [0,6])
        #expect(try await SessionTake.offsets(local,fps:30,sync:.slate) == offsets)
        local[1].correction = -10
        #expect(try await SessionTake.offsets(local,fps:30,sync:.wall) == [4,0])
        local[1].correction = 0
        var p = TimelineTests.project([])
        let previous = p.activeSequence
        let id = try SessionTake.assemble(local,offsets:offsets,layout:.inset,name:"対談",into:&p)
        #expect(p.activeSequence.id == id && p.sequenceBank == [previous])
        #expect(p.tracks.count == 4 && p.media.count == 2 && p.duration == 51)
        #expect(p.markers.map(\.frame) == [20,20] && p.tracks[1].clips[0].start == 6)
        #expect(p.tracks[0].clips[0].audio.isMuted && !p.tracks[2].clips[0].audio.isMuted)
        let file = root.appendingPathComponent("Interview.koma")
        try ProjectFile.save(p,to:file)
        let load = try ProjectFile.load(file)
        #expect(load.tracks == p.tracks)
        #expect(try await TimelineTests.codes(load,[0,1,3]) == [0,1,3])
        let src = output[0]
        let folder = room.directory.appendingPathComponent(src.name)
        let media = folder.appendingPathComponent(src.file)
        let data = try FileHandle(forWritingTo:media)
        try data.write(contentsOf:Data([0xde,0xad])); try data.close()
        let other = root.appendingPathComponent("another")
        try fm.createDirectory(at:other,withIntermediateDirectories:false)
        await #expect(throws:StudioError.self) { _ = try await guest.receive(src,into:other) }
        #expect(try fm.contentsOfDirectory(atPath:other.path).isEmpty)
        let note = folder.appendingPathComponent("Take.json")
        var bad = try #require(try JSONSerialization.jsonObject(with:Data(contentsOf:note)) as? [String:Any])
        bad["file"] = "../Interview.koma"
        try JSONSerialization.data(withJSONObject:bad).write(to:note)
        let reread = try await room.list()
        #expect(reread.items.count == 1 && reread.pending.count == 1)
        print("Koma: recording room 2 senders, aligned at",offsets,"4 independent tracks. Damaged and invalid contributions rejected.")
    }
    @Test func missingOrUncertainSyncIsExplicit() async throws {
        var takes = try await group()
        takes[0].marks = []
        await #expect(throws:StudioError.self) { _ = try await SessionTake.offsets(takes,fps:30,sync:.slate) }
        takes[1].began = .distantFuture
        await #expect(throws:StudioError.self) { _ = try await SessionTake.offsets(takes,fps:30,sync:.wall) }
        let positions = try await SessionTake.offsets(takes,fps:30,sync:.zero)
        #expect(positions == [0,0])
    }
}
