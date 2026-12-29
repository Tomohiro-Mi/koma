import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

/// 声の処理と音量そろえを、作った音で確かめる
@Suite(.serialized, .timeLimit(.minutes(2))) struct VoiceTests {
    static let rate = 48000
    static func file(_ name: String, channels: Int = 1, seconds: Double, _ body: (Double) -> Double) async throws -> MediaItem {
        try FileManager.default.createDirectory(at: TimelineTests.folder, withIntermediateDirectories: true)
        let u = TimelineTests.folder.appendingPathComponent(name + ".wav"), n = Int(seconds * Double(rate))
        let b = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(channels))!, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n { let v = Float(body(Double(i) / Double(rate))); for c in 0..<channels { b.floatChannelData![c][i] = v } }
        try { let f = try AVAudioFile(forWriting: u, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 24]); try f.write(from: b) }()
        return try #require(await MediaImporter.item(u))
    }
    static func project(_ items: [MediaItem], _ clips: [Clip]) -> Project {
        var p = TimelineTests.project(items)
        p.tracks = [Track(kind: .video, name: "v"), Track(kind: .audio, name: "a")]; p.tracks[1].clips = clips
        return p
    }
    static func rms(_ s: [Float], _ a: Double, _ b: Double) -> Double {
        let r = Int(a * Double(rate)) * 2..<Int(b * Double(rate)) * 2
        return (s[r].reduce(0.0) { $0 + Double($1 * $1) } / Double(r.count)).squareRoot()
    }
    /// 目印の短い音が何秒に鳴るか
    static func click(_ s: [Float], _ r: Range<Double>) -> Double {
        let lo = Int(r.lowerBound * Double(rate)), hi = min(s.count / 2, Int(r.upperBound * Double(rate)))
        return Double((lo..<hi).max { abs(s[$0 * 2]) < abs(s[$1 * 2]) }!) / Double(rate)
    }

    @Test func 雑音を減らしても時刻がずれない() async throws {
        // 1分の区切りをまたぐ所で、短い音の並びと風のような雑音
        nonisolated(unsafe) var seed: UInt64 = 7, low = 0.0
        let marks = [61.0, 62.5]
        let m = try await Self.file("wind", channels: 2, seconds: 64) { t in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            low += 0.03 * (Double(seed >> 40) / Double(1 << 24) * 2 - 1 - low)
            return low * 0.6 + marks.reduce(0) { $0 + (abs(t - $1) < 0.0005 ? 0.9 : 0) }
        }
        var c = Clip(content: .media(m.id), start: 15, duration: 90); c.sourceStart = 60.5; c.audio.role = .voice
        let raw = try await Exporter.mixdown(Self.project([m], [c]))
        c.audio.voice = VoiceCare(noise: 1, clarity: 0)
        let all = try await Exporter.mixdown(Self.project([m], [c]))
        #expect(Self.rms(all, 1.3, 2.3) < Self.rms(raw, 1.3, 2.3) * 0.25, "\(Self.rms(all, 1.3, 2.3)) \(Self.rms(raw, 1.3, 2.3))")
        c.audio.voice = VoiceCare(noise: 0.5, clarity: 0)
        let half = try await Exporter.mixdown(Self.project([m], [c]))
        let ratio = Self.rms(half, 1.3, 2.3) / Self.rms(raw, 1.3, 2.3); #expect((0.42...0.62).contains(ratio), "\(ratio)")
        // 半分残した元の音の目印が、処理前と同じ時刻に鳴る
        for w in [0.9..<1.1, 2.4..<2.6] { #expect(abs(Self.click(half, w) - Self.click(raw, w)) < 0.0005, "\(Self.click(half, w)) \(Self.click(raw, w))") }
    }

    @Test func 声の輪郭を立てると大小の差が縮まる() async throws {
        let m = try await Self.file("levels", seconds: 6) { t in (t < 3 ? 0.04 : 0.5) * sin(2 * .pi * 700 * t) + 0.1 * sin(2 * .pi * 35 * t) }
        var c = Clip(content: .media(m.id), start: 0, duration: 180); c.audio.role = .voice
        let raw = try await Exporter.mixdown(Self.project([m], [c]))
        c.audio.voice = VoiceCare(noise: 0, clarity: 0.8)
        let made = try await Exporter.mixdown(Self.project([m], [c]))
        func low(_ s: [Float], _ f: Double) -> Double { var a = 0.0, b = 0.0; for i in 48000..<96000 { let w = 2 * .pi * f * Double(i) / 48000; a += Double(s[i * 2]) * cos(w); b += Double(s[i * 2]) * sin(w) }; return hypot(a, b) / 24000 }
        #expect(low(made, 700) / low(raw, 700) > 1.3 && low(made, 35) / low(raw, 35) < 0.6, "\(low(made, 700) / low(raw, 700)) \(low(made, 35) / low(raw, 35))")
        #expect(Self.rms(made, 4, 5.5) / low(made, 700) < 0.75 * Self.rms(raw, 4, 5.5) / low(raw, 700))
        #expect(made.allSatisfy { abs($0) <= 1 })
    }

    @Test func 音量差をそろえる() async throws {
        let quiet = try await Self.file("quiet", seconds: 3) { 0.05 * sin(2 * .pi * 900 * $0) }, loud = try await Self.file("loud", seconds: 3) { 0.6 * sin(2 * .pi * 900 * $0) }, still = try await Self.file("still", seconds: 3) { _ in 0 }
        var a = Clip(content: .media(quiet.id), start: 0, duration: 90), b = Clip(content: .media(loud.id), start: 90, duration: 90), z = Clip(content: .media(still.id), start: 180, duration: 90)
        for r in [\Clip.audio.role] { a[keyPath: r] = .voice; b[keyPath: r] = .voice; z[keyPath: r] = .voice }
        b.audio.volume = 0.1; b.audio.fadeIn = 40 // いまの音量やフェードには左右されない
        var p = Self.project([quiet, loud, still], [a, b, z])
        let g = await LevelMatcher.match(p, ids: [a.id, b.id, z.id]) { _ in }
        #expect(g.count == 2 && g[a.id]! > 1.5 && g[b.id]! < 0.5, "\(g)")
        for (id, v) in g { p.update(id) { $0.audio.level = v; $0.audio.volume = 1; $0.audio.fadeIn = 0 } }
        let s = try await Exporter.mixdown(p), x = Self.rms(s, 0.5, 2.5), y = Self.rms(s, 3.5, 5.5)
        #expect(abs(20 * log10(x / y)) < 0.5, "\(x) \(y)")
        #expect(LevelMatcher.gain(loudness: -30, peak: 0.9)! < 1.12 && LevelMatcher.gain(loudness: -50, peak: 0.01)! == 4 && LevelMatcher.gain(loudness: -60, peak: 0.01) == nil)
    }

    @Test func 音だけの書き出しにも声の処理が入る() async throws {
        let m = try await Self.file("hum", seconds: 3) { 0.3 * sin(2 * .pi * 35 * $0) + 0.02 * sin(2 * .pi * 800 * $0) }
        var c = Clip(content: .media(m.id), start: 0, duration: 90); c.audio.role = .voice; c.audio.voice = VoiceCare(noise: 0, clarity: 1)
        let u = TimelineTests.folder.appendingPathComponent("voice.m4a"); var s = ExportSettings(); s.format = .audio; s.evensLoudness = false
        try await Exporter().run(Self.project([m], [c]), s, to: u) { _ in }
        let out = try #require(await MediaImporter.item(u)), v = try #require(await AudioReader.samples(out, rate: 48000))
        let r = (v[48000..<96000].reduce(0.0) { $0 + Double($1 * $1) } / 48000).squareRoot(); #expect(r < 0.12 && r > 0.005, "\(r)")
    }

    @Test func 似た写真を見分ける() async throws {
        try FileManager.default.createDirectory(at: TimelineTests.folder, withIntermediateDirectories: true)
        // 見本の風景3つを、少しずつ切り取り方を変えて撮ったことにする
        var items: [MediaItem] = []
        for (k, scene) in [0, 4, 9].enumerated() {
            let big = SampleScenes.image(scene, size: CGSize(width: 900, height: 600))
            for n in 0..<3 {
                let e = big.extent, crop = big.cropped(to: CGRect(x: e.width * 0.03 * Double(n), y: e.height * 0.02 * Double(n), width: e.width * 0.9, height: e.height * 0.9))
                let shown = n == 1 ? crop.clampedToExtent().applyingGaussianBlur(sigma: 1.6).cropped(to: crop.extent) : crop
                let u = TimelineTests.folder.appendingPathComponent("burst\(k)\(n).png")
                try FrameRenderer.shared.context.writePNGRepresentation(of: shown, to: u, format: .RGBA8, colorSpace: ColorSpaces.srgb)
                var m = MediaItem(kind: .photo, path: u.path, name: u.lastPathComponent, createdAt: StackDates.base.addingTimeInterval(Double(k) * 60 + Double(n) * 2)); m.score = 0.5
                items.append(m)
            }
        }
        let traits = await PhotoSense.traits(items); #expect(traits.count == 9)
        let count = PhotoStacks.apply(&items, traits)
        let near = (0..<3).map { traits[items[$0 * 3].id]!.distance(traits[items[$0 * 3 + 2].id]!) }, far = traits[items[0].id]!.distance(traits[items[3].id]!)
        #expect(count == 3 && (0..<3).allSatisfy { k in Set(items[(k * 3)..<(k * 3 + 3)].map(\.stackID)).count == 1 }, "\(count) \(near) \(far)")
        #expect((0..<3).allSatisfy { items[$0 * 3 + 1].isStackTop != true }) // ぼけた1枚は選ばれない
        let again = await PhotoSense.traits(items); #expect(again[items[0].id]!.print == traits[items[0].id]!.print)
    }
    enum StackDates { static let base = Date(timeIntervalSince1970: 1_780_000_000) }
}
