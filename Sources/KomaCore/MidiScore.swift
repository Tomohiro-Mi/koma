import Foundation

/// SMF の四分音符あたりの tick 数を保ったまま編集する。画面のグリッドは別に選べる。
public struct MidiScore: Codable, Equatable, Sendable {
    public struct Note:Codable,Equatable,Identifiable,Sendable {
        public var id = UUID()
        public var tick:Int, length:Int, key:Int, velocity:Int
        public init(tick:Int,length:Int,key:Int,velocity:Int = 92) {
            self.tick = tick; self.length = length; self.key = key; self.velocity = velocity
        }
        public var end:Int { tick+length }
    }
    public struct Control:Codable,Equatable,Sendable {
        /// 0…127 = CC、128 = ピッチベンド（中央8192）、129 = プログラム変更。
        public var tick:Int, number:Int, value:Int
        public init(_ tick:Int,_ number:Int,_ value:Int) { self.tick=tick;self.number=number;self.value=value }
    }
    public struct Part:Codable,Equatable,Identifiable,Sendable {
        public var id = UUID()
        public var name:String
        public var channel:Int
        public var program:Int
        public var instrument:BeatPattern.Sound?
        public var muted = false, solo = false
        public var level = 1.0, pan = 0.0
        public var notes = [Note]()
        public var controls = [Control]()
        public init(name:String = "ピアノ",channel:Int = 0,program:Int = 0) {
            self.name = name; self.channel = channel; self.program = program
        }
        public var isKit:Bool { channel == 9 && instrument == nil }
        public func sound(_ key:Int,program change:Int? = nil) -> BeatPattern.Sound {
            if let instrument { return instrument }
            if isKit {
                switch key {
                case 35,36: return .kick
                case 37,38,40: return .snare
                case 39: return .clap
                case 46,49,51,52,55,57,59: return .openHat
                default: return .hat
                }
            }
            switch change ?? program {
            case 4...7,16...23: return .keys
            case 8...11,14,15: return .bell
            case 12,13: return .marimba
            case 24...31,104...111: return .pluck
            case 32...39: return .bass
            case 40...103: return .synth
            default: return .piano
            }
        }
        public var label:String { isKit ? "ドラム" : sound(60).label }
        public mutating func quantize(_ ids:Set<UUID> = [],step:Int,strength:Double = 1,swing:Double = 0) {
            let size = max(1,min(262144,step))
            let pull = strength.clamped(to:0...1)
            for i in notes.indices where ids.isEmpty || ids.contains(notes[i].id) {
                let tick = notes[i].tick
                let rounded = Int((Double(tick)/Double(size)).rounded())
                let swingTick = rounded % 2 == 1 ? Int(Double(size)*swing.clamped(to:-0.49...0.49)) : 0
                notes[i].tick = (tick+Int((Double(rounded*size+swingTick-tick)*pull).rounded())).clamped(to:0...(MidiScore.maxTick-notes[i].length))
            }
        }
        public mutating func move(_ ids:Set<UUID>,ticks:Int,keys:Int) {
            for i in notes.indices where ids.contains(notes[i].id) {
                notes[i].tick = (notes[i].tick+ticks.clamped(to:-MidiScore.maxTick...MidiScore.maxTick)).clamped(to:0...(MidiScore.maxTick-notes[i].length))
                notes[i].key = (notes[i].key+keys.clamped(to:-127...127)).clamped(to:0...127)
            }
        }
        public mutating func upsert(_ control:Control) {
            controls.removeAll { $0.number == control.number && $0.tick == control.tick }
            controls.append(control);controls.sort { $0.tick < $1.tick }
        }
    }
    public struct Tempo:Codable,Equatable,Identifiable,Sendable {
        public var id:Int { tick }
        public var tick:Int, microseconds:Int
        public var bpm:Double { 60_000_000/Double(max(1,microseconds)) }
        public init(_ tick:Int,_ bpm:Double) {
            self.tick = tick; microseconds = Int((60_000_000/(bpm.isFinite ? bpm.clamped(to:4...999) : 120)).rounded())
        }
    }
    public struct Meter:Codable,Equatable,Identifiable,Sendable {
        public var id:Int { tick }
        public var tick:Int, numerator:Int, denominator:Int
        public init(_ tick:Int,_ n:Int,_ d:Int) { self.tick=tick;numerator=n;denominator=d }
    }
    public struct Label:Codable,Equatable,Sendable {
        public var tick:Int,name:String
        public init(_ tick:Int,_ name:String) { self.tick=tick;self.name=name }
    }
    public static let maxTick = 0x0fff_ffff
    public var name = "MIDI"
    public var division = 480
    public var length = 0
    public var tempos = [Tempo(0,120)]
    public var meters = [Meter(0,4,4)]
    public var parts = [Part()]
    public var markers = [Label]()
    public init() {}
    public var extent:Int {
        parts.reduce(length) { max($0,$1.notes.map(\.end).max() ?? 0,$1.controls.map(\.tick).max() ?? 0) }
    }
    public var count:Int { parts.reduce(0) { $0+$1.notes.count } }
    public var clock:MidiClock { .init(division:division,tempos:tempos) }
    public var duration:Double { clock.time(extent) }
    public var audible:[Part] {
        let solo = parts.contains(where:\.solo)
        return parts.filter { !$0.muted && (!solo || $0.solo) && $0.level > 0 && !$0.notes.isEmpty }
    }
    public mutating func tempo(tick:Int,bpm:Double) {
        tempos.removeAll { $0.tick == tick };tempos.append(.init(tick,bpm));tempos.sort { $0.tick < $1.tick }
    }
    public mutating func meter(tick:Int,numerator:Int,denominator:Int) {
        meters.removeAll { $0.tick == tick };meters.append(.init(tick,numerator,denominator));meters.sort { $0.tick < $1.tick }
    }
    public mutating func fit(to seconds:Double) throws {
        guard seconds > 0,seconds.isFinite,duration > 0 else { throw StudioError("音と合わせる区間が必要です。") }
        let k = seconds/duration
        var result = tempos
        for i in tempos.indices {
            let v = Double(tempos[i].microseconds)*k
            guard v >= 60060 && v <= 15000000 else { throw StudioError("区間の長さを調整してください。テンポが 4〜999 BPM を超えます。") }
            result[i].microseconds = Int(v.rounded())
        }
        tempos = result
    }
    public func validate() throws {
        let fail = StudioError("MIDI の時刻、音符、チャンネル、またはデータ量が対応範囲を超えています。")
        let range = 0...Self.maxTick
        guard (1...32767).contains(division),range.contains(length),(1...256).contains(parts.count),name.utf8.count <= 4096,
              tempos.first?.tick == 0,meters.first?.tick == 0,tempos.count <= 65536,meters.count <= 65536,
              tempos.allSatisfy({ range.contains($0.tick) && (1...0xffffff).contains($0.microseconds) }),
              zip(tempos,tempos.dropFirst()).allSatisfy({ $0.tick < $1.tick }),
              meters.allSatisfy({ range.contains($0.tick) && (1...255).contains($0.numerator) && [1,2,4,8,16,32,64,128].contains($0.denominator) }),
              zip(meters,meters.dropFirst()).allSatisfy({ $0.tick < $1.tick }),Set(parts.map(\.id)).count == parts.count,
              markers.count <= 65536,markers.allSatisfy({ range.contains($0.tick) && $0.name.utf8.count <= 4096 }),
              count <= 100000,parts.reduce(0,{ $0+$1.controls.count }) <= 300000 else { throw fail }
        for t in parts {
            guard t.name.utf8.count <= 4096,(0...15).contains(t.channel),(0...127).contains(t.program),(0...2).contains(t.level),(-1...1).contains(t.pan),
                  Set(t.notes.map(\.id)).count == t.notes.count else { throw fail }
            for n in t.notes {
                guard range.contains(n.tick), (1...Self.maxTick).contains(n.length),range.contains(n.end),
                      (0...127).contains(n.key),(1...127).contains(n.velocity) else { throw fail }
            }
            for c in t.controls {
                guard range.contains(c.tick),(0...129).contains(c.number),(0...(c.number == 128 ? 16383 : 127)).contains(c.value) else { throw fail }
            }
        }
        guard duration <= 86400 else { throw fail }
    }
}

