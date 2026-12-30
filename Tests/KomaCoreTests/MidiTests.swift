import Foundation
import Testing
@testable import KomaCore

@Suite(.serialized) struct MidiTests {
    @Test func tempoAndControllers() throws {
        var score = MidiScore()
        score.name = "標本";score.division = 960
        score.tempo(tick:960,bpm:60);score.meter(tick:960,numerator:3,denominator:4)
        score.length = 2880
        score.parts[0].notes = [.init(tick:480,length:1440,key:69,velocity:77)]
        score.parts[0].controls = [.init(0,64,127),.init(540,128,11142),.init(2130,64,0),.init(2300,129,18)]
        score.markers = [.init(1440,"位置")]
        let restored = try MidiScore.read(score.standardMidi()).score
        #expect(restored.division == 960 && restored.name == "標本" && restored.tempos == score.tempos && restored.meters == score.meters)
        #expect(restored.markers == score.markers && restored.parts[0].controls == score.parts[0].controls)
        #expect(restored.parts[0].notes.map(\.end) == [1920])
        #expect(abs(restored.duration-2.5) < 0.00001)
        for t in [0,1,479,960,999,2112,2880] { #expect(restored.clock.tick(restored.clock.time(t)) == t) }
        try score.fit(to:5)
        #expect(abs(score.duration-5)<0.0001 && score.tempos.count == 2)
        score.parts[0].quantize(step:960,strength:1,swing:0.25)
        #expect(score.parts[0].notes.first?.tick == 1200)
    }
    @Test func runningStatusAndMalformedInput() throws {
        let payload:[UInt8] = [0,0x90,69,93,0x83,96,69,0,0,0xff,47,0]
        let header:[UInt8] = Array("MThd".utf8)+[0,0,0,6,0,0,0,1,1,224]
        let file = Data(header+Array("MTrk".utf8)+[0,0,0,UInt8(payload.count)]+payload)
        #expect(try MidiScore.read(file).score.parts.first?.notes.first?.length == 480)
        for n in 0..<file.count { #expect(throws:StudioError.self) { _ = try MidiScore.read(Data(file.prefix(n))) } }
        var bad = file
        for i in 22...25 { bad[i] = 0xff }
        #expect(throws:StudioError.self) { _ = try MidiScore.read(bad) }
        #expect(throws:StudioError.self) { var corrupt = MidiScore(); corrupt.parts[0].notes = [.init(tick:Int.max,length:Int.max,key:0)];try corrupt.validate() }
    }
}

