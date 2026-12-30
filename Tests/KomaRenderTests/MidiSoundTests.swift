import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct MidiSoundTests {
    @Test func pitchedSampleArticulationAndTrim() async throws {
        var score = MidiScore()
        score.length = 1920
        score.parts[0].notes = [.init(tick:240,length:960,key:69,velocity:115)]
        score.parts[0].controls = [.init(720,10,127),.init(960,128,16383)]
        score.markers = [.init(480,"確認")]
        var p = Project(name:"MIDI")
        let id = try p.installScore(score,at:0,markers:true)
        let item = try #require(p.media.first)
        #expect(item.duration == 2 && BuiltInAudio.score(in:item.path) == score)
        let reloaded = try ProjectFile.decode(ProjectFile.encode(p))
        let s = try await Exporter.mixdown(reloaded)
        let start = TimelineTests.level(s,440,0.35,0.66)
        #expect(start > 0.08)
        #expect(TimelineTests.level(s,440,0.78,0.96) < 0.003)
        let right = Array(s.dropFirst())
        #expect(TimelineTests.level(right,440,0.78,0.96) > 0.06)
        #expect(TimelineTests.level(right,493.88,1.04,1.23) > 0.06)
        #expect(p.markers.filter { $0.kind == .beat }.count == 4 && p.markers.contains { $0.name == "確認" })
        score.name = "調整済み"
        p.update(id) { $0.sourceStart = 0.5; $0.duration = 15 }
        let revised = try p.installScore(score,at:30,replacing:id)
        #expect(revised == id && p.clip(id)?.sourceStart == 0.5 && p.clip(id)?.duration == 15 && p.media.count == 1)
        #expect(BuiltInAudio.score(in:p.media[0].path)?.name == score.name)
    }
}

