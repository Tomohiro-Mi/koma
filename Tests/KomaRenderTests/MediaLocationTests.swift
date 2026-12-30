import Foundation
import Testing
@testable import KomaRender
@testable import KomaCore

@Suite(.serialized,.timeLimit(.minutes(3))) struct MediaLocationTests {
    let fm = FileManager.default
    func dir() throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        for sub in ["card/DCIM/A","card/DCIM/B","primary","secondary"] {
            try fm.createDirectory(at:root.appendingPathComponent(sub),withIntermediateDirectories:true)
        }
        return root
    }
    @Test func differentCamerasAndRenamedFiles() async throws {
        let root = try dir()
        defer { try? fm.removeItem(at:root) }
        var m = try await TimelineTests.source(UUID().uuidString,seconds:2,tone:400)
        let other = try await TimelineTests.source(UUID().uuidString,seconds:2,tone:600)
        defer { try? fm.removeItem(at:other.url) }
        let name = "C0001.mov", card = root.appendingPathComponent("card")
        let target = card.appendingPathComponent("DCIM/A/renamed.mov")
        let wrong = card.appendingPathComponent("DCIM/B/\(name)")
        try fm.moveItem(at:m.url,to:target)
        try fm.copyItem(at:other.url,to:wrong)
        m.path = root.appendingPathComponent(name).path
        m.bin = "旅"; m.useFrom = 0.5; m.useTo = 1.0; m.score = 0.8
        let candidates = try await MediaLink.search([m],in:card)
        let best = try #require(candidates.first)
        #expect(best.automatic && best.candidates.first?.path == target.path)
        var p = TimelineTests.project([m])
        p.tracks[0].clips = [Clip(content:.media(m.id),start:0,duration:45)]
        try best.update(best.candidates[0],in:&p)
        #expect(p.media[0].id == m.id && p.media[0].bin == "旅" && p.media[0].useFrom == 0.5 && p.media[0].score == 0.8)
        #expect(try await TimelineTests.codes(p,[0,14,41]) == [0,14,41])
        let bad = try await MediaLink.select(m,url:wrong)
        #expect(bad.match == .replacement && !bad.automatic)
        let twin = card.appendingPathComponent("DCIM/A/\(name)")
        try fm.copyItem(at:target,to:twin)
        let ambiguous = try await MediaLink.search([m],in:card)
        #expect(!ambiguous[0].automatic && ambiguous[0].candidates.count == 2)
        m.fingerprint = nil
        let legacy = try await MediaLink.search([m],in:card)
        #expect(!legacy[0].automatic && legacy[0].match == .legacy && legacy[0].candidates.count == 2)
        print("Koma: renamed source reconnected. Wrong content, 2 copies and 2 legacy names need review.")
    }
    @Test func twoCopiesAndReverification() async throws {
        let root = try dir()
        defer { try? fm.removeItem(at:root) }
        let card = root.appendingPathComponent("card")
        let destinations = ["primary","secondary"].map { root.appendingPathComponent($0) }
        let name = "DCIM/A/001.mxf"
        let movie = card.appendingPathComponent(name)
        var data = Data(repeating:71,count:4*1024*1024+257)
        try data.write(to:movie)
        try Data("sidecar".utf8).write(to:card.appendingPathComponent("DCIM/B/001.xml"))
        let result = try await CardOffload.copy(card,into:destinations,named:"Card 01")
        #expect(result.receipt.files.count == 2 && result.receipt.byteCount == Int64(data.count+7))
        #expect(result.sameVolume)
        for folder in result.folders {
            let r = try await CopyReceipt.verify(in:folder)
            #expect(r.files == result.receipt.files)
        }
        let path = result.folders[0].appendingPathComponent("Originals/"+name)
        let quick = try FileIdentity.quick(path)
        data[400_000] = 44
        try data.write(to:path)
        #expect(try FileIdentity.quick(path) == quick)
        await #expect(throws: StudioError.self) { _ = try await CopyReceipt.verify(in:result.folders[0]) }
        _ = try await CopyReceipt.verify(in:result.folders[1])
        await #expect(throws: StudioError.self) { _ = try await CardOffload.copy(card,into:destinations,named:"Card 01") }
        await #expect(throws: StudioError.self) { _ = try await CardOffload.copy(card,into:[card],named:"Card 02") }
        try fm.createSymbolicLink(at:card.appendingPathComponent("Link"),withDestinationURL:movie)
        await #expect(throws: StudioError.self) { _ = try await CardOffload.copy(card,into:destinations,named:"Card 03") }
        #expect(try fm.contentsOfDirectory(atPath:destinations[0].path)==["Card 01"])
        print("Koma: 2 verified copies, sidecar preserved. Single-byte change outside sampled regions detected by full read.")
    }
    @Test func cancelledCopyLeavesNothingVisible() async throws {
        let root = try dir()
        defer { try? fm.removeItem(at:root) }
        let card = root.appendingPathComponent("card"), dst = root.appendingPathComponent("primary")
        try Data(repeating:72,count:8*1024*1024).write(to:card.appendingPathComponent("a.mxf"))
        let t = Task { try await CardOffload.copy(card,into:[dst],named:"A") }
        t.cancel()
        await #expect(throws: CancellationError.self) { _ = try await t.value }
        #expect(try fm.contentsOfDirectory(atPath:dst.path).isEmpty)
    }
}
