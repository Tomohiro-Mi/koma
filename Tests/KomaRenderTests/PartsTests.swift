import Accelerate
import CoreImage
import CoreText
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

private let small = CGSize(width: 160, height: 90)

/// 画像を比べるための縮小した画素列
private func pixels(_ image: CIImage) -> [Float] {
    var raw = [UInt8](repeating: 0, count: 160 * 90 * 4)
    FrameRenderer.shared.context.render(image, toBitmap: &raw, rowBytes: 640, bounds: CGRect(origin: .zero, size: small), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    return vDSP.integerToFloatingPoint(raw, floatingPointType: Float.self)
}
/// 画素値の差の平均（0…255）
private func difference(_ a: [Float], _ b: [Float]) -> Double { Double(vDSP.meanMagnitude(vDSP.subtract(a, b))) }

@Suite struct KernelTests {
    @Test func everyCatalogEntryHasKernel() {
        let tr = Kernels.names(.transitions), fx = Kernels.names(.effects), ov = Kernels.names(.overlays)
        for t in Catalog.transitions { #expect(tr.contains("tr_" + t.id), "\(t.id)") }
        let builtIn: Set = ["blur", "tiltShift", "glow", "softFocus"]
        for e in Catalog.effects where !builtIn.contains(e.id) { #expect(fx.contains("fx_" + e.id), "\(e.id)") }
        let drawn: Set = ["letterbox", "whiteFrame", "roundFrame", "instant", "filmStrip", "viewfinder", "vhsHud", "dateStamp", "progress", "timecode"]
        for o in Catalog.overlays where !drawn.contains(o.id) { #expect(ov.contains("ov_" + o.id), "\(o.id)") }
        for s in BackgroundSpec.Style.allCases { #expect(Kernels.names(.backgrounds).contains("bg_" + s.rawValue)) }
        for l in Kernels.Library.allCases { #expect(Kernels.isReady(l), "\(l)") }
    }

    /// 切り替えは 0 で前の画、1 で後の画になり、途中はどれも互いに違うこと
    @Test func transitionsStartAndEndCleanlyAndDiffer() {
        let a = pixels(SampleScenes.image(3, size: small)), b = pixels(SampleScenes.image(7, size: small))
        var middles: [(String, [Float])] = []
        for t in Catalog.transitions {
            #expect(difference(pixels(PreviewRenderer.transition(t.id, progress: 0, size: small, from: 3, to: 7)), a) < 4, "\(t.id) の開始")
            #expect(difference(pixels(PreviewRenderer.transition(t.id, progress: 1, size: small, from: 3, to: 7)), b) < 4, "\(t.id) の終了")
            // 白くなりきる瞬間は似て当然なので、2つの時点を合わせて比べる
            middles.append((t.id, [0.25, 0.62].flatMap { pixels(PreviewRenderer.transition(t.id, progress: $0, size: small, from: 3, to: 7)) }))
        }
        for i in middles.indices { for j in 0..<i { #expect(difference(middles[i].1, middles[j].1) > 0.8, "\(middles[i].0) と \(middles[j].0) が同じ") } }
    }

    @Test func effectsAndOverlaysChangeThePictureDifferently() {
        let base = pixels(SampleScenes.image(6, size: small))
        var seen: [(String, [Float])] = [("元の画像", base)]
        for e in Catalog.effects { seen.append((e.id, pixels(PreviewRenderer.effect(e.id, time: 1.07, size: small)))) }
        for o in Catalog.overlays { seen.append(("飾り " + o.id, pixels(PreviewRenderer.overlay(o.id, time: 2.4, size: small)))) }
        for i in seen.indices { for j in 0..<i where !(seen[i].0.hasPrefix("飾り") && !seen[j].0.hasPrefix("飾り")) { #expect(difference(seen[i].1, seen[j].1) > 0.12, "\(seen[i].0) と \(seen[j].0) が同じ") } }
    }

    @Test func filtersDiffer() {
        let list = Filters.all.map { ($0.id, pixels(PreviewRenderer.filter($0.id, size: small))) }
        for i in list.indices { for j in 0..<i { #expect(difference(list[i].1, list[j].1) > 0.5, "\(list[i].0) と \(list[j].0) が同じ") } }
    }

    /// 縦の写真の余白ぼかしが、端まで均一であること（端数の画素が透けて片側だけ暗くなったことがある）
    @Test func blurredMarginIsEven() throws {
        for (w, h) in [(1080, 1440), (1203, 1597), (777, 1013)] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("koma-even-\(w).png")
            defer { try? FileManager.default.removeItem(at: url) }
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            try FrameRenderer.shared.context.writePNGRepresentation(of: CIImage(color: CIColor(red: 0.8, green: 0.5, blue: 0.4)).cropped(to: rect), to: url, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            let m = MediaItem(kind: .photo, path: url.path, name: "", width: w, height: h)
            var p = Project(name: ""); p.media = [m]
            var c = Clip(content: .media(m.id), start: 0, duration: 30, name: ""); c.fit = .blurFill
            p.insertInMain([c], at: 0)
            let px = pixels(FrameRenderer.shared.render(RenderPlan(p), frame: 10, size: small) { _ in nil })
            let at = { (x: Int, y: Int) in px[(y * 160 + x) * 4] }
            for y in [0, 45, 89] { for x in [0, 1, 20, 140, 158, 159] { #expect(abs(at(x, y) - at(10, 45)) < 3, "\(w)×\(h) の (\(x), \(y))") } }
        }
    }
    @Test func subtitlesFollowTheVoice() {
        let cues = Transcriber.cues([("今年は", 0, 1), ("京都。", 1, 3), ("花火", 3, 6), ("大会。", 6, 9)])
        #expect(cues.map(\.text) == ["今年は京都", "花火大会"])
        let t = Transcriber.tighten(cues, to: [0.2...2.4, 5.0...7.0])
        #expect(abs(t[0].start - 0.15) < 0.001 && abs(t[0].end - 2.7) < 0.001)
        #expect(abs(t[1].start - 4.95) < 0.001 && abs(t[1].end - 7.3) < 0.001)
    }
    /// 何もない所と、最後に消えたあとは真っ黒であること
    @Test func emptyCanvasIsBlack() {
        let px = pixels(FrameRenderer.shared.render(RenderPlan(Project(name: "")), frame: 0, size: small) { _ in nil })
        #expect(stride(from: 0, to: px.count, by: 4).allSatisfy { px[$0] == 0 && px[$0 + 1] == 0 && px[$0 + 2] == 0 })
    }
    @Test func fontsExist() {
        for f in FontCatalog.all { #expect(CTFontCopyPostScriptName(CTFontCreateWithName(f.id as CFString, 20, nil)) as String == f.id) }
    }
}
