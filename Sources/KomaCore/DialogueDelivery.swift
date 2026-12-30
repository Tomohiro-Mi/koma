import Foundation

/// Avid DS text interchange for SubCap. No styling commands are executed.
public enum SubCap {
    private static let begin = "<begin subtitles>", end = "<end subtitles>"
    private static let issue = StudioError("Avid DS の開始・終了行、時刻、字幕本文を確認してください。")
    public static func read(_ data:Data,fps:FrameRate,origin:Int = 0) throws -> [SubtitleCue] {
        guard data.count<=16*1024*1024,(1...99).contains(fps),(0...Int(Int32.max)).contains(origin) else { throw issue }
        let utf16 = data.starts(with:[255,254]) || data.starts(with:[254,255])
        guard let raw = String(data:data,encoding:utf16 ? .utf16:.utf8) else { throw issue }
        let lines = raw.replacingOccurrences(of:"\u{feff}",with:"").replacingOccurrences(of:"\r\n",with:"\n")
            .replacingOccurrences(of:"\r",with:"\n").components(separatedBy:"\n")
        var running = false,closed = false,result = [SubtitleCue](),words = [String]()
        var span:Range<Int>?
        func flush() throws {
            guard let range = span else { return }
            let body = words.joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
            guard !body.isEmpty,result.count<100000 else { throw issue }
            result.append(.init(start:Double(range.lowerBound)/Double(fps),end:Double(range.upperBound)/Double(fps),text:body))
            span = nil;words.removeAll(keepingCapacity:true)
        }
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in:.whitespaces)
            if line.lowercased() == begin { guard !running else { throw issue };running = true;continue }
            guard running else { continue }
            if line.lowercased() == end { try flush();closed = true;break }
            if line.isEmpty { try flush();continue }
            let pair = line.split(whereSeparator:\.isWhitespace)
            if pair.count == 2 && pair.allSatisfy({ $0.filter { $0 == ":" || $0 == ";" }.count == 3 }) {
                try flush()
                guard let a = Timecode.parse(String(pair[0]),fps:fps),let b = Timecode.parse(String(pair[1]),fps:fps),
                      a>=origin,b>a else { throw issue }
                span = (a-origin)..<(b-origin)
            } else {
                guard span != nil else { throw issue }
                words.append(rawLine)
            }
        }
        guard closed,!result.isEmpty else { throw issue }
        return result
    }
    public static func write(_ cues:[SubtitleCue],fps:FrameRate,origin:Int = 0) throws -> Data {
        guard (1...99).contains(fps),(0...Int(Int32.max)).contains(origin),!cues.isEmpty,cues.count<=100000 else { throw issue }
        var lines = [begin,""],last = origin
        for cue in cues {
            let body = cue.text.trimmingCharacters(in:.whitespacesAndNewlines)
            guard cue.start>=0,cue.end>cue.start,cue.end<=2e6,!body.isEmpty,
                  !body.lowercased().contains(begin),!body.lowercased().contains(end) else { throw issue }
            let a = origin+Int((cue.start*Double(fps)).rounded()), b = origin+Int((cue.end*Double(fps)).rounded())
            guard a>=last,b>a,b<=Int(Int32.max) else { throw StudioError("SubCap では字幕の重なりと 1 コマ未満の長さを直してください。") }
            last = b
            lines.append(Timecode.smpte(a,fps:fps)+" "+Timecode.smpte(b,fps:fps))
            lines.append(contentsOf:body.components(separatedBy:.newlines).filter { !$0.trimmingCharacters(in:.whitespaces).isEmpty })
            lines.append("")
        }
        lines.append(end);lines.append("")
        let data = Data(("\u{feff}"+lines.joined(separator:"\r\n")).utf8)
        guard try read(data,fps:fps,origin:origin).count == cues.count else { throw issue }
        return data
    }
}

/// Local, extractive notes. No dialogue is sent to a service.
public struct ChapterNotes:Sendable {
    public struct Section:Sendable,Identifiable {
        public var frame:Int
        public var title:String
        public var text:String
        public var id:Int { frame }
    }
    public var sections:[Section] = []
    public let fps:FrameRate
    public init(_ cues:[SubtitleCue],fps:FrameRate,spacing:Int = 60) {
        self.fps = max(1,fps)
        var lastEnd = 0.0,previous = ""
        let target = max(10,spacing)
        for c in cues.sorted(by:{ $0.start<$1.start }) where c.start>=0 && c.start<c.end && c.end<=2e6 {
            let text = c.text.split(whereSeparator:\.isWhitespace).joined(separator:" ")
            guard !text.isEmpty else { continue }
            let who = c.speaker ?? ""
            let f = Int((c.start*Double(self.fps)).rounded())
            let elapsed = (f-(sections.last?.frame ?? 0))/self.fps
            let changed = !who.isEmpty && who != previous
            let pause = c.start-lastEnd>1.2
            if sections.isEmpty || elapsed>=target || (elapsed>=max(10,target/2) && (changed || pause)) {
                let phrase = text.prefix { !"。！？!?".contains($0) }
                let title = String((phrase.isEmpty ? text[...]:phrase).prefix(34))
                sections.append(Section(frame:sections.isEmpty ? 0:f,title:title,text:""))
            }
            let i = sections.count-1
            if !sections[i].text.isEmpty { sections[i].text += changed ? "\n":" " }
            if !who.isEmpty && (changed || sections[i].text.isEmpty) { sections[i].text += "【"+who+"】" }
            sections[i].text += text
            previous = who;lastEnd = c.end
        }
    }
    public var markers:[Marker] { sections.map { Marker(frame:$0.frame,kind:.chapter,name:$0.title) } }
    public func notes(full:Bool)->String {
        sections.map { s in
            let t = s.frame/fps
            let stamp = t>=3600 ? String(format:"%02d:%02d:%02d",t/3600,t/60%60,t%60):String(format:"%02d:%02d",t/60,t%60)
            let heading = stamp+" "+s.title
            return full ? heading+"\n"+s.text+"\n":heading
        }.joined(separator:"\n")+"\n"
    }
}
