import Foundation

private struct MidiInput {
    let data:[UInt8]
    var position = 0
    var end:Int
    init(_ data:Data) { self.data = Array(data);end = data.count }
    var error:StudioError { StudioError("MIDI の \(position) バイト目付近を読み取れません。") }
    mutating func byte() throws -> Int {
        guard position < end else { throw error }
        defer { position += 1 }
        return Int(data[position])
    }
    mutating func seven() throws -> Int { let x = try byte(); guard x < 128 else { throw error };return x }
    mutating func number(_ n:Int) throws -> Int {
        var x = 0
        for _ in 0..<n { x = try (x << 8) | byte() }
        return x
    }
    mutating func variable() throws -> Int {
        var x = 0
        for _ in 0..<4 {
            let b = try byte()
            x = (x << 7) | (b & 127)
            if b < 128 { return x }
        }
        throw error
    }
    mutating func jump(_ n:Int) throws {
        guard n >= 0,position+n <= end else { throw error }
        position += n
    }
    func title(_ n:Int) -> String {
        let d = Data(data[position..<(position+min(n,1024))])
        return (String(data:d,encoding:.utf8) ?? String(data:d,encoding:.shiftJIS) ?? "").replacingOccurrences(of:"\0",with:"")
    }
}

public extension MidiScore {
    /// Format 0/1 に対応。同一トラック・チャンネル・高さの重なりは先に鳴った順に閉じる。
    static func read(_ data:Data) throws -> (score:MidiScore,notes:[String]) {
        guard data.count <= 64*1024*1024 else { throw StudioError("MIDI は 64 MB 以内にしてください。") }
        var b = MidiInput(data)
        guard try b.number(4) == 0x4d546864 else { throw StudioError("標準 MIDI ファイルを選んでください。") }
        let size = try b.number(4)
        guard size >= 6 else { throw b.error }
        let format = try b.number(2), count = try b.number(2), division = try b.number(2)
        guard (format == 0 && count == 1) || (format == 1 && (1...1024).contains(count)) else { throw StudioError("SMF 形式 0 または 1 を選んでください。") }
        guard (1...32767).contains(division) else { throw StudioError("SMPTE 分解能は未対応です。四分音符単位の MIDI に変換してください。") }
        try b.jump(size-6)
        var score = MidiScore(), tempos = [0:Tempo(0,120)], meters = [0:Meter(0,4,4)]
        var warnings = Set<String>()
        score.parts = []; score.division = division
        var total = 0
        for index in 0..<count {
            guard try b.number(4) == 0x4d54726b else { throw b.error }
            let length = try b.number(4)
            let stop = b.position+length
            guard stop <= b.data.count else { throw b.error }
            b.end = stop
            var name = "", tick = 0, run = 0
            var groups = [Int:Part]()
            var pending = [Int:ArraySlice<Note>]()
            while b.position < stop {
                total += 1
                guard total <= 750_000 else { throw StudioError("MIDI メッセージが多すぎます。") }
                tick += try b.variable()
                guard tick <= maxTick else { throw b.error }
                var status = try b.byte()
                if status < 128 {
                    guard run != 0 else { throw b.error }
                    b.position -= 1; status = run
                } else { run = status < 0xf0 ? status : 0 }
                if status == 0xff {
                    let type = try b.byte(), n = try b.variable()
                    let next = b.position+n
                    guard next <= stop else { throw b.error }
                    switch type {
                    case 0x03:
                        name = b.title(n)
                        if index == 0 && !name.isEmpty { score.name = name }
                    case 0x06,0x07: score.markers.append(.init(tick,b.title(n)))
                    case 0x51 where n == 3:
                        let micro = try b.number(3)
                        if micro > 0 { var t = Tempo(tick,120); t.microseconds = micro; tempos[tick] = t }
                    case 0x58 where n >= 2:
                        let num = try b.byte(),power = try b.byte()
                        guard power <= 7,num > 0 else { throw b.error }
                        meters[tick] = Meter(tick,num,1 << power)
                    case 0x2f: b.position = stop;continue
                    case 0x01,0x02,0x04,0x05,0x59: warnings.insert("文字メタデータと調号の一部は移りません。")
                    default: break
                    }
                    b.position = next;continue
                }
                if status == 0xf0 || status == 0xf7 {
                    let n = try b.variable();try b.jump(n)
                    warnings.insert("機器固有データは読み込まず、外部に送信しません。");continue
                }
                guard (0x80..<0xf0).contains(status) else { throw b.error }
                let kind = status >> 4,ch = status & 15
                let key = try b.seven(), value = (kind == 12 || kind == 13) ? 0 : try b.seven()
                let id = ch*128+key
                if groups[ch] == nil { groups[ch] = Part(name:"",channel:ch) }
                switch kind {
                case 9 where value > 0:
                    pending[id,default:[]].append(.init(tick:tick,length:1,key:key,velocity:value))
                case 8,9:
                    if var existing = pending[id]?.popFirst() {
                        existing.length = max(1,tick-existing.tick)
                        groups[ch]!.notes.append(existing)
                    }
                case 11: groups[ch]!.controls.append(.init(tick,key,value))
                case 12 where tick == 0: groups[ch]!.program = key
                case 12: groups[ch]!.controls.append(.init(tick,129,key))
                case 14: groups[ch]!.controls.append(.init(tick,128,(value << 7) | key))
                default: warnings.insert("アフタータッチは対象外です。")
                }
            }
            score.length = max(score.length,tick)
            for (id,list) in pending where !list.isEmpty {
                warnings.insert("終端のない音符はトラックの最後で閉じました。")
                for var note in list { note.length = max(1,tick-note.tick); groups[id/128]!.notes.append(note) }
            }
            for ch in groups.keys.sorted() {
                guard var part = groups[ch], !part.notes.isEmpty || !part.controls.isEmpty else { continue }
                part.name = name.isEmpty ? part.label+" \(ch+1)" : name+(groups.count > 1 ? " \(ch+1)" : "")
                part.notes.sort { $0.tick == $1.tick ? $0.key < $1.key : $0.tick < $1.tick }
                score.parts.append(part)
            }
            b.end = b.data.count; b.position = stop
        }
        score.tempos = tempos.values.sorted { $0.tick < $1.tick };score.meters = meters.values.sorted { $0.tick < $1.tick }
        guard score.count > 0 else { throw StudioError("演奏できる音符がありません。") }
        try score.validate()
        return (score,warnings.sorted())
    }

