import Foundation
import Testing
@testable import KomaCore

@Suite struct MotionGraphTests {
    @Test func bezierAndKeyConstraints() throws {
        let linear = BezierTiming(0, 0, 1, 1)
        for i in 0...100 {
            let x = Double(i) / 100
            #expect(abs(linear.value(x) - x) < 0.000001)
        }
        #expect(BezierTiming(0.1, 1.35, 0.65, 1.1).value(0.65) > 1)
        var c = Scene3D(Model3D(.knot)).clip(start: 0, duration: 100)
        c.setKeyframe(.orbit, at: 50, value: 180)
        c.moveKey(.orbit, from: 50, to: 110, value: 140)
        #expect(c.keyframes["orbit"]?.map(\.time) == [0, 98, 99])
        c.moveKey(.orbit, from: 98, to: -4, value: 40)
        #expect(c.keyframes["orbit"]?.map(\.time) == [0, 1, 99])
        #expect(c.value(.orbit, atLocal: 1) == 40)
        c.setBase(.blur, 0.15)
        #expect(c.value(.blur, atLocal: 50) == 0.15)
        c.setBase(.tilt, 17)
        #expect(c.scene?.pitch == 17)
    }

    @Test func repeatedSplitKeepsTimingAndPhase() throws {
        for shape in Easing.allCases.map(Optional.some) + [nil] {
            var p = Project(name: "split")
            var c = GraphicSpec(.orbit).clip(start: 0, duration: 121, fps: p.fps)
            c.setKeyframe(.draw, at: 0, value: 0.1)
            c.setKeyframe(.draw, at: 100, value: 0.8, easing: shape ?? .easeInOut)
            if shape == nil { c.keyframes["draw"]?[1].bezier = BezierTiming(0.51, -0.22, 0.6, 1.43) }
            c.setKeyframe(.draw, at: 120, value: 0.5)
            p.tracks[0].clips = [c]
            for cut in [36, 100, 17, 49, 90, 103] {
                let id = try #require(p.tracks[0].clip(at: cut)?.id)
                let result = p.split(id, at: cut)
                #expect(result != nil)
            }
            p = try ProjectFile.decode(ProjectFile.encode(p))
            for f in 0...120 {
                let item = try #require(p.tracks[0].clip(at: f))
                let local = Double(f-item.start)
                #expect(abs(item.value(.draw, atLocal: local) - c.value(.draw, atLocal: Double(f))) < 0.00001)
                #expect(abs(item.designTime(local, fps: p.fps) - c.designTime(Double(f), fps: p.fps)) < 1e-9)
            }
        }
    }
}
