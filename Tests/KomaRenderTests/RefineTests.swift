import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

/// 静止、なめらかなスロー、手ぶれ補正を、実際の動画を通して確かめる
@Suite(.serialized, .timeLimit(.minutes(2))) struct RefineTests {
    static let size = CGSize(width: 320, height: 180)

    /// 細かい模様の絵を、与えた動きで揺らす
    static let texture: CIImage = {
        let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 120, height: 90))
        let gray = noise.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        let big = gray.transformed(by: CGAffineTransform(scaleX: 6, y: 6)).applyingGaussianBlur(sigma: 3).cropped(to: CGRect(x: 60, y: 45, width: 600, height: 450)).transformed(by: CGAffineTransform(translationX: -200, y: -135))
        return CIImage(cgImage: FrameRenderer.shared.context.createCGImage(big, from: big.extent)!).transformed(by: CGAffineTransform(translationX: big.extent.minX, y: big.extent.minY))
    }()
    static func shake(_ t: Double) -> (x: Double, y: Double, r: Double) {
        let i = (t * 30).rounded()
        return (-12 * t + 3.2 * sin(i * 1.9) + 1.5 * sin(i * 0.83), 2.6 * cos(i * 2.3), 0.008 * sin(i * 1.4))
    }
    static func shaky(orientation: CGAffineTransform = .identity) async throws -> MediaItem {
        try FileManager.default.createDirectory(at: TimelineTests.folder, withIntermediateDirectories: true)
        let url = TimelineTests.folder.appendingPathComponent("shaky\(orientation.isIdentity ? "" : "-r").mov")
        if !FileManager.default.fileExists(atPath: url.path) {
            try await SampleMedia.movie(url, size: size, seconds: 4, fps: 30, orientation: orientation) { t, s in
                let k = shake(t)
                return texture.transformed(by: CGAffineTransform(translationX: s.width / 2 + k.x, y: s.height / 2 + k.y).rotated(by: k.r).translatedBy(x: -s.width / 2, y: -s.height / 2)).cropped(to: CGRect(origin: .zero, size: s))
            }
        }
        return try #require(await MediaImporter.item(url))
    }
    static func project(_ m: MediaItem, _ c: Clip) -> Project {
        var p = Project(name: "t", settings: ProjectSettings(width: m.width, height: m.height, fps: 30))
        p.media = [m]; p.tracks[0].clips = [c]
        return p
    }
    static func images(_ p: Project, _ frames: Range<Int>) async throws -> [CGImage] {
        await CompositionBuilder.prepare(p); await Refiner.run(p)
        #expect(!Refiner.isNeeded(p))
        let built = CompositionBuilder.build(p)
        let g = AVAssetImageGenerator(asset: built.composition)
        g.videoComposition = built.videoComposition(RenderPlan(p), size: p.settings.size)
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        var out: [CGImage] = []
        for f in frames { out.append(try await g.image(at: CMTime(value: CMTimeValue(f), timescale: 30)).image) }
        return out
    }
    static func motions(_ list: [CGImage]) -> [FrameMotion] {
        let w = list[0].width, h = list[0].height, t = MotionTracker(width: w, height: h)
        return list.map { i in
            var px = [UInt8](repeating: 0, count: w * h)
            CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
            return t.add(px, rowBytes: w)
        }
    }
    /// 動きの変わり方の荒さ
    static func jerk(_ m: [FrameMotion]) -> Double {
        let v = m.dropFirst().map { $0 }
        return zip(v, v.dropFirst()).reduce(0) { $0 + abs($1.1.dx - $1.0.dx) + abs($1.1.dy - $1.0.dy) + abs($1.1.rotation - $1.0.rotation) } / Double(v.count - 1)
    }

    @Test func 静止は長くても同じコマのまま() async throws {
        let a = try await TimelineTests.source("still-a"), b = try await TimelineTests.source("still-b", fps: 60)
        for (m, reversed) in [(a, false), (b, false), (a, true)] {
            var p = TimelineTests.project([m])
            var c = Clip(content: .media(m.id), start: 0, duration: 60); c.sourceStart = 1; c.isReversed = reversed
            p.tracks[0].clips = [c]
            let shown = try await TimelineTests.codes(p, [20, 21])
            let made = p.freeze(c.id, at: 20, seconds: 5); #expect(made != nil)
            let now = try await TimelineTests.codes(p, [19, 20, 21, 95, 160, 169, 170, 171])
            #expect(now[1...5].allSatisfy { $0 == shown[0] } && now[6] == shown[0] && now[7] == shown[1], "\(m.fps) \(reversed) \(shown) \(now)")
        }
    }

    @Test func スローで足りないコマを作る() async throws {
        let url = TimelineTests.folder.appendingPathComponent("slide.mov")
        try FileManager.default.createDirectory(at: TimelineTests.folder, withIntermediateDirectories: true)
        try await SampleMedia.movie(url, size: Self.size, seconds: 2, fps: 30) { t, s in
            CIImage(color: CIColor(red: 0.9, green: 0.6, blue: 0.2)).cropped(to: CGRect(x: 20 + (t * 30).rounded() * 4, y: 60, width: 50, height: 50))
                .composited(over: CIImage(color: CIColor(red: 0.2, green: 0.35, blue: 0.5)).cropped(to: CGRect(origin: .zero, size: s)))
        }
        let m = try #require(await MediaImporter.item(url))
        /// 四角の中央の横位置と、背景・四角の色
        func look(_ i: CGImage) -> (x: Double, back: [Int], box: [Int]) {
            let w = i.width, h = i.height; var px = [UInt8](repeating: 0, count: w * h * 4)
            CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
            let row = (h - 85) * w, xs = (0..<w).filter { px[(row + $0) * 4] > 140 }
            guard let a = xs.first, let b = xs.last else { return (-1, [], []) }
            let k = (row + (a + b) / 2) * 4
            return (Double(a + b) / 2, px[0..<3].map { Int($0) }, px[k..<(k + 3)].map { Int($0) })
        }
        for (speed, reversed) in [(0.5, false), (0.25, false), (0.4, false), (0.5, true)] {
            var c = Clip(content: .media(m.id), start: 0, duration: 40); c.sourceStart = 0.4; c.speed = speed; c.isReversed = reversed
            func step(_ smooth: Bool) async throws -> (steps: [Double], first: Double, back: [Int], box: [Int]) {
                c.isSmooth = smooth
                let v = try await Self.images(Self.project(m, c), 0..<16).map(look)
                return (zip(v, v.dropFirst()).map { $1.x - $0.x }, v[0].x, v[3].back, v[3].box)
            }
            let rough = try await step(false), fine = try await step(true), want = 4 * speed * (reversed ? -1 : 1)
            #expect(rough.steps.contains { abs($0) < 0.5 }) // 作らなければ同じコマが続く
            #expect(fine.steps.allSatisfy { abs($0 - want) <= (speed == 0.4 ? 1.1 : 0.8) }, "\(speed) \(reversed) \(fine.steps)")
            #expect(abs(fine.first - rough.first) <= 2.1, "\(rough.first) \(fine.first)")
            for (a, b) in [(fine.back, rough.back), (fine.box, rough.box)] { #expect(zip(a, b).allSatisfy { abs($0 - $1) <= 3 }, "\(a) \(b)") }
        }
    }

    @Test func 手ぶれが止まる() async throws {
        let m = try await Self.shaky(), turned = try await Self.shaky(orientation: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0))
        #expect(turned.orientation == 6)
        for (item, reversed, smooth) in [(m, false, false), (turned, false, false), (m, true, false), (m, false, true), (m, true, true)] {
            var c = Clip(content: .media(item.id), start: 0, duration: smooth ? 40 : 60); c.sourceStart = 0.5; c.isReversed = reversed; c.isSmooth = smooth
            if smooth { c.speed = 0.5 }
            let before = Self.jerk(Self.motions(try await Self.images(Self.project(item, c), 5..<27)))
            c.stabilization = Stabilization(strength: 0.6, from: 0.5, to: 2.5)
            let shown = try await Self.images(Self.project(item, c), 5..<27), after = Self.jerk(Self.motions(shown))
            #expect(after < before * 0.2, "向き \(item.orientation) 逆 \(reversed) なめらか \(smooth): \(before) → \(after)")
        }
    }

    @Test func エフェクトは弱くなると元の絵に戻る() throws {
        let p = Project(name: "t", settings: ProjectSettings(width: 320, height: 180, fps: 30)), plan = RenderPlan(p)
        let base = Self.texture.cropped(to: CGRect(origin: .zero, size: Self.size))
        func pixels(_ c: Clip, _ f: Double) throws -> [UInt8] {
            let i = try #require(FrameRenderer.shared.cgImage(FrameRenderer.shared.stylize(base, c, plan, f, Self.size), size: Self.size))
            return [UInt8](i.dataProvider!.data! as Data)
        }
        func gap(_ a: [UInt8], _ b: [UInt8]) -> Double { Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count) }
        var c = Clip(content: .adjustment, start: 0, duration: 60)
        let plain = try pixels(c, 10)
        for e in Catalog.effects {
            var x = EffectInstance(type: e.id, amount: e.value); x.shape(.grow, duration: 60, fps: 30, at: 0)
            c.effects = [x]
            #expect(try gap(pixels(c, 0), plain) == 0, "\(e.id)")
            #expect(try gap(pixels(c, 0.4), plain) < 6, "\(e.id)")
            var y = x; y.keyframes = nil; let last = try pixels(c, 59); c.effects = [y]
            #expect(try gap(last, pixels(c, 59)) < 0.5, "\(e.id)")
        }
    }
}
