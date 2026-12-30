import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(4))) struct RenderQueueTests {
    private var fm:FileManager { FileManager.default }
    private func newDirectory() throws -> URL {
        let dir=TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        return dir
    }
    private var config:OutputRecipe { var s=OutputRecipe();s.settings.shortSide=180;s.settings.evensLoudness=false;return s }
    @Test func recoveryOrderDestinationAndSnapshot() async throws {
        let dir=try newDirectory()
        defer { try? fm.removeItem(at:dir) }
        let root=dir.appendingPathComponent("jobs")
        let store=try RenderQueue(at:root)
        var p=TimelineTests.project([])
        p.name="最初のカット"
        p.tracks[0].clips=[Clip(content:.graphic(GraphicSpec(.star)),start:0,duration:18)]
        let a=dir.appendingPathComponent("a.mp4"),b=dir.appendingPathComponent("b.mp4")
        let first=try await store.submit(p,recipe:config,to:a)
        p.tracks[0].clips[0].duration=30
        let second=try await store.submit(p,recipe:config,to:b)
        await #expect(throws:(any Error).self) { try await store.submit(p,recipe:config,to:b) }
        try store.control(second.id,.earlier)
        #expect(try store.list().tickets.map(\.id)==[second.id,first.id])
        let file=root.appendingPathComponent("\(second.id).komarender/ticket.json")
        var doc=try #require(JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any])
        doc["state"]=RenderQueue.State.running.rawValue
        try JSONSerialization.data(withJSONObject:doc).write(to:file,options:.atomic)
        let afterCrash=try RenderQueue(at:root)
        #expect(try afterCrash.list().tickets.first?.state == .hold)
        let rendered=try #require(try await afterCrash.workOne(machine:"local"))
        #expect(rendered.id==first.id && rendered.state == .done)
        #expect(try await DeliveryReadback.read(a).frames==18)
        try afterCrash.control(first.id,.remove)
        #expect(try afterCrash.list().tickets.count==1)
        #expect(fm.fileExists(atPath:a.path))
        try afterCrash.control(second.id,.resume)
        try Data("既存ファイル".utf8).write(to:b)
        #expect(try await afterCrash.workOne(machine:"local")?.state == .failed)
        #expect(try String(contentsOf:b,encoding:.utf8)=="既存ファイル")
        let new=dir.appendingPathComponent("b new.mp4")
        try afterCrash.control(second.id,.redirect(new));try afterCrash.control(second.id,.resume)
        #expect(try await afterCrash.workOne(machine:"local")?.state == .done)
        #expect(try await DeliveryReadback.read(new).frames==30)
    }
    @Test func localChangeAndCancel() async throws {
        let dir=try newDirectory()
        defer { try? fm.removeItem(at:dir) }
        let source=try await TimelineTests.source("stamp-queue",seconds:2)
        let url=dir.appendingPathComponent("copy.mov")
        try fm.copyItem(at:source.url,to:url)
        var media=source;media.path=url.path
        var p=TimelineTests.project([media])
        p.tracks[0].clips=[Clip(content:.media(media.id),start:0,duration:30)]
        let store=try RenderQueue(at:dir.appendingPathComponent("local"))
        let dest=dir.appendingPathComponent("check.mp4")
        let row=try await store.submit(p,recipe:config,to:dest)
        try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:1_500_000_000)],ofItemAtPath:url.path)
        let stale=try #require(try await store.workOne(machine:"A"))
        #expect(stale.state == .failed && stale.detail.contains("素材"))
        try store.control(row.id,.acceptSources);try store.control(row.id,.resume)
        let cancelled=try #require(try await store.workOne(machine:"B") { item in
            if item.state == .running { try? store.control(row.id,.cancel) }
        })
        #expect(cancelled.state == .cancelled)
        #expect(!fm.fileExists(atPath:dest.path))
        try store.control(row.id,.resume)
        #expect(try await store.workOne(machine:"C")?.state == .done)
        #expect(try await DeliveryReadback.read(dest).frames==30)
        #expect(try fm.contentsOfDirectory(atPath:dir.path).allSatisfy { !$0.hasPrefix(".koma-") })
    }
    @Test func sharedFolderFansOutOnceAndIgnoresUnrelatedFiles() async throws {
        let dir=try newDirectory()
        defer { try? fm.removeItem(at:dir) }
        let root=dir.appendingPathComponent("team")
        let a=try RenderQueue(at:root,mode:.shared)
        let b=try RenderQueue(at:root,mode:.shared)
        var p=try await DeliveryFormatTests.project()
        var unused=p.media[0];unused.id=UUID();unused.path="/not-a-real-path.mov";p.media.append(unused)
        let first=try await a.submit(p,recipe:config)
        let second=try await a.submit(p,recipe:config)
        let package=root.appendingPathComponent("\(first.id).komarender/Sources")
        #expect(try fm.contentsOfDirectory(atPath:package.appendingPathComponent("Media").path).count==1)
        let doc=try #require(try fm.contentsOfDirectory(at:package,includingPropertiesForKeys:nil).first { $0.pathExtension=="koma" })
        #expect(!String(decoding:try Data(contentsOf:doc),as:UTF8.self).contains(p.media[0].path))
        async let left=a.workOne(machine:"Mac A")
        async let right=b.workOne(machine:"Mac B")
        let workers=try await [left,right].compactMap { $0 }
        print("Koma: two shared workers",workers.map { "\($0.machine) \($0.state.rawValue) \($0.detail)" })
        #expect(Set(workers.map(\.id))==[first.id,second.id] && workers.allSatisfy { $0.state == .done && $0.attempts==1 })
        #expect(try await a.workOne(machine:"Mac C")==nil)
        for job in workers {
            #expect(try await DeliveryReadback.read(a.destination(job)).frames==60)
        }
        #expect(throws:(any Error).self) { try RenderQueue(at:root,mode:.local) }
    }
}
