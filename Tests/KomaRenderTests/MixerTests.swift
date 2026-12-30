import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized, .timeLimit(.minutes(2))) struct MixerTests {
    func session(_ kind: String = "channels") async throws -> Project {
        let a = try await TimelineTests.source("mix-voice-" + kind, seconds: 2, tone: 1200)
        let b = try await TimelineTests.source("mix-bed-" + kind, seconds: 3, tone: 400)
        var p = TimelineTests.project([a, b])
        var voice = Clip(content: .media(a.id), start: 30, duration: 30)
        voice.audio.role = .voice; voice.audio.ducksMusic = true
        var bed = Clip(content: .media(b.id), start: 0, duration: 90)
        bed.audio.role = .music; p.tracks[2].clips = [voice]; p.tracks[3].clips = [bed]
        return p
    }

    @Test func soloMuteAndDuck() async throws {
        var p = try await session()
        p.mix[.voice].decibels = -6.0206
        p.mix.duckAmount = 0.50; p.mix.attack = 0.5; p.mix.release = 0.4
        let copy = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(copy.mixer == p.mixer)
        let s = try await Exporter.mixdown(copy)
        #expect(abs(TimelineTests.level(s, 1200, 1.2, 1.8) - 0.125) < 0.02)
        #expect(abs(TimelineTests.level(s, 400, 1.2, 1.8) - 0.125) < 0.02)
        #expect(abs(TimelineTests.level(s, 400, 0.70, 0.80) - 0.1875) < 0.02)
        #expect(abs(TimelineTests.level(s, 400, 2.15, 2.25) - 0.1875) < 0.02)
        p.mix[.music].solo = true
        #expect(CompositionBuilder.sameMix(p, copy) == false)
        #expect(CompositionBuilder.structure(p) == CompositionBuilder.structure(copy))
        #expect(p.soundingRoles == [.music])
        let solo = try await Exporter.mixdown(p)
        #expect(TimelineTests.level(solo, 1200, 1.2, 1.8) < 0.002)
        #expect(abs(TimelineTests.level(solo, 400, 1.2, 1.8) - 0.25) < 0.02)
        p.mix[.music].mute = true
        #expect(p.soundingRoles.isEmpty)
        let muted = try await Exporter.mixdown(p)
        #expect(muted.map(abs).max() ?? 0 < 0.001)
    }

    @Test func processingReachesMixedSamples() async throws {
        var p = try await session()
        p.mix[.voice].solo = true
        p.mix[.voice].middle = -12
        let cut = try await Exporter.mixdown(p)
        let tone = TimelineTests.level(cut, 1200, 1.25, 1.75)
        #expect(abs(tone - 0.063) < 0.015, "EQ \(tone)")
        p.mix[.voice].middle = 0; p.mix[.voice].balance = -1
        let l = try await Exporter.mixdown(p)
        #expect(TimelineTests.level(l, 1200, 1.2, 1.8) > 0.20)
        let r = stride(from: 48000*2+1, to: min(l.count, 48000*4), by: 2).map { abs(l[$0]) }.max() ?? 0
        #expect(r < 0.002, "balance \(r)")
        p.mix[.voice].balance = 0; p.mix[.voice].ratio = 6; p.mix[.voice].threshold = -30
        let c = try await Exporter.mixdown(p)
        let compressed = TimelineTests.level(c, 1200, 1.3, 1.8)
        #expect(compressed > 0.01 && compressed < 0.085, "compressor \(compressed)")
        p.mix[.voice].bypass = true
        let bypass = try await Exporter.mixdown(p)
        #expect(abs(TimelineTests.level(bypass, 1200, 1.2, 1.8) - 0.25) < 0.02)
    }
}
