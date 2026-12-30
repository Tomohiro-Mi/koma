import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized, .timeLimit(.minutes(3))) struct VariantBatchTests {
    private let fm = FileManager.default
    private func folder() throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func separateFilesSameNamesAndRepeatedBatches() async throws {
        let root = try folder()
        defer { try? fm.removeItem(at: root) }
        let source = StudioDemo.make()
        let t = try VariantTable(source).importing("版名,題字2\n../同名,A\n../同名,B")
        let batch = VariantBatch(t)
        let a = try await batch.write(into: root)
        let b = try await batch.write(into: root)
        #expect(a != b)
        var ids: Set<UUID> = [source.id]
        for folder in [a,b] {
            let urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
            #expect(urls.map(\.lastPathComponent) == ["001 同名.koma","002 同名.koma"])
            for (n,url) in urls.enumerated() {
                let p = try ProjectFile.load(url)
                #expect(ids.insert(p.id).inserted)
                let expected = n == 0 ? "A" : "B"
                #expect(p.tracks.flatMap(\.clips).contains { $0.title?.texts.contains(expected) == true })
            }
        }
        #expect(ids.count == 5)
    }

    @Test func renderedMoviesHaveDifferentMaterials() async throws {
        let root = try folder()
        defer { try? fm.removeItem(at: root) }
        var p = Project(name: "色")
        p.tracks[0].clips = [Scene3D(Model3D(.cube)).clip(start: 0, duration: 8)]
        let table = try VariantTable(p).importing("版名,物体色1\n赤,#FF2200\n青,#0011FF")
        let output = try await VariantBatch(table, movieSize: 720).write(into: root)
        let files = try fm.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
        #expect(files.count == 4)
        for url in files where url.pathExtension == "mp4" {
            let asset = AVURLAsset(url: url)
            #expect(abs(try await asset.load(.duration).seconds - 8.0/30) < 0.002)
            let frame = try await AVAssetImageGenerator(asset: asset).image(at: .zero).image
            #expect(frame.width == 1280 && frame.height == 720)
            let area = CGRect(x: 610,y: 330,width: 60,height: 60)
            var bytes = [UInt8](repeating: 0, count: 60*60*4)
            FrameRenderer.shared.context.render(CIImage(cgImage: frame), toBitmap: &bytes, rowBytes: 60*4, bounds: area,
                                                format: .RGBA8, colorSpace: ColorSpaces.srgb)
            let diff = stride(from: 0, to: bytes.count, by: 4).reduce(0) { $0 + Int(bytes[$1]) - Int(bytes[$1+2]) }
            #expect(url.lastPathComponent.contains("赤") ? diff > 18000 : diff < -18000)
        }
    }

    @Test func invalidOrCancelledJobsLeaveOnlyTheOriginal() async throws {
        let root = try folder()
        defer { try? fm.removeItem(at: root) }
        let source = StudioDemo.make()
        let file = root.appendingPathComponent("original.koma")
        try ProjectFile.save(source, to: file)
        let before = try Data(contentsOf: file)
        var table = try VariantTable(source).importing("版名,数列1\nA,2 4\nB,3 5")
        table.rows[1].values["数列1"] = "not a number"
        let bad = VariantBatch(table)
        await #expect(throws: VariantTable.Issue.self) { _ = try await bad.write(into: root) }
        table.rows[1].values["数列1"] = "4 5"
        let batch = VariantBatch(table)
        let gate = DispatchSemaphore(value: 0)
        let started = AsyncStream<Void>.makeStream()
        let task = Task {
            defer { started.continuation.finish() }
            return try await batch.write(into: root) { f,_ in
                if f > 0 && f < 1 {
                    started.continuation.yield(())
                    _ = gate.wait(timeout: .now()+2)
                }
            }
        }
        for await _ in started.stream { task.cancel(); gate.signal(); break }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try fm.contentsOfDirectory(atPath: root.path) == ["original.koma"])
        #expect(try Data(contentsOf: file) == before)
    }
}
