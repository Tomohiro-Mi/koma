import Foundation
import Testing
@testable import KomaCore

@Suite struct StudioFileTests {
    private func v1(name: String, version: Bool) throws -> Data {
        var root = try #require(JSONSerialization.jsonObject(with: ProjectFile.encode(Project(name: name))) as? [String: Any])
        root["formatVersion"] = version ? 1 : nil
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .prettyPrinted])
    }

    @Test func upgradesPreservingExactOriginal() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("作品.koma")
        let backups = folder.appendingPathComponent("Koma 1 バックアップ")
        for i in 1...2 {
            let old = try v1(name: "旧版 \(i)", version: i == 1)
            try old.write(to: file)
            var p = try ProjectFile.load(file)
            #expect(p.formatVersion == 1)
            #expect(try Data(contentsOf: file) == old)
            p.tracks[0].clips = [GraphicSpec(.ring).clip(start: 0, duration: 100, fps: 30)]
            p.mix[.music].bass = 3
            try ProjectFile.save(p, to: file)
            #expect(try Data(contentsOf: backups.appendingPathComponent(i == 1 ? "作品.koma" : "作品 2.koma")) == old)
            p.name = "変更"
            try ProjectFile.save(p, to: file)
            let q = try ProjectFile.load(file)
            #expect(q.formatVersion == Project.currentFormat && q.tracks == p.tracks && q.mixer == p.mixer)
            #expect(try fm.contentsOfDirectory(atPath: backups.path).count == i)
        }
    }
    @Test func noWriteIfBackupFails() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.koma")
        let data = try v1(name: "legacy", version: true)
        try data.write(to: file)
        try Data().write(to: folder.appendingPathComponent("Koma 1 バックアップ"))
        var p = try ProjectFile.load(file)
        p.name = "new"
        #expect(throws: (any Error).self) { try ProjectFile.save(p, to: file) }
        #expect(try Data(contentsOf: file) == data)
    }

    @Test func protectExistingTargetsRegardlessOfEditorVersion() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let url = root.appendingPathComponent("別名.koma")
        let replacement = Project(name: "v2")
        let original = try v1(name: "別の作品", version: true)
        try original.write(to: url)
        try ProjectFile.save(replacement, to: url)
        let backup = root.appendingPathComponent("Koma 1 バックアップ/別名.koma")
        #expect(try Data(contentsOf: backup) == original)
        #expect(try ProjectFile.load(url).id == replacement.id)
        for unreadable in [Data(#"{"formatVersion":99}"#.utf8), Data("corrupt".utf8)] {
            try unreadable.write(to: url)
            #expect(throws: (any Error).self) { try ProjectFile.save(replacement, to: url) }
            #expect(try Data(contentsOf: url) == unreadable)
        }
    }

    @Test func rejectsDamagedTimelinesBeforeTheyReachThePlayer() throws {
        for malformed in ["{}", #"{"tracks":false}"#, #"{"tracks":[{"clips":[2]}]}"#] {
            #expect(throws: ProjectFile.LoadError.self) { try ProjectFile.decode(Data(malformed.utf8)) }
        }
        let original = Project(name: "test")
        let clip = Clip(content: .adjustment, start: 0, duration: 15)
        let checks: [(inout Project) -> Void] = [
            { $0.settings.fps = 0 }, { $0.settings.height = -1 },
            { $0.tracks.append($0.tracks[0]) },
            { $0.tracks[0].clips = [clip, clip] },
            { $0.tracks[0].clips = [Clip(content: .adjustment, start: .max, duration: 2)] },
            { $0.tracks[0].clips = [clip]; $0.tracks[0].clips[0].duration = -1 },
        ]
        for corrupt in checks {
            var p = original
            corrupt(&p)
            let bytes = try ProjectFile.encode(p)
            #expect(throws: ProjectFile.LoadError.self) { try ProjectFile.decode(bytes) }
        }
        // 旧ファイルに ID がない場合は行ごとに独立した値を割り振る。
        let legacy = Data(#"{"name":"old","tracks":[{},{}]}"#.utf8)
        let old = try ProjectFile.decode(legacy)
        #expect(old.tracks.count == 2 && old.tracks[0].id != old.tracks[1].id)
    }

    @Test func versionHistoryFollowsAMovedCollection() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let store = VersionStore(root.appendingPathComponent("history"))
        let folder = root.appendingPathComponent("before")
        let moved = root.appendingPathComponent("after")
        let file = folder.appendingPathComponent("edit.koma")
        try fm.createDirectory(at: folder.appendingPathComponent("Media"), withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("Media/s.mov")
        try Data([1,2,3]).write(to: source)
        var p = Project(name: "scene")
        p.usesRelativePaths = true
        p.media = [MediaItem(kind: .video, path: source.path, name: "s")]
        try ProjectFile.save(p, to: file)
        #expect(try store.add(p, from: file, force: true))
        try fm.moveItem(at: folder, to: moved)
        let next = moved.appendingPathComponent("edit.koma")
        let opened = try ProjectFile.load(next)
        #expect(try !store.add(opened, from: next, force: true))
        #expect(store.latest(for: file) == nil)
        let latest = try #require(store.latest(for: next)?.0)
        #expect(try Data(contentsOf: latest.media[0].url) == Data([1,2,3]))
        #expect(latest.media[0].path == opened.media[0].path)
        let history = try #require(store.list(p.id).first)
        #expect(try store.load(history).media[0].path == opened.media[0].path)
    }
}
