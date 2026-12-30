import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized, .timeLimit(.minutes(3))) struct DeliveryTests {
    @Test func gifTimingDoesNotDrift() async throws {
        let p = StudioDemo.make()
        for (fps,range) in [(15,0..<30),(15,7..<82),(15,1..<41),(20,11..<53),(10,100..<140),(25,2..<32)] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
            defer { try? FileManager.default.removeItem(at: url) }
            var s = ExportSettings()
            s.shortSide = 90; s.format = .gif; s.fps = FrameRate(fps); s.range = range
            try await Exporter().run(p,s,to:url) { _ in }
            let file = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let duration = p.seconds(range.count)
            let frames = CGImageSourceGetCount(file)
            #expect(frames == Int((Double(fps)*duration).rounded()))
            var sum = 0.0
            for i in 0..<frames {
                let meta = try #require(CGImageSourceCopyPropertiesAtIndex(file,i,nil) as? [CFString:Any])
                let gif = try #require(meta[kCGImagePropertyGIFDictionary] as? [CFString:Any])
                let delay = try #require(gif[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)
                sum += delay.doubleValue
                #expect(abs(sum - Double(i+1)*duration/Double(frames)) <= 0.0101)
            }
            #expect(abs(sum-duration) < 0.0051, "\(range) \(fps) fps")
        }
    }

    @Test func multipleLayoutsPreserveContent() throws {
        var p = Project(name: "screen", settings: .init(width: 320, height: 180))
        p.tracks[0].clips = [Clip(content: .background(.init(.solid, RGBA(0.9,0.1,0.1))), start: 0, duration: 30)]
        let size = CGSize(width: 180, height: 320)
        func pixel(_ layout: DeliveryLayout, _ y: Int) -> UInt8 {
            let plan = RenderPlan(p, layout: layout)
            let image = FrameRenderer.shared.render(plan, frame: 12, size: size) { _ in nil }
            var value: [UInt8] = [0,0,0,0]
            FrameRenderer.shared.context.render(image, toBitmap: &value, rowBytes: 4, bounds: CGRect(x: 90,y: y,width: 1,height: 1), format: .RGBA8, colorSpace: ColorSpaces.srgb)
            return value[0]
        }
        #expect(pixel(.black, 10) <= 1)
        #expect(pixel(.black, 160) > 200)
        #expect(pixel(.blurred, 10) > 60 && pixel(.blurred, 10) < 205)
        #expect(pixel(.blurred, 160) > 200)
        #expect(pixel(.crop, 10) > 200 && pixel(.reflow, 10) > 200)
    }

    @Test func packageMoviesAudioAndCaption() async throws {
        let source = try await TimelineTests.source("delivery-movie", seconds: 2)
        var p = TimelineTests.project([source])
        p.tracks[0].clips = [Clip(content: .media(source.id), start: 0, duration: 60)]
        p.addSubtitles([.init(start: 0.3, end: 0.8, text: "最初"), .init(start: 1.1, end: 1.7, text: "最後")], preset: "caption")
        let original = p
        let root = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var batch = DeliveryBundle()
        batch.shortSide = 180; batch.audioFiles = true; batch.subtitles = true; batch.includeCaptions = false
        batch.range = 15..<45
        let video = batch.videoProject(p)
        #expect(video.tracks.flatMap(\.clips).allSatisfy { !$0.isCaption || !$0.isEnabled })
        let made = try await batch.run(p, to: root)
        #expect(p == original)
        #expect(made.count == 5 && made.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        let captions = SubRip.parse(try String(contentsOf: root.appendingPathComponent("subtitles.srt"), encoding: .utf8))
        #expect(captions == [SubtitleCue(start: 0, end: 0.3, text: "最初"), SubtitleCue(start: 0.6, end: 1, text: "最後")])
        let audio = try AVAudioFile(forReading: root.appendingPathComponent("Audio/original.wav"))
        #expect(audio.length == 48000)
        var sizes: [String] = []
        for u in made where u.pathExtension == "mp4" {
            let asset = AVURLAsset(url: u)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let video = try #require(tracks.first)
            let size = try await video.load(.naturalSize)
            sizes.append("\(Int(size.width))x\(Int(size.height))")
            #expect(abs(try await asset.load(.duration).seconds - 1) < 0.04)
        }
        #expect(sizes.sorted() == ["180x180","180x320","320x180"])
        await #expect(throws: (any Error).self) { try await batch.run(p, to: root) }
    }
    @Test func preflightRespectsRangeAndProtectsSource() async throws {
        let missing = MediaItem(kind: .video, path: "/no-such-file-\(UUID().uuidString).mov", name: "Missing", duration: 2)
        let source = try await TimelineTests.source("delivery-check", seconds: 1)
        var p = TimelineTests.project([source, missing])
        p.tracks[0].clips = [Clip(content: .media(source.id), start: 0, duration: 30), Clip(content: .media(missing.id), start: 30, duration: 30)]
        var s = ExportSettings()
        #expect(ExportInspection(p,s).missing == ["Missing"])
        let root = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        await #expect(throws: (any Error).self) { try await DeliveryBundle().run(p, to: root) }
        #expect(!FileManager.default.fileExists(atPath: root.path))
        s.range = 0..<30
        #expect(ExportInspection(p,s).issue == nil)
        let before = try Data(contentsOf: source.url)
        await #expect(throws: (any Error).self) { try await Exporter().run(p,s,to:source.url) { _ in } }
        #expect(try Data(contentsOf: source.url) == before)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let edit = directory.appendingPathComponent("edit.KOMA")
        try ProjectFile.save(p, to: edit)
        let copy = try Data(contentsOf: edit)
        let alias = directory.appendingPathComponent("alias.mp4")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: edit)
        for destination in [edit, alias, directory] {
            await #expect(throws: ExportError.self) { try await Exporter().run(p,s,to:destination) { _ in } }
        }
        #expect(try Data(contentsOf: edit) == copy)
        s.range = 60..<70
        #expect(ExportInspection(p,s).issue != nil)
        s.range = nil; p.tracks[0].clips[1].isEnabled = false
        #expect(ExportInspection(p,s).issue == nil)
    }
}
