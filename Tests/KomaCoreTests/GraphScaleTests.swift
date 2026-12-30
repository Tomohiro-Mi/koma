import Testing
@testable import KomaCore

@Suite struct GraphScaleTests {
    @Test func valuesStayAccurateAtEveryCutAndInBetween() {
        let keys = (0..<1500).map { Keyframe(time: $0*4, value: Double($0), easing: .linear) }
        for i in -2...6002 {
            let result = KeyframeMath.value(keys, at: Double(i))
            #expect(result == (Double(i) / 4).clamped(to: 0...1499))
        }
    }

    @Test func scaleUsesOnlyTheVisiblePartOfATrimmedClip() {
        let keys = [Keyframe(time: 0, value: -16, easing: .linear),
                    Keyframe(time: 80, value: 32, easing: .linear),
                    Keyframe(time: 160, value: 700, easing: .linear)]
        let limits = -720.0...720
        #expect(KeyframeMath.plotRange([], through: 20, limits: limits) == limits)
        let trim = KeyframeMath.plotRange(keys, through: 40, limits: limits)
        #expect(trim.contains(-16) && trim.contains(8) && !trim.contains(32))
        let all = KeyframeMath.plotRange(keys, through: 200, limits: limits)
        #expect(all.upperBound == 720 && all.contains(-16))
        #expect(KeyframeMath.plotRange(keys, through: 0, limits: limits) == limits)
    }
}
