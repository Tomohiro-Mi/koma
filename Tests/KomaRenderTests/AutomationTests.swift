import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized, .timeLimit(.minutes(2))) struct AutomationTests {
    @Test func longAutomationUsesTimelineTime() async throws {
        let source = try await TimelineTests.source("automation", seconds: 1, tone: 1200)
        var p = TimelineTests.project([source])
        for i in 0..<24 {
            var c = Clip(content: .media(source.id), start: 6 + i*15, duration: 12)
            c.sourceStart = 0.2; c.audio.role = .music; c.audio.volume = [0.2, 0.75, 0, 1.2][i%4]
            p.tracks[2].clips.append(c)
        }
        await CompositionBuilder.prepare(p)
        let built = CompositionBuilder.build(p)
        #expect(built.audioMix?.inputParameters.count == 1)
        #expect(built.audioMix?.inputParameters.first?.audioTapProcessor != nil)
        let mix = try await Exporter.mixdown(p)
        for (i, c) in p.tracks[2].clips.enumerated() {
            let t = p.seconds(c.start)
            let amplitude = TimelineTests.level(mix, 1200, t+0.08, t+0.32)
            #expect(abs(amplitude - 0.25*c.audio.volume) < 0.018, "clip \(i) amp \(amplitude)")
        }
        p.mix[.music].middle = -6.02; p.mix[.music].balance = 1
        let measured = try await AudioDelivery.measure(p, range: 188..<206)
        #expect(measured.leftPeak == nil || (measured.leftPeak ?? 0) < -90)
        #expect(abs((measured.rightPeak ?? -99) - (-20.56)) < 0.9, "peak \(String(describing: measured.rightPeak))")
        let quiet = try await AudioDelivery.measure(p, range: 217..<226)
        #expect((quiet.rightPeak ?? -120) < -75)
    }
    @Test func rampInterpolationAcrossSilenceAndSeek() {
        let a = UUID(), b = UUID()
        var e = GainEnvelope([.init(clip: a, time: 0, gain: 0), .init(clip: a, time: 1, gain: 2),
                              .init(clip: b, time: 3, gain: 0.6), .init(clip: b, time: 4, gain: 0)])
        e.seek(3.5)
        let high = e.value(3.5)
        #expect(abs(high - 0.3) < 0.0001)
        e.seek(0.5)
        let first = e.value(0.5), between = e.value(2), next = e.value(3), last = e.value(4)
        #expect(first == 1 && between == 0 && next == 0.6 && last == 0)
    }
}
