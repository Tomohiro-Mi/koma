import AVFoundation
import CoreMIDI
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct LiveMidiTests {
    final class Capture:@unchecked Sendable {
        var events = [LiveMidiPacket]()
    }
    @Test func unpackAndMeasure() throws {
        var list = MIDIEventList()
        // メモリ上の UMP のみ。実機や仮想ポートへの送信は行わない。
        let words:[UInt32] = [0x20934560,0x20b3407f,0x20e30040,0x20834500]
        let first = MIDIEventListInit(&list,._1_0)
        _ = MIDIEventListAdd(&list,MemoryLayout<MIDIEventList>.size,first,AVAudioTime.hostTime(forSeconds:1),words.count,words)
        #expect(list.numPackets == 1)
        let recorder = Capture()
        MidiInputPort.decodePackets(&list) { recorder.events.append($0) }
        #expect(recorder.events.map(\.action) == [.down(69,96),.control(64,127),.control(128,8192),.up(69)])
        #expect(recorder.events.allSatisfy { $0.channel == 3 && abs($0.time-1)<0.001 })
        var score = MidiScore()
        score.tempo(tick:480,bpm:60)
        var t = MidiTake(score:score,at:240,start:0.5)
        t.accept(.init(time:0.75,channel:0,action:.down(69,72)))
        t.accept(.init(time:1.00,channel:0,action:.control(1,99)))
        t.finish(at:1.25)
        #expect(t.notes.first?.tick == 480 && t.notes.first?.length == 240)
        #expect(t.controls == [.init(600,1,99)])
    }
}

