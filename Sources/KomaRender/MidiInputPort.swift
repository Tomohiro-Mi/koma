import AVFoundation
import CoreMIDI
import Foundation
import KomaCore

public struct LiveMidiPacket:Sendable,Equatable {
    public enum Action:Equatable,Sendable {
        case down(Int,Int), up(Int), control(Int,Int)
    }
    public let time:Double
    public let channel:Int
    public let action:Action
    public init(time:Double,channel:Int,action:Action) {
        self.time = time;self.channel = channel;self.action = action
    }
}

/// MIDI 入力はユーザーが選んだ 1 ポートのみ。出力ポートや仮想ケーブルは作らない。
public final class MidiInputPort {
    public struct Input:Identifiable,Hashable,Sendable {
        public var id:UInt32
        public var name:String
    }
    private var client:MIDIClientRef = 0
    private var port:MIDIPortRef = 0
    private var source:MIDIEndpointRef = 0
    private final class Sink: @unchecked Sendable {
        let onPacket:@Sendable (LiveMidiPacket)->Void
        init(_ handler:@escaping @Sendable (LiveMidiPacket)->Void) { onPacket = handler }
    }
    public init() {}
    deinit { close() }
    public func close() {
        if port != 0 {
            if source != 0 { MIDIPortDisconnectSource(port,source) }
            MIDIPortDispose(port)
        }
        if client != 0 { MIDIClientDispose(client) }
        source = 0;port = 0;client = 0
    }
    public static func sources() -> [Input] {
        var result = [Input]()
        for i in 0..<MIDIGetNumberOfSources() {
            let s = MIDIGetSource(i)
            guard s != 0 else { continue }
            var label:Unmanaged<CFString>?
            let ok = MIDIObjectGetStringProperty(s,kMIDIPropertyDisplayName,&label) == noErr
            let title = ok ? label.map { $0.takeRetainedValue() as String } : nil
            result.append(.init(id:s,name:title ?? "MIDI \(i+1)"))
        }
        return result
    }
    private static func decode(_ list:UnsafePointer<MIDIEventList>,_ sink:Sink) {
        MIDIEventListForEachEvent(list,{ context,timestamp,message in
            guard let context,message.type.rawValue == 2 else { return }
            let v = message.channelVoice1
            let action:LiveMidiPacket.Action
            switch v.status.rawValue {
            case 8: action = .up(Int(v.note.number))
            case 9: action = v.note.velocity > 0 ? .down(Int(v.note.number),Int(v.note.velocity)) : .up(Int(v.note.number))
            case 11: action = .control(Int(v.controlChange.index),Int(v.controlChange.data))
            case 14: action = .control(128,Int(v.pitchBend))
            default: return
            }
            let now = timestamp == 0 ? ProcessInfo.processInfo.systemUptime : AVAudioTime.seconds(forHostTime:timestamp)
            Unmanaged<Sink>.fromOpaque(context).takeUnretainedValue().onPacket(.init(time:now,channel:Int(v.channel),action:action))
        },Unmanaged.passUnretained(sink).toOpaque())
    }
    internal static func decodePackets(_ list:UnsafePointer<MIDIEventList>,receive:@escaping @Sendable (LiveMidiPacket)->Void) {
        decode(list,Sink(receive))
    }
    public func open(_ id:UInt32,receive:@escaping @Sendable (LiveMidiPacket)->Void) throws {
        close()
        guard Self.sources().contains(where:{ $0.id == id }) else { throw StudioError("MIDI 入力が見つかりません。接続を確認して再取得してください。") }
        let sink = Sink(receive)
        guard MIDIClientCreateWithBlock("Koma" as CFString,&client,nil) == noErr,
              MIDIInputPortCreateWithProtocol(client,"演奏を記録" as CFString,._1_0,&port,{ list,_ in Self.decode(list,sink) }) == noErr,
              MIDIPortConnectSource(port,id,nil) == noErr else { close(); throw StudioError("MIDI 入力を開始できません。") }
        source = id
    }
}

public struct MidiTake: Sendable {
    private struct Down:Sendable { let at:Int, key:Int, velocity:Int }
    private var pending = [Int:Down]()
    private let clock:MidiClock, start:Double, origin:Int
    public private(set) var notes = [MidiScore.Note]()
    public private(set) var controls = [MidiScore.Control]()
    public init(score:MidiScore,at tick:Int,start:Double) {
        clock = score.clock; origin = tick;self.start = start
    }
    public func tick(at time:Double) -> Int {
        min(MidiScore.maxTick-2,max(origin,clock.tick(clock.time(origin)+max(0,time-start))))
    }
    public mutating func accept(_ packet:LiveMidiPacket) {
        guard packet.time.isFinite,packet.time >= start,notes.count < 100_000,controls.count < 300_000,
              (0...15).contains(packet.channel) else { return }
        let t = tick(at:packet.time)
        switch packet.action {
        case let .down(key,v):
            guard (0...127).contains(key), (1...127).contains(v) else { return }
            let code = 128*packet.channel+key
            end(code,at:t)
            pending[code] = Down(at:t,key:key,velocity:v)
        case let .up(key):
            guard (0...127).contains(key) else { return }
            end(128*packet.channel+key,at:t)
        case let .control(n,v):
            guard (0...128).contains(n),(0...(n == 128 ? 16383 : 127)).contains(v) else { return }
            controls.append(.init(t,n,v))
        }
    }
    private mutating func end(_ key:Int,at tick:Int) {
        guard let old = pending.removeValue(forKey:key) else { return }
        notes.append(.init(tick:old.at,length:max(1,tick-old.at),key:old.key,velocity:old.velocity))
    }
    public mutating func finish(at time:Double) {
        let t = tick(at:time)
        for key in Array(pending.keys) { end(key,at:t) }
        notes.sort { $0.tick < $1.tick }
    }
}

