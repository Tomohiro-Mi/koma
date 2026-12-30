import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

/// コマ番号を埋め込んだ動画を使い、編集どおりのコマと音が出てくるかを確かめる
@Suite(.serialized, .timeLimit(.minutes(1))) struct TimelineTests {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("koma-tests-\(ProcessInfo.processInfo.processIdentifier)")

    @Test func transitionSnapshotSurvivesSubsequentEdits() throws {
        let m = MediaItem(kind:.video,path:"/test.mov",name:"original",duration:5)
        var t = Track(kind:.video,name:"V1")
        var a = Clip(content:.media(m.id),start:0,duration:30)
        var b = Clip(content:.media(m.id),start:30,duration:30)
        a.transition = TransitionSpec(type:"fade",duration:5)
        b.transition = TransitionSpec(type:"dissolve",duration:7)
        t.clips = [a,b]
        let windows = RenderPlan.windows(t)
        let index = RenderPlan.index(windows)
        try #require(windows.count == 2)
        #expect(windows[0].from == nil && windows[0].to.id == a.id)
        #expect(windows[1].start == 27 && windows[1].end == 34)
        #expect(index[a.id]?.count == 2 && index[b.id]?.count == 1)
        t.clips[0].isEnabled = false
        let single = try #require(RenderPlan.windows(t).first)
        #expect(single.from == nil && single.start == 30 && single.end == 37)
        t.clips.removeAll()
        #expect(windows[1].from == a && windows[1].to == b)
    }

    /// 番号 = 素材の先頭から数えたコマ数
    static func source(_ name: String, seconds: Double = 4, fps: FrameRate = 30, tone: Double = 440, orientation: CGAffineTransform = .identity) async throws -> MediaItem {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name + ".mov")
        if !FileManager.default.fileExists(atPath: url.path) {
            try await SampleMedia.movie(url, size: CGSize(width: 480, height: 270), seconds: seconds, fps: fps, tone: tone, orientation: orientation) { t, s in SampleMedia.coded(Int((t * Double(fps)).rounded()), size: s) }
        }
        return try #require(await MediaImporter.item(url))
    }
    static func project(_ items: [MediaItem], fps: FrameRate = 30) -> Project {
        var p = Project(name: "t", settings: ProjectSettings(width: 480, height: 270, fps: fps))
        p.media = items
        return p
    }
    static func codes(_ p: Project, _ frames: [Int]) async throws -> [Int] {
        await CompositionBuilder.prepare(p)
        let built = CompositionBuilder.build(p)
        let g = AVAssetImageGenerator(asset: built.composition)
        g.videoComposition = built.videoComposition(RenderPlan(p), size: p.settings.size)
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        var out: [Int] = []
        for f in frames { out.append(SampleMedia.decode(try await g.image(at: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(p.fps.base))).image)) }
        return out
    }

    @Test func cutsAreFrameAccurate() async throws {
        let a = try await Self.source("a"), b = try await Self.source("b", fps: 60)
        #expect(a.fps == 30 && b.fps == 60 && a.width == 480 && abs(a.duration - 4) < 0.02 && a.hasAudio)
        var p = Self.project([a, b])
        var x = Clip(content: .media(a.id), start: 0, duration: 30); x.sourceStart = 1
        var y = Clip(content: .media(b.id), start: 30, duration: 30); y.sourceStart = 0.5
        var z = Clip(content: .media(a.id), start: 60, duration: 30); z.sourceStart = 2; z.speed = 2
        p.tracks[0].clips = [x, y, z]
        x.start = 100; x.duration = 20
        p.tracks[1].clips = [x]
        // 60fps の素材は 1 コマおき、2 倍速も 1 コマおきになる
        #expect(try await Self.codes(p, [0, 1, 29, 30, 31, 59, 60, 61, 89]) == [30, 31, 59, 30, 32, 88, 60, 62, 118])
        // 何も置いていない所は背景、その先に離れて置いたクリップは正しいコマ
        #expect(try await Self.codes(p, [95, 100, 119]) == [0, 30, 49])
    }

    @Test func reverseCurveAndFreeze() async throws {
        let a = try await Self.source("a")
        var p = Self.project([a])
        var r = Clip(content: .media(a.id), start: 0, duration: 60); r.sourceStart = 1; r.isReversed = true
        p.tracks[0].clips = [r]
        // 1〜3 秒を逆から: 最初は 89、最後は 30
        let back = try await Self.codes(p, [0, 1, 30, 59])
        #expect(zip(back, [89, 88, 59, 30]).allSatisfy { abs($0 - $1) <= 1 }, "\(back)")
        var c = Clip(content: .media(a.id), start: 0, duration: 60); c.speedCurve = .bullet
        p.tracks[0].clips = [c]
        let curve = try await Self.codes(p, [0, 15, 30, 45, 59])
        let expected = [0, 15, 30, 45, 59].map { Int(c.sourceTime(atLocal: Double($0), fps: 30) * 30) }
        #expect(zip(curve, expected).allSatisfy { abs($0 - $1) <= 1 }, "\(curve) \(expected)")
        // 素材より長く伸ばした端は最後のコマで止まる
        var f = Clip(content: .media(a.id), start: 0, duration: 60); f.sourceStart = 3
        p.tracks[0].clips = [f]
        #expect(try await Self.codes(p, [0, 29, 30, 59]) == [90, 119, 119, 119])
    }

    @Test func transitionsUseBothSides() async throws {
        let a = try await Self.source("a"), b = try await Self.source("b", fps: 60)
        var p = Self.project([a, b])
        var x = Clip(content: .media(a.id), start: 0, duration: 30); x.sourceStart = 1
        var y = Clip(content: .media(b.id), start: 30, duration: 30); y.sourceStart = 1; y.transition = TransitionSpec(type: "pushLeft", duration: 10)
        x.name = "x"; p.tracks[0].clips = [x, y]
        await CompositionBuilder.prepare(p)
        let built = CompositionBuilder.build(p)
        #expect(Set(built.videoTracks.values).count == 2)
        #expect(try await Self.codes(p, [24, 35]) == [54, 70])
    }

    @Test func rotatedVideoStandsUp() async throws {
        let item = try await Self.source("rot", orientation: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 270, ty: 0))
        #expect(item.orientation == 6 && item.width == 270 && item.height == 480)
        var p = Self.project([item]); p.settings.width = 270; p.settings.height = 480
        p.tracks[0].clips = [Clip(content: .media(item.id), start: 0, duration: 30)]
        let mine = try await Exporter.still(p, frame: 12)
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: item.url)); g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        let real = try await g.image(at: CMTime(value: 12, timescale: 30)).image
        func small(_ c: CGImage) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: 27 * 48 * 4)
            CGContext(data: &px, width: 27, height: 48, bitsPerComponent: 8, bytesPerRow: 108, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(c, in: CGRect(x: 0, y: 0, width: 27, height: 48))
            return px
        }
        let d = zip(small(mine), small(real)).map { abs(Int($0) - Int($1)) }
        #expect(Double(d.reduce(0, +)) / Double(d.count) < 2)
        // 描いた色 (51, 89, 128) が、動画に保存して読み戻し、さらに合成しても変わらない
        let px = small(mine), at = (24 * 27 + 5) * 4
        #expect(zip(px[at..<(at + 3)], [51, 89, 128]).allSatisfy { abs(Int($0) - $1) <= 3 }, "\(px[at..<(at + 3)])")
    }

    /// 指定した高さの音がどれだけ入っているか
    static func level(_ s: [Float], _ hz: Double, _ from: Double, _ to: Double) -> Double {
        var re = 0.0, im = 0.0; let a = Int(from * 48000), b = min(Int(to * 48000), s.count / 2)
        for i in a..<b { let p = 2 * .pi * hz * Double(i) / 48000; re += Double(s[i * 2]) * cos(p); im += Double(s[i * 2]) * sin(p) }
        return 2 * (re * re + im * im).squareRoot() / Double(max(1, b - a))
    }

    @Test func audioMixFollowsVolumeFadesAndDucking() async throws {
        let v = try await Self.source("voice", seconds: 6, tone: 1000), m = try await Self.source("music", seconds: 6, tone: 400)
        var p = Self.project([v, m])
        var voice = Clip(content: .media(v.id), start: 60, duration: 60); voice.audio.ducksMusic = true; voice.audio.role = .voice; voice.audio.volume = 0.5
        var music = Clip(content: .media(m.id), start: 0, duration: 180); music.audio.role = .music; music.audio.fadeIn = 30
        p.tracks[2].clips = [voice]; p.tracks[3].clips = [music]
        var s = try await Exporter.mixdown(p)
        #expect(abs(Double(s.count) / 2 / 48000 - 6) < 0.05)
        let full = 0.25
        #expect(abs(Self.level(s, 400, 1.1, 1.6) - full) < 0.02)
        #expect(abs(Self.level(s, 400, 0.45, 0.55) - full * 0.5) < 0.02)
        #expect(abs(Self.level(s, 400, 2.5, 3.5) - full * 0.28) < 0.02)
        #expect(abs(Self.level(s, 1000, 2.5, 3.5) - full * 0.5) < 0.02)
        #expect(Self.level(s, 1000, 0.2, 1.8) < 0.002)
        #expect(abs(Self.level(s, 400, 5, 5.8) - full) < 0.02)
        // 1 を超える音量も効くこと
        p.tracks[3].clips = []; p.tracks[2].clips[0].audio.volume = 2
        s = try await Exporter.mixdown(p)
        #expect(abs(Self.level(s, 1000, 2.5, 3.5) - full * 2) < 0.04, "\(Self.level(s, 1000, 2.5, 3.5))")
        // 2 倍速でも高さは変わらない
        p.tracks[2].clips[0].audio.volume = 1; p.tracks[2].clips[0].speed = 2; p.tracks[2].clips[0].start = 0
        s = try await Exporter.mixdown(p)
        #expect(Self.level(s, 1000, 0.5, 1.5) > 0.12 && Self.level(s, 2000, 0.5, 1.5) < 0.03)
    }

    @Test func exportsPlayableFiles() async throws {
        let a = try await Self.source("a")
        var p = Self.project([a])
        var c = Clip(content: .media(a.id), start: 0, duration: 60); c.sourceStart = 1
        p.tracks[0].clips = [c, Clip(content: .background(BackgroundSpec(.linear, .white, .black)), start: 60, duration: 15)]
        for f in ExportSettings.Format.allCases {
            var s = ExportSettings(); s.format = f; s.shortSide = f == .gif ? 135 : 270
            let url = Self.folder.appendingPathComponent("out-\(f.rawValue)." + f.fileExtension)
            try await Exporter().run(p, s, to: url) { _ in }
            if f == .gif {
                let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
                #expect(abs(CGImageSourceGetCount(src) - 37) <= 1); continue
            }
            let asset = AVURLAsset(url: url)
            // 音だけのときは、最後の音が鳴り終わる 2 秒まで
            #expect(abs(try await asset.load(.duration).seconds - (f == .audio ? 2 : 2.5)) < 0.05, "\(f)")
            #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
            guard f != .audio else { continue }
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            #expect(try await track.load(.naturalSize) == CGSize(width: 480, height: 270))
            let g = AVAssetImageGenerator(asset: asset); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
            #expect(SampleMedia.decode(try await g.image(at: CMTime(value: 20, timescale: 30)).image) == 50, "\(f)")
        }
        // 範囲を指定した書き出しと、中止
        var s = ExportSettings(); s.range = 30..<60; s.shortSide = 270
        let part = Self.folder.appendingPathComponent("part.mp4")
        try await Exporter().run(p, s, to: part) { _ in }
        #expect(abs(try await AVURLAsset(url: part).load(.duration).seconds - 1) < 0.05)
        let e = Exporter(); e.cancel()
        await #expect(throws: (any Error).self) { try await e.run(p, s, to: Self.folder.appendingPathComponent("no.mp4")) { _ in } }
        #expect(!FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent("no.mp4").path))
    }

    @Test func loudnessMatchesReference() {
        // -20 dBFS の 1kHz 正弦波（両チャンネル）は -20 LUFS 前後になる
        var m = LoudnessMeter()
        let s = (0..<(48000 * 6)).flatMap { i -> [Float] in let v = Float(0.1 * sin(2 * .pi * 997 * Double(i) / 48000)); return [v, v] }
        s.withUnsafeBufferPointer { m.add($0) }
        #expect(abs(m.integrated + 20) < 0.2, "\(m.integrated)")
    }
}
