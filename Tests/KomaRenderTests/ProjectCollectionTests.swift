import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized, .timeLimit(.minutes(2))) struct ProjectCollectionTests {
    private let fm = FileManager.default
    private func dir() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func portableAndEditableAfterTwoMoves() async throws {
        let root = try dir()
        defer { try? fm.removeItem(at: root) }
        let a = try await TimelineTests.source(UUID().uuidString, seconds: 1)
        defer { try? fm.removeItem(at: a.url) }
        var p = TimelineTests.project([a])
        p.name = "../編集: / A"
        p.tracks[0].clips = [Clip(content: .media(a.id), start: 0, duration: 22)]
        var pattern = BeatPattern()
        pattern.lanes[0].steps[0] = 74
        let beat = try p.installPattern(pattern, at: 1, fitToPicture: true)
        let job = try await ProjectCollection.prepare(p)
        #expect(job.files.count == 1 && job.bytes > 0)
        let copy = try await job.write(into: root)
        let data = try String(contentsOf: copy, encoding: .utf8)
        #expect(data.contains("./Media/") && !data.contains(a.url.path))
        #expect(p.media[0].path == a.path && p.usesRelativePaths == nil)
        let second = try await job.write(into: root)
        #expect(second.deletingLastPathComponent() != copy.deletingLastPathComponent())
        #expect(try ProjectFile.load(second).id != ProjectFile.load(copy).id)
        try fm.removeItem(at: a.url)
        let moved = root.appendingPathComponent("新しい場所")
        try fm.moveItem(at: copy.deletingLastPathComponent(), to: moved)
        let file = moved.appendingPathComponent(copy.lastPathComponent)
        var opened = try ProjectFile.load(file)
        #expect(opened.id != p.id && opened.media.allSatisfy { !$0.isMissing })
        #expect(opened.clip(beat)?.duration == 21)
        #expect(try await TimelineTests.codes(opened, [0, 11, 21]) == [0, 11, 21])
        opened.name = "続き"
        try ProjectFile.save(opened, to: file)
        let next = root.appendingPathComponent("もう一度移動")
        try fm.moveItem(at: moved, to: next)
        let again = try ProjectFile.load(next.appendingPathComponent(copy.lastPathComponent))
        #expect(again.name == "続き" && again.media.first?.isMissing == false)
        var settings = ExportSettings()
        settings.shortSide = 270
        let out = root.appendingPathComponent("render.mp4")
        try await Exporter().run(again, settings, to: out) { _ in }
        let result = AVURLAsset(url: out)
        #expect(try await result.loadTracks(withMediaType: .video).count == 1)
        #expect(try await result.loadTracks(withMediaType: .audio).count == 1)
        #expect(abs(try await result.load(.duration).seconds-22.0/30) < 0.05)
    }

    @Test func fileNamesUnusedItemsLookupsAndMissingFiles() async throws {
        let root = try dir()
        defer { try? fm.removeItem(at: root) }
        var p = Project(name: "切り抜き")
        let lut = root.appendingPathComponent("film.cube")
        try Data([0,1,2]).write(to: lut)
        for n in 0..<3 {
            let folder = root.appendingPathComponent("\(n)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("same.mov")
            try Data([UInt8(n)]).write(to: url)
            let item = MediaItem(kind: .video, path: url.path, name: "same")
            p.media.append(item)
            if n < 2 {
                var clip = Clip(content: .media(item.id), start: n*30, duration: 30)
                clip.lutPath = lut.path
                p.tracks[0].clips.append(clip)
            }
        }
        var alias = p.media[0]
        alias.id = UUID()
        p.media.append(alias)
        let used = try await ProjectCollection.prepare(p)
        let all = try await ProjectCollection.prepare(p, includeUnused: true)
        #expect(used.files.count == 3 && all.files.count == 4)
        let copy = try await used.write(into: root)
        let read = try ProjectFile.load(copy)
        #expect(read.media.count == 2 && read.media[0].url != read.media[1].url)
        #expect(try Data(contentsOf: read.media[0].url) == Data([0]))
        #expect(try Data(contentsOf: read.media[1].url) == Data([1]))
        let newLUT = try #require(read.tracks[0].clips[0].lutPath)
        #expect(newLUT != lut.path && newLUT.contains("/LUT/"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: newLUT)) == Data([0,1,2]))
        try fm.removeItem(at: p.media[2].url)
        _ = try await ProjectCollection.prepare(p)
        await #expect(throws: ProjectCollection.Failure.self) { _ = try await ProjectCollection.prepare(p, includeUnused: true) }
        try Data([9,8,7,6]).write(to: lut)
        let before = try fm.contentsOfDirectory(atPath: root.path).sorted()
        await #expect(throws: ProjectCollection.Failure.self) { _ = try await used.write(into: root) }
        #expect(try fm.contentsOfDirectory(atPath: root.path).sorted() == before)
    }

    @Test func rejectsInvalidPathsAndIncompleteCopies() async throws {
        let root = try dir()
        defer { try? fm.removeItem(at: root) }
        var p = Project(name: "copy")
        p.usesRelativePaths = true
        let file = root.appendingPathComponent("bad.koma")
        p.media = [MediaItem(kind: .video, path: "./Media/../incoming.m4v", name: "test")]
        try ProjectFile.encode(p).write(to: file)
        #expect(throws: ProjectFile.LoadError.self) { try ProjectFile.load(file) }
        let source = root.appendingPathComponent("large.mov")
        try Data(repeating: 0x17, count: 9*1024*1024).write(to: source)
        p.media[0].path = source.path
        let plan = try await ProjectCollection.prepare(p, includeUnused: true)
        for unavailable in [root.appendingPathComponent("moved"), source] {
            await #expect(throws: ProjectCollection.Failure.self) { _ = try await plan.write(into: unavailable) }
        }
        let gate = DispatchSemaphore(value: 0)
        let begun = AsyncStream<Void>.makeStream()
        let task = Task {
            defer { begun.continuation.finish() }
            return try await plan.write(into: root) { fraction, _ in
                if fraction > 0 && fraction < 1 {
                    begun.continuation.yield(())
                    _ = gate.wait(timeout: .now()+3)
                }
            }
        }
        for await _ in begun.stream { task.cancel(); gate.signal(); break }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try fm.contentsOfDirectory(atPath: root.path).sorted() == ["bad.koma","large.mov"])
    }
}
