import Foundation
import Testing
@testable import KomaCore

@Suite(.serialized) struct SharedWorkTests {
    private func setup() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        return dir
    }
    @Test func preventsOverwrite() throws {
        let d = try setup(); defer { try? FileManager.default.removeItem(at:d) }
        let path = d.appendingPathComponent("two.koma")
        var a = Project(name:"a")
        let first = try ProjectRevision.save(a,to:path,expecting:nil)
        let second = try ProjectFile.load(path)
        a.name = "a2"
        let last = try ProjectRevision.save(a,to:path,expecting:first)
        #expect(first != last)
        #expect(throws:StudioError.self) { try ProjectRevision.save(second,to:path,expecting:first) }
        #expect(try ProjectFile.load(path).name == "a2")
    }

    @Test func reuseBinKeepsDifferentRangesOfTheSameSource() {
        var p = Project(name:"別")
        let m = MediaItem(kind:.video,path:"/a.mov",name:"景色",duration:60)
        var a = m,b = m
        a.useFrom = 2; a.useTo = 7
        b.useFrom = 3; b.useTo = 7
        p.media = [m]
        let share = SharedBin(name:"撮影",items:[a,b,a,m],author:"A")
        #expect(p.include(share) == 2)
        #expect(p.include(share) == 0)
        #expect(Set(p.media.map(\.id)).count == 3)
    }

    @Test func binLocksAndReload() throws {
        let d = try setup(); defer { try? FileManager.default.removeItem(at:d) }
        let file = d.appendingPathComponent("素材.komabin")
        let p = InterchangeTests.project()
        let bin = SharedBin(name:"撮影",items:Array(p.media.prefix(1)),author:"a")
        try bin.create(at:file)
        let lease = try SharedBin.lock(file,as:"A")
        #expect(SharedBin.owner(file) == "A")
        #expect(throws:StudioError.self) { try SharedBin.lock(file,as:"B") }
        #expect(try SharedBin.read(file).items == bin.items)
        let next = try lease.update(bin,with:p.media)
        #expect(throws:StudioError.self) { try lease.update(bin,with:[]) }
        try lease.release()
        let second = try SharedBin.lock(file,as:"B")
        #expect(throws:StudioError.self) { try lease.release() }
        #expect(SharedBin.owner(file) == "B")
        try second.release()
        var q = Project(name:"別")
        let n = q.include(next), again = q.include(next)
        #expect(n == 3 && again == 0 && q.media.allSatisfy({ $0.bin == "撮影" }))
        #expect(SharedBin.owner(file) == nil)
    }

    @Test func reviewReconcilesAndKeepsReplies() throws {
        let d = try setup(); defer { try? FileManager.default.removeItem(at:d) }
        let path = d.appendingPathComponent("確認.komareview")
        var p = InterchangeTests.project()
        let first = p.tracks[0].clips[0].id
        let comment = try p.comment("絵の確認",author:"A",at:21,anchor:first)
        var q = try ProjectFile.decode(ProjectFile.encode(p))
        try q.comment("直しました",author:"B",at:21,action:.reply,thread:comment)
        try p.comment("別の位置",author:"A",at:83)
        let a = try #require(p.review), b = try #require(q.review)
        _ = try a.synchronize(path)
        _ = try b.synchronize(path)
        q.review = try a.synchronize(path)
        try q.comment("",author:"B",at:21,action:.resolve,thread:comment)
        q.update(first) { $0.start += 3 }
        let threads = try #require(q.review?.threads(in:q))
        #expect(threads.count == 2 && threads[0].done)
        #expect(threads[0].replies.count == 2 && threads[0].position(in:q) == 24)
        p.review = try q.review?.synchronize(path)
        try p.comment("",author:"A",at:0,action:.reopen,thread:comment)
        #expect(p.review?.threads(in:p).first?.done == false)
        #expect(throws:StudioError.self) { try ReviewLog(Project(name:"別")).synchronize(path) }
        #expect(!String(decoding:try Data(contentsOf:path),as:UTF8.self).contains("/tmp/"))
    }
}
