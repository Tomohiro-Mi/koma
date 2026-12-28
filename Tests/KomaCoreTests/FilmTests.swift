import Foundation
import Testing
@testable import KomaCore

@Suite struct FilmTests {
    private func gray(_ m: FilmMath, _ v: Float) -> ColorMath.RGB { m(ColorMath.RGB(repeating: v)) }

    /// どの組み合わせでも、灰色の階段が逆転せず、中間の明るさが大きく変わらないこと
    @Test func toneStaysInOrder() {
        for s in Films.all { for p in Films.prints {
            let m = FilmMath(s, print: p), l = (0...32).map { ColorMath.luma(gray(m, Float($0) / 32)) }
            #expect(zip(l, l.dropFirst()).allSatisfy { $0 <= $1 + 0.0005 }, "\(s.label) \(p.label) の濃淡が逆転")
            #expect(l[0] < (p.id == "faded" ? 0.17 : 0.13) && l[32] > 0.88, "\(s.label) \(p.label) 黒 \(l[0]) 白 \(l[32])")
            #expect(abs(ColorMath.luma(gray(m, 0.461)) - 0.465) < 0.07, "\(s.label) \(p.label) 中間 \(ColorMath.luma(gray(m, 0.461)))")
        } }
    }
    /// 変換表が滑らかで、格子の間で大きく跳ねないこと
    @Test func tableIsSmooth() {
        for s in Films.all {
            let t = FilmMath(s, print: Films.print(s.print)).table(33)
            #expect(t.count == 33 * 33 * 33 && t.allSatisfy { $0.min() >= 0 && $0.max() <= 1 })
            var worst: Float = 0
            for i in 0..<t.count where i % 33 < 32 { let d = t[i + 1] - t[i]; worst = max(worst, d.max(), -d.min()) }
            #expect(worst < 0.2, "\(s.label) \(worst)")
        }
    }
    @Test func monochromeStaysNearlyNeutral() {
        for s in Films.all where s.isMono { let c = FilmMath(s, print: Films.print(s.print))(.init(0.9, 0.2, 0.1)); #expect(c.max() - c.min() < 0.05, "\(s.label) \(c)") }
    }
    @Test func idsAreUniqueAndPrintsExist() {
        #expect(Set(Films.all.map(\.id)).count == Films.all.count)
        for s in Films.all { #expect(Films.prints.contains { $0.id == s.print }) }
    }
    /// 保存して開き直せること、フィルムの項目がない昔のファイルも開けること
    @Test func filmIsSaved() throws {
        var p = Project(name: "フィルム"); p.insertInMain([Clip(content: .placeholder("空き"), start: 0, duration: 30)], at: 0)
        let old = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(old.mainTrack!.clips[0].film == nil)
        var look = FilmLook(Films.stock("super8")!); look.grain = 0.33
        p.applyFilm(look)
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).mainTrack!.clips[0].film == look)
        p.applyFilm(nil); #expect(p.mainTrack!.clips[0].film == nil)
    }
}
