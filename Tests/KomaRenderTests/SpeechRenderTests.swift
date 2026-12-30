import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(3))) struct SpeechRenderTests {
    @Test func assignsDifferentSpectra() {
        let v = [[0.0,1],[1,0],[0.97,0.02],[0.1,0.9]]
        #expect(SpeechGroups.cluster(v,count:2) == [0,1,1,0])
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["KOMA_LOCAL_VOICES"] == "1"))
    @MainActor func createsLocalPCMAndDialogueTrack() async throws {
        let folder = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let available = SpokenTrack.voices
        let japanese = try #require(SpokenTrack.defaultVoice(for:"ja-JP"))
        let english = try #require(SpokenTrack.defaultVoice(for:"en-US"))
        print("Koma: voices",available.count)
        let rows = [Dialogue(text:"最初の映像が始まります。",speaker:"A",range:0..<60),
                    Dialogue(text:"Here comes the next shot.",speaker:"B",range:84..<125)]
        let results = try await SpokenTrack.render(rows,voice:japanese,overrides:["B":english],to:folder)
        #expect(results.count == 2)
        var p = TimelineTests.project([])
        let over = SpokenTrack.place(results,in:&p)
        let lines = p.audioTracks.flatMap(\.clips)
        print("Koma: voice lengths",results.map { $0.item.duration }, "speed",lines.map(\.speed),"overruns",over)
        #expect(lines.map(\.start) == [0,84] && lines.allSatisfy { $0.audio.role == .voice })
        let audio = try await Exporter.mixdown(p)
        #expect(audio.map(abs).max() ?? 0 > 0.05)
        if let m = results.first?.item {
            let a = try #require(await AudioReader.samples(m,rate:12000))
            #expect(!a.isEmpty)
            let locale = Locale(identifier:"ja-JP")
            if await Transcriber.isReady(locale) {
                let times = try await Transcriber.transcribe(m,locale:locale,wordTimes:true) { _ in }
                print("Koma: recognized word times",times.count,times.map(\.text).joined())
                #expect(times.count >= 2)
            } else { print("Koma: local recognition not installed") }
        }
    }
}