    /// シーケンサーの全パートを SMF 1 へ。ミュートやソロは試聴用なのでノート自体を消さない。
    func standardMidi() throws -> Data {
        try validate()
        struct Event {
            var tick:Int, order:Int, bytes:[UInt8]
            init(_ tick:Int,_ order:Int,_ bytes:[UInt8]) { self.tick=tick;self.order=order;self.bytes=bytes }
        }
        func bytes(_ v:Int,_ n:Int) -> [UInt8] {
            (0..<n).reversed().map { UInt8(truncatingIfNeeded:v >> ($0*8)) }
        }
        func vlq(_ v:Int) -> [UInt8] {
            var list = [UInt8(v & 127)], left = v >> 7
            while left > 0 { list.append(UInt8(left & 127) | 128); left >>= 7 }
            return list.reversed()
        }
        func label(_ t:Int,_ type:UInt8,_ name:String) -> Event {
            let data = Array(name.utf8)
            return Event(t,0,[255,type]+vlq(data.count)+data)
        }
        var result = Data("MThd".utf8)
        result += Data([0,0,0,6,0,1]+bytes(parts.count+1,2)+bytes(division,2))
        let length = extent
        func write(_ events:[Event]) {
            var track = Data(), last = 0
            for e in events.sorted(by:{ $0.tick == $1.tick ? $0.order < $1.order : $0.tick < $1.tick }) {
                track += Data(vlq(e.tick-last));track += Data(e.bytes);last = e.tick
            }
            track += Data(vlq(max(0,length-last))+[255,47,0])
            result += Data("MTrk".utf8);result += Data(bytes(track.count,4));result += track
        }
        var clock = [label(0,3,name)]
        for t in tempos { clock.append(Event(t.tick,1,[255,81,3]+bytes(t.microseconds,3))) }
        for m in meters { clock.append(Event(m.tick,1,[255,88,4,UInt8(m.numerator),UInt8(m.denominator.trailingZeroBitCount),24,8])) }
        for m in markers { clock.append(label(m.tick,6,m.name)) }
        write(clock)
        for part in parts {
            let ch = UInt8(part.channel)
            var events = [label(0,3,part.name),Event(0,1,[192|ch,UInt8(part.instrument?.program ?? part.program)])]
            for c in part.controls {
                let data:[UInt8]
                switch c.number {
                case 128: data = [224|ch,UInt8(c.value & 127),UInt8(c.value >> 7)]
                case 129: data = [192|ch,UInt8(c.value)]
                default: data = [176|ch,UInt8(c.number),UInt8(c.value)]
                }
                events.append(Event(c.tick,2,data))
            }
            for n in part.notes {
                let key = UInt8(part.instrument?.drum ?? n.key)
                events.append(Event(n.tick,4,[144|ch,key,UInt8(n.velocity)]))
                events.append(Event(n.end,3,[128|ch,key,0]))
            }
            write(events)
        }
        return result
    }
}

