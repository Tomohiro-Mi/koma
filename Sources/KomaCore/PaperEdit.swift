import Foundation

public struct Dialogue: Identifiable, Equatable, Sendable {
    public enum Kind:String, Sendable { case speech = "発話", filler = "つなぎ語", pause = "間" }
    public var id = UUID()
    public var text: String
    public var speaker: String
    public var range: Range<Int>
    public var kind: Kind
    public var clipID: UUID?

    public init(text:String, speaker:String = "", range:Range<Int>, kind:Kind = .speech, clipID:UUID? = nil) {
        self.text = text; self.speaker = speaker; self.range = range; self.kind = kind; self.clipID = clipID
    }
    public static let fillers = "えー,ええと,えっと,あのー,そのー,えーと,うーん,uh,um,erm,hmm"
    /// Only use intact captions or timed recognition runs. Never guess a word's duration
    /// inside a longer phrase, even when it contains one of the filler words.
    public static func label(_ source:[Dialogue], words:String, minimum:Int, leave:Int) -> [Dialogue] {
        func key(_ s:String) -> String {
            s.trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                .folding(options:[.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
        }
        let tokens = Set(words.components(separatedBy:CharacterSet(charactersIn:"、,，\n")).map(key).filter { !$0.isEmpty })
        let speech = source.filter { $0.kind != .pause && !$0.range.isEmpty }.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var out = [Dialogue]()
        var cursor:Int?
        for var event in speech {
            if let before = cursor {
                let gap = event.range.lowerBound - before, keep = max(0,leave)
                if gap >= max(1,minimum), gap > keep {
                    let start = before + keep/2
                    out.append(Dialogue(text:"間",range:start..<(start+gap-keep),kind:.pause))
                }
            }
            event.kind = tokens.contains(key(event.text)) ? .filler : .speech
            out.append(event)
            cursor = max(cursor ?? 0,event.range.upperBound)
        }
        return out
    }
    public static func recognize(_ cues:[SubtitleCue], clip:Clip, fps:FrameRate) -> [Dialogue] {
        SourceVisits(clip,fps:fps).dialogue(cues)
    }

    public static func coalesced(_ parts:[Range<Int>]) -> [Range<Int>] {
        var out = [Range<Int>]()
        for r in parts.sorted(by:{ $0.lowerBound < $1.lowerBound }) where !r.isEmpty {
            if let prev = out.last, prev.upperBound >= r.lowerBound {
                out[out.count-1] = prev.lowerBound..<max(prev.upperBound,r.upperBound)
            } else { out.append(r) }
        }
        return out
    }
}

public extension Project {
    func dialogue(on id:UUID) -> [Dialogue] {
        captionClips(id).map { Dialogue(text:$0.title?.texts.joined(separator:" ") ?? $0.name,speaker:$0.speaker ?? "",range:$0.range,clipID:$0.id) }
    }
    @discardableResult mutating func trimDialogue(_ rows:[Dialogue], duplicate:Bool = true) throws -> Int {
        let cuts = Dialogue.coalesced(rows.map(\.range))
        let count = cuts.reduce(0) { $0 + $1.count }
        let total = duration
        guard !cuts.isEmpty, count < total, cuts.allSatisfy({ $0.lowerBound >= 0 && $0.upperBound <= total }) else {
            throw StudioError("作品の一部だけを選んでください。")
        }
        let locked = locksBlocking(cuts[0],ripple:true)
        guard locked.isEmpty else { throw StudioError("ロックを解除してから実行してください。対象は「\(locked.joined(separator:"」「"))」です。") }
        var p = self
        if duplicate { try p.createSequence("会話の編集",copy:true) }
        for r in cuts.reversed() { p.removeTime(r,ripple:true) }
        self = p
        return count
    }

    /// An alternate edit in the picked order. The referenced sequence remains independently editable.
    @discardableResult mutating func assembleQuotes(_ rows:[Dialogue], name:String = "抜粋") throws -> UUID {
        let original = activeSequence
        let items = rows.filter { $0.kind != .pause && !$0.range.isEmpty }
        guard !items.isEmpty, items.allSatisfy({ $0.range.lowerBound >= 0 && $0.range.upperBound <= original.duration }) else {
            throw StudioError("残したい発話を選んでください。")
        }
        var p = self
        let id = try p.createSequence(name)
        let t = p.mainIndex ?? p.addTrack(.video)
        var offset = 0
        for event in items {
            let length = event.range.count
            guard length <= Int(Int32.max)-offset else { throw StudioError("組み合わせが長すぎます。") }
            var c = Clip(content:.sequence(original.id),start:offset,duration:length,name:event.text)
            c.sourceStart = seconds(event.range.lowerBound)
            p.tracks[t].clips.append(c)
            p.markers.append(Marker(frame:offset,name:event.speaker.isEmpty ? event.text : "\(event.speaker)　\(event.text)"))
            offset += length
        }
        try p.checkSequenceLinks()
        self = p
        return id
    }
    mutating func insertDialogue(_ rows:[Dialogue], language:String, preset:String = "caption") throws {
        let cues = rows.filter { $0.kind != .pause }.map { row in
            var q = SubtitleCue(start:seconds(row.range.lowerBound),end:seconds(row.range.upperBound),text:row.text)
            if !row.speaker.isEmpty { q.speaker = row.speaker }
            return q
        }
        guard !cues.isEmpty else { throw StudioError("字幕にする発話がありません。") }
        addSubtitles(cues,preset:preset,language:language)
    }
}
