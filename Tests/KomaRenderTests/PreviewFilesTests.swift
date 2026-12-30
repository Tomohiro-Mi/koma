import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized, .timeLimit(.minutes(2))) struct PreviewFilesTests {
    private func sample(_ name: String, width: Int, fps: FrameRate, seconds: Double, orientation: CGAffineTransform = .identity) async throws -> MediaItem {
        let root = TimelineTests.folder
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let u = root.appendingPathComponent("\(name)-\(UUID().uuidString).mov")
        let size = CGSize(width: width,height: width*9/16)
        try await SampleMedia.movie(u, size: size, seconds: seconds, fps: fps, tone: 525, orientation: orientation) { t,size in
            SampleMedia.coded(Int((t*Double(fps)).rounded()), size: size)
        }
        return try #require(await MediaImporter.item(u))
    }
    @Test func separateSizesAndFallback() async throws {
        let m = try await sample("levels",width:1536,fps:30,seconds:1)
        let small = try await PreviewFiles.create(m,preset:.compact)
        defer { try? FileManager.default.removeItem(at:small); try? FileManager.default.removeItem(at:m.url) }
        #expect(await PreviewFiles.find([m],preset:.standard).count == 0)
        #expect(await PreviewFiles.find([m],preset:.standard,allowFallback:true).count == 1)
        let hd = try await PreviewFiles.create(m,preset:.hd)
        defer { try? FileManager.default.removeItem(at:hd) }
        #expect(small != hd)
        let high = await PreviewFiles.find([m],preset:.hd,allowFallback:true)
        let low = await PreviewFiles.find([m],preset:.compact,allowFallback:true)
        let h = try #require(high.entry(m)?.video), l = try #require(low.entry(m)?.video)
        #expect(try await h.load(.naturalSize).width == 1280)
        #expect(try await l.load(.naturalSize).width == 512)
        #expect(try await h.load(.timeRange).duration == l.load(.timeRange).duration)
    }
    @Test func scaledVideoIsPreviewOnly() async throws {
        let m = try await sample("proxy", width: 1920, fps: 60, seconds: 1.5)
        let cached = PreviewFiles.file(m)
        defer { try? FileManager.default.removeItem(at: m.url); try? FileManager.default.removeItem(at: cached) }
        let stamp = CacheFolder.stamp(m.path)
        #expect(await PreviewFiles.find([m]).count == 0)
        let u = try await PreviewFiles.create(m)
        #expect(u == cached && CacheFolder.stamp(m.path) == stamp)
        let made = CacheFolder.stamp(u.path)
        #expect(try await PreviewFiles.create(m) == u && CacheFolder.stamp(u.path) == made)
        let files = await PreviewFiles.find([m])
        #expect(files.contains(m))
        let reduced = try #require(files.entry(m))
        let video = try #require(reduced.video)
        #expect(try await video.load(.naturalSize) == CGSize(width: 960, height: 540))
        #expect(reduced.audio == nil && abs(reduced.frameDuration-1.0/60) < 0.0005)
        var p = TimelineTests.project([m])
        var c = Clip(content: .media(m.id), start: 0, duration: 30)
        c.sourceStart = 0.25; p.tracks[0].clips.append(c)
        await CompositionBuilder.prepare(p)
        let light = CompositionBuilder.build(p, previews: files), full = CompositionBuilder.build(p)
        func first(_ b: BuiltTimeline, _ type: AVMediaType) -> String? {
            let code = type == .video ? b.videoTracks[c.id] : b.audioTracks[c.id]
            return b.composition.tracks(withMediaType: type).first(where: { $0.trackID == code })?.segments.first?.sourceURL?.path
        }
        #expect(first(light, .video) == u.path && first(light,.audio) == m.path)
        #expect(first(full, .video) == m.path && first(full,.audio) == m.path)
        for t in [light,full] {
            let g = AVAssetImageGenerator(asset: t.composition)
            g.videoComposition = t.videoComposition(RenderPlan(p),size:p.settings.size)
            g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
            var codes = [Int]()
            for n in [0,1,6,14,29] { codes.append(SampleMedia.decode(try await g.image(at: CMTime(value: CMTimeValue(n),timescale:30)).image)) }
            #expect(codes == [15,17,27,43,73])
        }
        try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow: 120)], ofItemAtPath: m.path)
        #expect(await PreviewFiles.find([m]).count == 0)
    }
    @Test func portraitAndCancellation() async throws {
        let rotation = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 720, ty: 0)
        let m = try await sample("proxy-portrait", width: 1280, fps: 25, seconds: 1.2, orientation: rotation)
        let file = PreviewFiles.file(m)
        defer { try? FileManager.default.removeItem(at: m.url); try? FileManager.default.removeItem(at: file) }
        let work = Task { try await PreviewFiles.create(m) }; work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        _ = try await PreviewFiles.create(m)
        let files = await PreviewFiles.find([m])
        #expect(files.contains(m) && m.orientation != 1 && m.width < m.height)
        var p = TimelineTests.project([m],fps:25); p.settings.width = 270; p.settings.height = 480
        p.tracks[0].clips.append(Clip(content: .media(m.id),start: 0,duration: 30))
        await CompositionBuilder.prepare(p)
        func image(_ sources: PreviewFiles) async throws -> CGImage {
            let b = CompositionBuilder.build(p, previews: sources)
            let g = AVAssetImageGenerator(asset: b.composition)
            g.videoComposition = b.videoComposition(RenderPlan(p),size:p.settings.size)
            g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
            return try await g.image(at: CMTime(value: 21, timescale: 25)).image
        }
        func grid(_ img: CGImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 12*24)
            let c = CGContext(data: &data, width: 12, height: 24, bitsPerComponent: 8, bytesPerRow: 12,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            c.draw(img, in: CGRect(x: 0,y: 0,width: 12,height: 24))
            return data
        }
        let a = grid(try await image(.init())), b = grid(try await image(files))
        #expect((a.max() ?? 0) > 220 && zip(a,b).map { abs(Int($0)-Int($1)) }.max() ?? 255 < 16)
    }
}

