import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized, .timeLimit(.minutes(2))) struct MediaWorkTests {
    @Test func simultaneousReadersLeaveExecutionCapacityForContinuations() async throws {
        let m = try await TimelineTests.source("read-pressure", seconds: 1)
        var p = TimelineTests.project([m])
        p.tracks[0].clips.append(Clip(content: .media(m.id), start: 0, duration: 30))
        let project = p
        await CompositionBuilder.prepare(project)
        let total = try await withThrowingTaskGroup(of: Int.self) { group in
            for i in 0..<20 {
                group.addTask {
                    switch i % 5 {
                    case 0: return try await Exporter.mixdown(project).count >= 94_000 ? 1 : 0
                    case 1: return try await AudioDelivery.measure(project).frames == 48_000 ? 1 : 0
                    case 2: return (await CameraSync.energy(m)?.count ?? 0) >= 95 ? 1 : 0
                    case 3: return (await AudioReader.samples(m, rate: 8000)?.count ?? 0) >= 7800 ? 1 : 0
                    default: return (await Waveforms.shared.load(m)?.count ?? 0) >= 96 ? 1 : 0
                    }
                }
            }
            var completed = 0
            for try await value in group { completed += value }
            return completed
        }
        #expect(total == 20)
    }

    @Test func cancelMidMovieKeepsExistingFileAndRemovesStagingData() async throws {
        let root = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let destination = root.appendingPathComponent("original.mp4")
        let original = Data("prior export".utf8)
        try original.write(to: destination)
        var s = ExportSettings(); s.shortSide = 180
        let exporter = Exporter()
        await #expect(throws: ExportError.self) {
            try await exporter.run(StudioDemo.make(), s, to: destination) { fraction in
                if fraction > 0.1 { exporter.cancel() }
            }
        }
        #expect(try Data(contentsOf: destination) == original)
        #expect(try fm.contentsOfDirectory(atPath: root.path) == ["original.mp4"])
    }

    @Test func cancellingAfterOneAspectLeavesNoPartialDelivery() async throws {
        let root = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let url = root.appendingPathComponent("bundle")
        let m = try await TimelineTests.source("cancel-package", seconds: 1)
        var p = TimelineTests.project([m])
        p.tracks[0].clips = [Clip(content: .media(m.id), start: 0, duration: 30)]
        let project = p
        var setup = DeliveryBundle()
        setup.shortSide = 180
        let batch = setup
        let task = Task {
            try await batch.run(project, to: url) { label, _ in
                // この通知は2本目の作成直前に呼ばれる。
                if label.hasPrefix("2/") { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}
