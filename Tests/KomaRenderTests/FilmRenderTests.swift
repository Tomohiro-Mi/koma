import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

private let size = CGSize(width: 192, height: 108)
private func read(_ image: CIImage) -> [ColorMath.RGB] {
    var raw = [Float](repeating: 0, count: 192 * 108 * 4)
    FrameRenderer.shared.context.render(image, toBitmap: &raw, rowBytes: 192 * 16, bounds: CGRect(origin: .zero, size: size), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    return stride(from: 0, to: raw.count, by: 4).map { ColorMath.RGB(raw[$0], raw[$0 + 1], raw[$0 + 2]) }
}
private func flat(_ v: Double, _ rect: CGRect = CGRect(origin: .zero, size: size)) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!).cropped(to: rect) }
private func mean(_ p: [ColorMath.RGB]) -> ColorMath.RGB { p.reduce(.zero, +) / Float(p.count) }
private func spread(_ p: [ColorMath.RGB]) -> Float { let m = ColorMath.luma(mean(p)); return (p.reduce(Float(0)) { let d = ColorMath.luma($1) - m; return $0 + d * d } / Float(p.count)).squareRoot() }
private func gap(_ a: [ColorMath.RGB], _ b: [ColorMath.RGB]) -> Float { zip(a, b).reduce(Float(0)) { let d = $1.0 - $1.1; return $0 + max(d.max(), -d.min()) } / Float(a.count) }
private func plain(_ id: String = "portra400") -> FilmLook { var f = FilmLook(Films.stock(id)!); f.grain = 0; f.halation = 0; f.weave = 0; f.flicker = 0; return f }

@Suite struct FilmRenderTests {
    private let r = FrameRenderer.shared

    /// 描いた色が計算どおりになり、強さ 0 なら元のままであること
    @Test func colorMatchesTheMath() {
        let scene = SampleScenes.image(4, size: size).cropped(to: CGRect(origin: .zero, size: size)), base = read(scene)
        for s in Films.all {
            var f = plain(s.id)
            let m = FilmMath(s, print: Films.print(f.print)), want = base.map { m($0) }, got = read(r.film(scene, f, time: 0, size: size))
            #expect(gap(want, got) < 0.006, "\(s.label) \(gap(want, got))")
            f.amount = 0
            #expect(gap(base, read(r.film(scene, f, time: 0, size: size))) < 0.002, "\(s.label)")
        }
    }
    @Test func filmsDiffer() {
        let list = Films.all.map { ($0.label, read(PreviewRenderer.film($0.id, size: size))) }
        for i in list.indices { for j in 0..<i { #expect(gap(list[i].1, list[j].1) > 0.008, "\(list[i].0) と \(list[j].0) が似すぎ") } }
        let prints = Films.prints.map { p -> [ColorMath.RGB] in var f = plain(); f.print = p.id; return read(r.film(SampleScenes.image(4, size: size), f, time: 0, size: size)) }
        for i in prints.indices { for j in 0..<i { #expect(gap(prints[i], prints[j]) > 0.008) } }
    }
    /// 粒子は中間で強く、真っ黒と真っ白では消え、明るさの平均を変えず、コマごとに変わること
    @Test func grainFollowsTheTone() {
        var f = plain(); f.amount = 0; f.grain = 0.6; f.grainSize = 0.5
        func drawn(_ v: Double, _ t: Double = 0) -> [ColorMath.RGB] { read(r.film(flat(v), f, time: t, size: size)) }
        let middle = drawn(0.42)
        #expect(spread(middle) > 0.02 && spread(middle) > spread(drawn(0.92)) * 2 && spread(middle) > spread(drawn(0.08)) * 2)
        #expect(spread(drawn(0)) < 0.001 && spread(drawn(1)) < 0.001)
        #expect(abs(ColorMath.luma(mean(middle)) - 0.42) < 0.012, "\(mean(middle))")
        #expect(gap(middle, drawn(0.42, 1 / 24.0)) > 0.02 && gap(middle, drawn(0.42, 0.01)) < 0.0001)
    }
    /// 暗い所に置いた明かりのまわりだけが赤くなり、離れた所と明かりの中は変わらないこと
    @Test func halationIsRedAroundLights() {
        var f = plain(); f.amount = 0; f.halation = 1
        let scene = flat(1, CGRect(x: 80, y: 40, width: 30, height: 30)).composited(over: flat(0.05)), p = read(r.film(scene, f, time: 0, size: size))
        let at = { (x: Int, y: Int) in p[(107 - y) * 192 + x] }
        let edge = at(78, 55), far = at(5, 5), core = at(95, 55)
        #expect(edge.x > 0.15 && edge.x > edge.y * 1.3 && edge.y >= edge.z, "\(edge)")
        #expect(far.max() < 0.07 && core.min() > 0.98, "\(far) \(core)")
    }
    /// 揺れても端に何もない所が見えず、ちらつきで明るさが動くこと
    @Test func weaveKeepsEdgesCovered() {
        var f = plain(); f.amount = 0; f.weave = 1
        for i in 0..<48 { let p = read(r.film(flat(0.8), f, time: Double(i) / 24, size: size)); #expect(p.allSatisfy { $0.min() > 0.78 }, "\(i) コマ目の端") }
        f.weave = 0; f.flicker = 1
        let l = (0..<24).map { ColorMath.luma(mean(read(r.film(flat(0.5), f, time: Double($0) / 24, size: size)))) }
        #expect(l.max()! - l.min()! > 0.02 && l.max()! < 0.56 && l.min()! > 0.44, "\(l.min()!) \(l.max()!)")
    }
    /// 透けた所は透けたまま、色も濁らないこと
    @Test func alphaIsKept() {
        let half = flat(0.6).applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.5)]), f = plain("gold200")
        let a = mean(read(r.film(flat(0.6), f, time: 0, size: size))), b = mean(read(r.film(half, f, time: 0, size: size))) * 2
        #expect((a - b).max() < 0.01 && (b - a).max() < 0.01, "\(a) \(b)")
    }
}