public struct MidiClock:Sendable {
    private struct Section:Sendable { var tick:Int, start:Double, step:Double }
    private let sections:[Section]
    init(division:Int,tempos:[MidiScore.Tempo]) {
        var list = [Section]()
        for t in tempos {
            let a = list.last.map { $0.start + (Double(t.tick)-Double($0.tick))*$0.step } ?? 0
            let dt = Double(max(1,t.microseconds))/(Double(max(1,division))*1_000_000)
            list.append(Section(tick:t.tick,start:a,step:dt))
        }
        sections = list.isEmpty ? [Section(tick:0,start:0,step:1.0/960)] : list
    }
    private func nearest(_ before:(Section)->Bool) -> Section {
        var lo = 0,hi = sections.count
        while hi-lo > 1 { let m = (lo+hi)/2; if before(sections[m]) { lo=m } else { hi=m } }
        return sections[lo]
    }
    public func time(_ tick:Int) -> Double {
        let s = nearest { $0.tick <= tick }
        return s.start+(Double(tick)-Double(s.tick))*s.step
    }
    public func tick(_ seconds:Double) -> Int {
        guard seconds.isFinite else { return 0 }
        let s = nearest { $0.start <= seconds }
        return Int((Double(s.tick)+(seconds-s.start)/s.step).rounded().clamped(to:0...Double(MidiScore.maxTick)))
    }
}

