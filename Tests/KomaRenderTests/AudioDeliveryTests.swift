import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized, .timeLimit(.minutes(2))) struct AudioDeliveryTests {
    private func wave(_ file: URL, _ expected: Int) throws -> [Float] {
        let f = try AVAudioFile(forReading: file, commonFormat: .pcmFormatFloat32, interleaved: true)
        #expect(f.fileFormat.channelCount == 2 && f.fileFormat.sampleRate == 48000)
        #expect(f.fileFormat.streamDescription.pointee.mBitsPerChannel == 32)
        #expect(f.length == expected)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)))
        try f.read(into: buffer)
        return Array(UnsafeBufferPointer(start: try #require(buffer.floatChannelData?[0]), count: Int(buffer.frameLength)*2))
    }

    @Test func stemsAlignAndSum() async throws {
        let p = try await MixerTests().session("delivery")
        let folder = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = try await AudioDelivery.stems(p, to: folder, range: 15..<75)
        #expect(Set(list.map(\.lastPathComponent)) == ["music.wav", "voice.wav"])
        let v = try wave(folder.appendingPathComponent("voice.wav"), 96000)
        let m = try wave(folder.appendingPathComponent("music.wav"), 96000)
        #expect(TimelineTests.level(v, 1200, 0.1, 0.4) < 0.001)
        #expect(TimelineTests.level(v, 1200, 0.6, 1.4) > 0.23)
        #expect(TimelineTests.level(v, 1200, 1.6, 1.9) < 0.001)
        #expect(abs(TimelineTests.level(m, 400, 0.6, 1.4) - 0.07) < 0.01)
        let combined = try await Exporter.mixdown(p)
        let diff = zip(zip(v,m), combined.dropFirst(48000)).map { abs($0.0.0 + $0.0.1 - $0.1) }
        #expect(diff.reduce(0, +) / Float(diff.count) < 0.002)
        await #expect(throws: (any Error).self) { try await AudioDelivery.stems(p, to: folder) }
        #expect(try wave(folder.appendingPathComponent("voice.wav"), 96000) == v)
    }
    @Test func meteringAndSilentTail() async throws {
        var p = try await MixerTests().session("delivery")
        p.mix[.voice].solo = true
        p.mix[.voice].balance = -1
        let stats = try await AudioDelivery.measure(p, range: 0..<90)
        #expect(stats.frames == 144000)
        #expect((stats.lufs ?? -70) > -25)
        #expect(abs((stats.leftPeak ?? 0)+12.04) < 0.8)
        #expect((stats.rightPeak ?? -120) < -80)
        let tail = try await AudioDelivery.measure(p, range: 70..<90)
        #expect(tail.lufs == nil && tail.frames == 32000)
        let short = try await AudioDelivery.measure(p, range: 33..<35)
        #expect(short.lufs == nil && short.leftPeak != nil)
    }
}
