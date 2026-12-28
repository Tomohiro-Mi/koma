import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

/// 色を敷き詰めた画像（1画素に1色）
private func swatches() -> ([ColorMath.RGB], CIImage) {
    var c: [ColorMath.RGB] = []
    for r in 0..<16 { for g in 0..<16 { for b in 0..<16 { c.append(ColorMath.RGB(Float(r), Float(g), Float(b)) / 15) } } }
    // 1/15 刻みは 8 ビットでちょうど表せる
    let raw: [UInt8] = c.flatMap { [UInt8(($0.x * 255).rounded()), UInt8(($0.y * 255).rounded()), UInt8(($0.z * 255).rounded()), 255] }
    return (c, CIImage(bitmapData: Data(raw), bytesPerRow: 64 * 4, size: CGSize(width: 64, height: 64), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
}
private func read(_ image: CIImage) -> [ColorMath.RGB] {
    var raw = [Float](repeating: 0, count: 64 * 64 * 4)
    FrameRenderer.shared.context.render(image, toBitmap: &raw, rowBytes: 64 * 16, bounds: CGRect(x: 0, y: 0, width: 64, height: 64), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    return stride(from: 0, to: raw.count, by: 4).map { ColorMath.RGB(raw[$0], raw[$0 + 1], raw[$0 + 2]) }
}

@Suite struct GradingTests {
    /// 自動合わせの見積もりが、実際に描いた色と一致すること
    @Test func estimateMatchesPicture() {
        let (colors, image) = swatches()
        #expect(zip(colors, read(image)).allSatisfy { abs($0.x - $1.x) < 0.002 && abs($0.y - $1.y) < 0.002 && abs($0.z - $1.z) < 0.002 }, "素の画像が読めていない")
        var looks: [(String, ColorAdjust)] = [
            ("明るさと色温度", .make { $0.exposure = 0.3; $0.temperature = 0.6; $0.tint = -0.5 }), ("暗く青く", .make { $0.exposure = -0.4; $0.temperature = -0.7; $0.contrast = -0.4 }),
            ("コントラスト", .make { $0.contrast = 0.6; $0.saturation = 0.4; $0.vibrance = 0.5 }), ("明暗", .make { $0.highlights = -0.6; $0.shadows = 0.7; $0.fade = 0.5; $0.hue = 0.2 }),
            ("ホイール", .make { $0.liftB = 0.2; $0.gammaR = 0.3; $0.gammaG = -0.2; $0.gainR = 0.2; $0.gainB = -0.3 }),
            ("全部", .make { $0.exposure = 0.1; $0.contrast = 0.2; $0.hue = -0.1; $0.fade = 0.3; $0.curves = ColorPresets.curves[7].curves; $0.bands = ColorPresets.bands[7].bands }),
        ]
        looks += ColorPresets.curves.map { q in (q.label, .make { $0.curves = q.curves }) } + ColorPresets.bands.map { q in (q.label, .make { $0.bands = q.bands }) }
        for (name, c) in looks {
            let math = ColorMath(c), drawn = read(FrameRenderer.shared.grade(image, c, time: 0, size: CGSize(width: 64, height: 64)))
            let gaps = zip(colors, drawn).map { p, q in let d = math(p) - q; return max(d.max(), -d.min()) }
            #expect(gaps.max()! < 0.012, "\(name): 最大の差 \(gaps.max()!)")
            #expect(gaps.reduce(0, +) / Float(gaps.count) < 0.003, "\(name)")
        }
    }

    /// 透けた所の色がカーブや色ごとの調整で濁らないこと
    @Test func translucentEdgesKeepTheirColor() {
        let c = ColorAdjust.make { $0.curves = ColorPresets.curves[1].curves; $0.bands[.red] = .init(0, 0.3, 0.2) }
        let solid = CIImage(color: CIColor(red: 0.8, green: 0.3, blue: 0.3)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let half = solid.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.5)])
        let size = CGSize(width: 64, height: 64)
        let a = read(FrameRenderer.shared.grade(solid, c, time: 0, size: size))[100], b = read(FrameRenderer.shared.grade(half, c, time: 0, size: size))[100] * 2
        #expect(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01 && abs(a.z - b.z) < 0.01, "\(a) \(b)")
    }

    /// 色かぶりのある写真を混ぜ、並び全体と1枚の両方に合わせられること
    @Test func clipsAreMatched() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("koma-match-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = CGSize(width: 320, height: 180), scene = SampleScenes.image(6, size: size)
        let casts: [ColorAdjust] = [.init(), .init(), .make { $0.temperature = 0.6 }, .make { $0.exposure = -0.35; $0.temperature = -0.4 }, .init()]
        var p = Project(name: "合わせ")
        for (i, c) in casts.enumerated() {
            let url = folder.appendingPathComponent("\(i).png")
            try FrameRenderer.shared.context.writePNGRepresentation(of: FrameRenderer.shared.grade(scene, c, time: 0, size: size).cropped(to: CGRect(origin: .zero, size: size)), to: url, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            let m = MediaItem(kind: .photo, path: url.path, name: "\(i)", width: 320, height: 180)
            p.media.append(m); p.insertInMain([Clip(content: .media(m.id), start: 0, duration: 30, name: "\(i)")], at: 9999)
        }
        // 題字の背景のように、わざと暗くしたもの
        var dark = Clip(content: .media(p.media[0].id), start: 0, duration: 30, name: "背景"); dark.color.exposure = -0.5
        p.insertInMain([dark], at: 9999)
        let clips = p.mainTrack!.clips
        func stats(_ c: Clip) async -> ColorStats { let math = ColorMath(c.look()); return ColorStats(await ColorSampler.pixels(c, p.mediaItem(for: c)!, fps: p.fps).map { math($0) }) }
        func gap(_ a: ColorStats, _ b: ColorStats) -> Double { zip(ColorStats.fields, ColorStats.weights).reduce(0) { $0 + abs(a[keyPath: $1.0] - b[keyPath: $1.0]) * $1.1 } }
        let goal = await stats(clips[0])

        let even = await ColorSampler.match(p)
        #expect(even.count == 5 && even[clips[5].id] == nil)
        #expect(even[clips[0].id]!.isNegligible)
        for i in [2, 3] { var c = clips[i]; let before = await stats(c); c.colorMatch = even[c.id]; let after = await stats(c); #expect(gap(after, goal) < gap(before, goal) * 0.9, "\(i)") }

        let one = await ColorSampler.match(p, ids: [clips[2].id, clips[3].id], reference: clips[0].id)
        #expect(one.count == 2 && one[clips[2].id]?.source == "0")
        for i in [2, 3] { var c = clips[i]; let before = await stats(c); c.colorMatch = one[c.id]; let after = await stats(c); #expect(gap(after, goal) < gap(before, goal) * 0.25, "\(i)") }
        #expect(await ColorSampler.match(p, ids: [clips[0].id]).isEmpty, "1つだけではならせない")
    }
}
