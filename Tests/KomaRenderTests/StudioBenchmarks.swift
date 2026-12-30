import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

/// KOMA_BENCH=1 を付けたときだけ実行。速度は計測環境に依存するので閾値をテスト条件にしない。
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KOMA_BENCH"] == "1"))
struct StudioBenchmarks {
    private func measure(_ name: String, _ block: () throws -> Int) rethrows {
        var ms: [Double] = [], sum = 0
        for i in 0..<8 {
            let t = DispatchTime.now().uptimeNanoseconds
            sum &+= try autoreleasepool(invoking: block)
            if i != 0 { ms.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000_000) }
        }
        print("Koma: BENCH \(name) median_ms \(String(format: "%.3f", ms.sorted()[3])) checksum \(sum)")
    }

    @Test func editing() async throws {
        let source = try await TimelineTests.source("studio-bench", seconds: 1)
        var p = TimelineTests.project([source])
        for i in 0..<300 {
            var c = Clip(content: .media(source.id), start: 24 * i, duration: 24)
            c.transition = i == 0 ? nil : TransitionSpec(type: "dissolve", duration: 6)
            p.tracks[0].clips.append(c)
        }
        await CompositionBuilder.prepare(p)
        let data = try ProjectFile.encode(p)
        let built = CompositionBuilder.build(p)
        let plan = RenderPlan(p)
        try measure("open-300") { try ProjectFile.decode(data).duration }
        measure("structure-300") { _ = CompositionBuilder.structure(p); return p.duration }
        measure("video-instructions-300") { built.videoComposition(plan, size: p.settings.size).instructions.count }
        measure("volume-300") { CompositionBuilder.audioMix(p, like: built)?.inputParameters.count ?? 0 }
        measure("duration-x1000") {
            var total = 0
            for _ in 0..<1000 { total &+= p.duration }
            return total
        }
        let actual = built.videoComposition(plan, size: p.settings.size)
        #expect(actual.instructions.count == 599)
        #expect(built.audioMix?.inputParameters.count == 2)
        #expect(p.duration == 7200)
    }
}

extension StudioBenchmarks {
    /// 秒数に追従するプレイヤーを使わず、同じ合成指示で 4K 素材を 720p まで一気に読む。
    /// 軽量ファイル作成、素材登録、プレイヤー起動は別。両条件を交互に計測する。
    @Test func previewThroughput() async throws {
        let dir = TimelineTests.folder
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("load-\(UUID().uuidString).mov")
        let size = CGSize(width: 3840, height: 2160)
        let img = SampleScenes.image(10, size: size)
        try await SampleMedia.movie(path, size: size, seconds: 2, fps: 30, tone: 0) { t,s in
            let k = 1.08 + 0.04 * cos(2*t)
            return img.transformed(by: CGAffineTransform(translationX: s.width/2 + 40*sin(t*4), y: s.height/2).scaledBy(x:k,y:k).translatedBy(x:-s.width/2,y:-s.height/2))
        }
        defer { try? FileManager.default.removeItem(at: path) }
        let m = try #require(await MediaImporter.item(path))
        var p = Project(name: "preview",settings: ProjectSettings(width: 3840,height: 2160,fps: 30))
        p.media = [m]; p.tracks[0].clips.append(Clip(content:.media(m.id),start:0,duration:60))
        await CompositionBuilder.prepare(p)
        let start = DispatchTime.now().uptimeNanoseconds
        let file = try await PreviewFiles.create(m)
        defer { try? FileManager.default.removeItem(at: file) }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
        let files = await PreviewFiles.find([m])
        #expect(files.count == 1)
        let original = CompositionBuilder.build(p), proxy = CompositionBuilder.build(p, previews: files), plan = RenderPlan(p)
        let outSize = CGSize(width:1280,height:720)
        func read(_ timeline: BuiltTimeline) throws -> Int {
            let reader = try AVAssetReader(asset: timeline.composition)
            let output = AVAssetReaderVideoCompositionOutput(videoTracks: timeline.composition.tracks(withMediaType: .video), videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
            output.alwaysCopiesSampleData = false
            output.videoComposition = timeline.videoComposition(plan, size: outSize)
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
            var total = 0
            while let s = output.copyNextSampleBuffer() {
                if let buf = s.imageBuffer, CVPixelBufferGetWidth(buf) == 1280 { total += 1 }
            }
            if reader.status != .completed { throw reader.error ?? CocoaError(.fileReadUnknown) }
            return total
        }
        var values = [[Double](),[Double]()]
        for round in 0..<8 {
            for mode in [(round%2), 1-(round%2)] {
                let base = DispatchTime.now().uptimeNanoseconds
                let frames = try autoreleasepool { try read(mode == 0 ? original : proxy) }
                let seconds = Double(DispatchTime.now().uptimeNanoseconds-base)/1e6
                #expect(frames == 60)
                if round > 0 { values[mode].append(seconds) }
            }
        }
        let full = values[0].sorted()[3], light = values[1].sorted()[3]
        print("Koma: BENCH preview-60/4K-to-720 median_ms \(String(format: "%.3f", full)) proxy_ms \(String(format: "%.3f", light)) create_ms \(String(format: "%.3f", elapsed))")
    }
}