extension PreviewFilesTests {
    @Test func proxyWithSoundAndNoOriginal() async throws {
        let m = try await sample("proxy-sound",width:1280,fps:30,seconds:1)
        defer { try? FileManager.default.removeItem(at:m.url) }
        let folder = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        var options = ProxyOptions(); options.directory = folder.path; options.burnIn = true; options.includeSound = true; options.format = .proxy
        let file = try await PreviewFiles.create(m,preset:.compact,options:options)
        let proxy = try await PreviewFiles.validateAttachment(file,for:m)
        #expect(proxy.hasAudio && proxy.width == 512 && proxy.duration == m.duration)
        let desc = try #require(try await AVURLAsset(url:file).loadTracks(withMediaType:.video).first?.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_AppleProRes422Proxy)
        var p = TimelineTests.project([m])
        let c = Clip(content:.media(m.id),start:0,duration:30)
        p.tracks[0].clips = [c]; p.previewOptions = options
        let files = await PreviewFiles.find([m],preset:.compact,options:options)
        #expect(files.sound(m)?.asset.url == m.url && files.contains(m))
        try FileManager.default.removeItem(at:m.url); AssetStore.shared.forget(m.path)
        let offline = await PreviewFiles.find([m],preset:.compact,options:options)
        #expect(offline.offline(m) && offline.sound(m)?.asset.url == file)
        let light = CompositionBuilder.build(p,previews:offline)
        #expect(light.videoTracks[c.id] != nil && light.audioTracks[c.id] != nil)
        let inspect = ExportInspection(p,.init())
        #expect(!inspect.missing.isEmpty && inspect.issue != nil)
        var original = m; original.attachedProxy = file.path
        #expect(await PreviewFiles.find([original]).contains(original))
        original.duration += 0.5
        #expect(await PreviewFiles.find([original]).count == 0)
        print("Koma: ProRes Proxy with audio, offline picture + sound. Export blocked until original restored.")
    }
    @Test func alphaPreservedWhenScaled() async throws {
        let m = try await AlphaInputTests.plate(format:.alpha,width:960)
        let root = m.url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at:root) }
        var options = ProxyOptions(); options.directory = root.path
        let file = try await PreviewFiles.create(m,preset:.compact,options:options)
        let asset = AVURLAsset(url:file)
        let track = try #require(try await asset.loadTracks(withMediaType:.video).first)
        #expect(try await track.load(.mediaCharacteristics).contains(.containsAlphaChannel))
        let proxy = try #require(await MediaImporter.item(file))
        let p = AlphaInputTests.timeline(proxy)
        var s = ExportSettings(); s.shortSide = 0; s.range = 0..<2
        let scan = try await FrameStream.prepare(p,s)
        let samples = try await MediaWork.perform { flag in
            var output: [[UInt8]] = []
            try scan.scan(flag,progress:{ _ in }) { image,_ in output.append(AlphaInputTests.colors(image).0) }
            return output
        }
        print("Koma: transparent proxy",samples)
        #expect(samples.count == 2 && samples.allSatisfy { $0[1] > 200 && $0[0] < 50 })
    }
}
