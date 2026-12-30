import Foundation

/// 台詞を録り直す（アフレコ）ための一覧。区間ごとに何本でも録り、選んだものだけを置く。
public struct VoiceCue:Codable,Equatable,Sendable,Identifiable {
    public struct Take:Codable,Equatable,Sendable,Identifiable {
        public var id = UUID()
        public var media:UUID
        /// 録音の頭から、区間が始まるまでの秒数
        public var lag:Double
        public var note = ""
        public var rating = TakeRating.unrated
        public init(media:UUID,lag:Double) { self.media = media;self.lag = lag }
    }
    public var id = UUID()
    public var number:String
    public var character:String
    public var text:String
    public var start:Int
    public var duration:Int
    public var reason = ""
    public var takes = [Take]()
    public var chosen:UUID?
    /// 置いたクリップ。別のテイクに替えるときに入れ替える。
    public var placed:UUID?
    public init(number:String,character:String,text:String,range:Range<Int>) {
        self.number = number;self.character = character;self.text = text;start = range.lowerBound;duration = range.count
    }
    public var range:Range<Int> { start..<(start+max(1,duration)) }
    public var isValid:Bool { start >= 0 && duration > 0 && duration < Int(Int32.max)-start && takes.count <= 999 && takes.allSatisfy { $0.lag.isFinite && $0.lag >= 0 } }
}

public extension Project {
    static func voicePrefix(_ name:String) -> String {
        let latin = name.applyingTransform(.toLatin,reverse:false)?.applyingTransform(.stripDiacritics,reverse:false) ?? ""
        let s = latin.uppercased().filter { $0.isASCII && $0.isLetter }.prefix(3)
        return s.isEmpty ? "V" : String(s)
    }
    /// 役ごとに 101 から番号を付ける。間に足せるよう、並びではなく続き番号にする。
    func nextVoiceNumber(_ character:String) -> String {
        let prefix = Self.voicePrefix(character)
        let used = (voiceCues ?? []).compactMap { $0.number.hasPrefix(prefix) ? Int($0.number.dropFirst(prefix.count)) : nil }
        return prefix+String((used.max() ?? 100)+1)
    }
    @discardableResult mutating func addVoiceCue(_ range:Range<Int>,character:String,text:String) throws -> UUID {
        guard !range.isEmpty,range.lowerBound >= 0,range.upperBound <= max(duration,1) else { throw StudioError("作品の中の区間を指定してください。") }
        let cue = VoiceCue(number:nextVoiceNumber(character),character:character,text:text,range:range)
        voiceCues = ((voiceCues ?? [])+[cue]).sorted { ($0.start,$0.number) < ($1.start,$1.number) }
        return cue.id
    }
    /// 字幕から一覧を作る。すでに同じ区間があるものは足さない。
    @discardableResult mutating func voiceCuesFromCaptions(_ track:UUID) throws -> Int {
        var added = 0
        for d in dialogue(on:track) where !d.range.isEmpty && !(voiceCues ?? []).contains(where:{ $0.range.overlaps(d.range) && $0.text == d.text }) {
            try addVoiceCue(d.range.clamped(to:0..<max(1,duration)),character:d.speaker,text:d.text);added += 1
        }
        return added
    }
    /// 選んだテイクを区間に置く。前に置いたテイクがあれば入れ替える。
    mutating func placeVoiceTake(_ cue:UUID,_ take:UUID,replaceOriginal:Bool) throws {
        guard let i = voiceCues?.firstIndex(where:{ $0.id == cue }),let c = voiceCues?[i],let t = c.takes.first(where:{ $0.id == take }),
              let item = media(t.media) else { throw StudioError("録音したテイクが見つかりません。") }
        var p = self
        let old = c.placed.flatMap { id in p.clip(id) == nil ? nil : id }
        if let old { p.delete([old]) }
        let id = try p.punchIn(item,range:c.range,lag:t.lag,replaceVoice:replaceOriginal)
        p.update(id) { $0.name = "\(c.number) \(c.character)" }
        p.voiceCues?[i].chosen = take;p.voiceCues?[i].placed = id
        self = p
    }
    var voiceCueSheet:String {
        func q(_ s:String) -> String { "\""+s.replacingOccurrences(of:"\"",with:"\"\"")+"\"" }
        let base = settings.timecodeOffset ?? 0
        let rows = (voiceCues ?? []).map { c in
            [q(c.number),q(c.character),Timecode.smpte(c.start+base,fps:fps),Timecode.smpte(c.range.upperBound+base,fps:fps),q(c.text),q(c.reason),"\(c.takes.count)",
             c.chosen.flatMap { id in c.takes.firstIndex { $0.id == id } }.map { "\($0+1)" } ?? ""].joined(separator:",")
        }
        return "\u{FEFF}"+(["番号,役,IN,OUT,台詞,理由,テイク数,採用"]+rows).joined(separator:"\r\n")+"\r\n"
    }
}
