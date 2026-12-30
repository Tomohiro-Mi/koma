import Foundation

/// 台本と、台詞ごとのテイク。台本の文と文字起こしを突き合わせ、「この台詞はどのテイクの何秒にあるか」を持つ。
public struct Screenplay:Codable,Equatable,Sendable {
    public struct Line:Codable,Equatable,Sendable,Identifiable {
        public enum Kind:String,Codable,Sendable { case action,dialogue }
        public var id = UUID()
        public var kind:Kind
        public var speaker = ""
        public var text:String
        public init(_ kind:Kind,_ text:String,speaker:String = "") { self.kind = kind;self.text = text;self.speaker = speaker }
    }
    public struct Scene:Codable,Equatable,Sendable,Identifiable {
        public var id = UUID()
        public var number:String
        public var heading:String
        public var lines = [Line]()
        public init(number:String,heading:String) { self.number = number;self.heading = heading }
        public var dialogue:[Line] { lines.filter { $0.kind == .dialogue } }
    }
    /// 台詞が素材のどこにあるか（秒）
    public struct Span:Codable,Equatable,Sendable {
        public var line:UUID
        public var start:Double
        public var end:Double
        /// 台本の文字のうち聞き取れた割合（0…1）
        public var match:Double
        public init(line:UUID,start:Double,end:Double,match:Double) { self.line = line;self.start = start;self.end = end;self.match = match }
    }
    public struct Take:Codable,Equatable,Sendable,Identifiable {
        public var id = UUID()
        public var media:UUID
        public var scene:UUID
        public var spans:[Span]
        public init(media:UUID,scene:UUID,spans:[Span]) { self.media = media;self.scene = scene;self.spans = spans }
        public func span(_ line:UUID) -> Span? { spans.first { $0.line == line } }
        public var match:Double { spans.isEmpty ? 0 : spans.map(\.match).reduce(0,+)/Double(spans.count) }
    }
    public var title = ""
    public var scenes = [Scene]()
    public var takes = [Take]()
    /// 台詞ごとに選んだテイク
    public var choices = [UUID:UUID]()
    public init() {}

    public var isValid:Bool {
        scenes.count <= 5000 && scenes.reduce(0,{ $0+$1.lines.count }) <= 200_000 && takes.count <= 100_000 &&
        takes.allSatisfy { $0.spans.allSatisfy { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start } }
    }
    public func scene(_ id:UUID) -> Scene? { scenes.first { $0.id == id } }
    public func takes(of line:UUID) -> [Take] { takes.filter { $0.span(line) != nil } }
    /// 選んだテイク。まだなら、いちばんよく合うもの。
    public func preferred(_ line:UUID,rejecting bad:Set<UUID> = []) -> Take? {
        let list = takes(of:line)
        if let id = choices[line],let t = list.first(where:{ $0.id == id }) { return t }
        return list.filter { !bad.contains($0.media) }.max { ($0.span(line)?.match ?? 0) < ($1.span(line)?.match ?? 0) }
    }

    // MARK: 読み込み

    public static func read(_ data:Data,extension ext:String) throws -> Screenplay {
        guard data.count <= 20_000_000 else { throw StudioError("台本のファイルが大きすぎます。") }
        let result:Screenplay
        if ext.lowercased() == "fdx" { result = try FinalDraft.read(data) }
        else {
            guard let text = String(data:data,encoding:.utf8) ?? String(data:data,encoding:.shiftJIS) ?? String(data:data,encoding:.utf16) else {
                throw StudioError("台本の文字コードを読み取れません。UTF-8 で保存してください。")
            }
            result = parse(text)
        }
        let found = result.scenes.contains { $0.number != "0" || !$0.dialogue.isEmpty }
        guard found,result.isValid else { throw StudioError("台本から場面を見つけられません。柱は「○居間（夜）」や「INT. HOUSE - NIGHT」の形にしてください。") }
        return result
    }
    static func first(_ s:String,_ pattern:String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern:pattern),let m = re.firstMatch(in:s,range:NSRange(s.startIndex...,in:s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at:$0),in:s).map { String(s[$0]) } ?? "" }
    }
    /// Fountain と、日本語の一般的な書き方（○柱、名前「台詞」）を同じ流れで読む
    public static func parse(_ source:String) -> Screenplay {
        var text = source.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n").replacingOccurrences(of:"\u{FEFF}",with:"")
        for pattern in [#"/\*[\s\S]*?\*/"#,#"\[\[[\s\S]*?\]\]"#] { text = text.replacingOccurrences(of:pattern,with:"",options:.regularExpression) }
        let rows = text.components(separatedBy:"\n")
        var out = Screenplay(),index = 0
        // 題名のページ
        if let head = rows.first,first(head,#"^[A-Za-z ]+:"#) != nil,first(head,#"^(INT|EXT|EST|I/E)"#) == nil {
            while index < rows.count,!rows[index].trimmingCharacters(in:.whitespaces).isEmpty {
                if let m = first(rows[index],#"^[Tt]itle:\s*(.*)$"#) { out.title = m[1] }
                index += 1
            }
        }
        func add(_ line:Line) {
            guard !line.text.isEmpty else { return }
            if out.scenes.isEmpty { out.scenes.append(Scene(number:"0",heading:"冒頭")) }
            out.scenes[out.scenes.count-1].lines.append(line)
        }
        func clean(_ s:String) -> String { s.trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"　"))) }
        func open(_ heading:String) {
            var h = clean(heading),number = ""
            if let m = first(h,#"^(.*?)\s*#([^#]+)#\s*$"#) { h = m[1];number = m[2] }
            else if let m = first(h,#"^(?:S|Ｓ|シーン|Scene\s)\s*([0-9０-９]+[A-Za-z]?)[\s　.．、:：]*(.*)$"#) { number = m[1];h = m[2] }
            else if let m = first(h,#"^([0-9０-９]+[A-Za-z]?)[\s　.．、:：]+(.*)$"#) { number = m[1];h = m[2] }
            number = number.applyingTransform(.fullwidthToHalfwidth,reverse:false) ?? number
            out.scenes.append(Scene(number:number.isEmpty ? String(out.scenes.count+1) : number,heading:h.isEmpty ? "場面 \(number)" : h))
        }
        while index < rows.count {
            let raw = rows[index],s = clean(raw);index += 1
            if s.isEmpty || s.hasPrefix("=") || s.hasPrefix("#") && !s.hasPrefix("#INT") { continue }
            if let m = first(s,#"^[○◯〇●]\s*(.*)$"#) { open(m[1]);continue }
            if first(s,#"^(?i:INT|EXT|EST|INT\./EXT|INT/EXT|I/E)[. ]"#) != nil { open(s);continue }
            if s.hasPrefix("."),!s.hasPrefix("..") { open(String(s.dropFirst()));continue }
            if first(s,#"^(?:S|Ｓ|シーン)\s*[0-9０-９]+[A-Za-z]?(?:[\s　.．、:：]|$)"#) != nil,!s.contains("「") { open(s);continue }
            if let m = first(s,#"^([^「」。、：:（(]{1,24}?)\s*(?:[（(][^「」）)]{0,40}[）)])?\s*「(.*)$"#),!clean(m[1]).isEmpty {
                // 閉じかぎまでを 1 つの台詞にする
                var body = m[2]
                while !body.contains("」"),index < rows.count,!clean(rows[index]).isEmpty { body += clean(rows[index]);index += 1 }
                if let end = body.lastIndex(of:"」") { body = String(body[..<end]) }
                add(Line(.dialogue,clean(body),speaker:clean(m[1])));continue
            }
            if let m = first(s,#"^([^：:「」。、]{1,16})[：:]\s*(.+)$"#),first(s,#"^[A-Z ]+:$"#) == nil { add(Line(.dialogue,clean(m[2]),speaker:clean(m[1])));continue }
            // Fountain の人物名。前が空行で、次に台詞が続く大文字の行
            let before = index >= 2 ? clean(rows[index-2]) : "",after = index < rows.count ? clean(rows[index]) : ""
            let forced = s.hasPrefix("@")
            if before.isEmpty,!after.isEmpty,forced || (s == s.uppercased() && first(s,#"[A-Z]"#) != nil && !s.hasSuffix(":") && !s.hasPrefix(">") && s.count <= 40) {
                var name = forced ? String(s.dropFirst()) : s
                name = name.replacingOccurrences(of:#"\s*(\([^)]*\)|\^)\s*"#,with:"",options:.regularExpression)
                var body = [String]()
                while index < rows.count,!clean(rows[index]).isEmpty {
                    let row = clean(rows[index]);index += 1
                    if row.hasPrefix("("),row.hasSuffix(")") { continue }
                    body.append(row)
                }
                add(Line(.dialogue,body.joined(separator:" "),speaker:clean(name)));continue
            }
            add(Line(.action,s.hasPrefix("!") || s.hasPrefix(">") ? String(s.dropFirst()) : s))
        }
        return out
    }

    // MARK: 照合

    struct Heard { var key:Character;var start:Double;var end:Double }
    /// 表記の揺れ（全角半角・大文字小文字・かなの種類・句読点）をそろえる
    static func key(_ s:String) -> [Character] {
        let folded = s.folding(options:[.caseInsensitive,.widthInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
        let kana = folded.applyingTransform(.hiraganaToKatakana,reverse:true) ?? folded
        return kana.filter { $0.isLetter || $0.isNumber }.map { $0 }
    }
    static func heard(_ cues:[SubtitleCue]) -> [Heard] {
        cues.filter { $0.end > $0.start }.sorted { $0.start < $1.start }.flatMap { c -> [Heard] in
            let k = key(c.text),step = (c.end-c.start)/Double(max(1,k.count))
            return k.enumerated().map { Heard(key:$1,start:c.start+Double($0)*step,end:c.start+Double($0+1)*step) }
        }
    }
    /// 場面の台詞を順に並べ、聞き取った文字と最もよく重なる対応を求める
    public static func align(_ scene:Scene,_ cues:[SubtitleCue],minimum:Double = 0.4) -> [Span] {
        let said = heard(cues)
        var wanted = [(key:Character,line:Int)]()
        let lines = scene.dialogue
        for (i,l) in lines.enumerated() { wanted += key(l.text).map { ($0,i) } }
        let n = wanted.count,m = said.count
        guard n > 0,m > 0,n <= 20_000,m <= 40_000,n*m <= 200_000_000 else { return [] }
        // 一致 +2、食い違い・抜け −1 の局所的な整列
        var row = [Int32](repeating:0,count:m+1),trace = [UInt8](repeating:0,count:(n+1)*(m+1))
        var best:Int32 = 0,end = (0,0)
        let keys = said.map(\.key)
        for i in 1...n {
            var diagonal = row[0];row[0] = 0
            let want = wanted[i-1].key,base = i*(m+1)
            for j in 1...m {
                let up = row[j]-1,left = row[j-1]-1,same = diagonal+(want == keys[j-1] ? 2 : -1)
                diagonal = row[j]
                var v = same,d:UInt8 = 1
                if up > v { v = up;d = 2 }
                if left > v { v = left;d = 3 }
                if v <= 0 { v = 0;d = 0 }
                row[j] = v;trace[base+j] = d
                if v > best { best = v;end = (i,j) }
            }
        }
        var hits = [Int:(first:Int,last:Int,count:Int)](),(i,j) = end
        while i > 0,j > 0 {
            let d = trace[i*(m+1)+j]
            if d == 0 { break }
            if d == 1 {
                if wanted[i-1].key == keys[j-1] {
                    let l = wanted[i-1].line,h = hits[l]
                    hits[l] = (j-1,h?.last ?? j-1,(h?.count ?? 0)+1)
                }
                i -= 1;j -= 1
            } else if d == 2 { i -= 1 } else { j -= 1 }
        }
        return hits.sorted { $0.key < $1.key }.compactMap { l,h in
            let score = Double(h.count)/Double(max(1,key(lines[l].text).count))
            guard score >= minimum,said[h.last].end > said[h.first].start else { return nil }
            return Span(line:lines[l].id,start:said[h.first].start,end:said[h.last].end,match:min(1,score))
        }
    }
    /// 素材を場面に結び付ける。場面番号の記録があればそれを使い、なければ最もよく合う場面を探す。
    @discardableResult
    public mutating func attach(_ media:MediaItem,_ cues:[SubtitleCue],scene chosen:UUID? = nil) -> Take? {
        let logged = media.log?.scene.trimmingCharacters(in:.whitespaces).lowercased() ?? ""
        let targets = scenes.filter { chosen != nil ? $0.id == chosen : logged.isEmpty || $0.number.lowercased() == logged }
        var found:(Take,Double)?
        for s in targets.isEmpty ? scenes : targets {
            let spans = Self.align(s,cues)
            let size = Dictionary(uniqueKeysWithValues:s.dialogue.map { ($0.id,Double(Self.key($0.text).count)) })
            let score = spans.reduce(0) { $0+$1.match*(size[$1.line] ?? 0) }
            if score > (found?.1 ?? 0) { found = (Take(media:media.id,scene:s.id,spans:spans),score) }
        }
        guard var take = found?.0 else { return nil }
        if let old = takes.firstIndex(where:{ $0.media == media.id }) { take.id = takes[old].id;takes[old] = take } else { takes.append(take) }
        return take
    }
}

/// Final Draft の .fdx。段落の種類だけを読み、外部参照は開かない。
private final class FinalDraft:NSObject,XMLParserDelegate {
    private var play = Screenplay(),kind = "",number = "",text = "",speaker = "",inText = false,depth = 0
    static func read(_ data:Data) throws -> Screenplay {
        let me = FinalDraft(),parser = XMLParser(data:data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = me
        guard parser.parse() else { throw StudioError("Final Draft の台本を読み取れません。") }
        return me.play
    }
    func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,qualifiedName:String?,attributes a:[String:String]) {
        if name == "TitlePage" { depth += 1 }
        guard depth == 0 else { return }
        if name == "Paragraph" { kind = a["Type"] ?? "";number = a["Number"] ?? "";text = "" }
        if name == "Text" { inText = true }
    }
    func parser(_ parser:XMLParser,foundCharacters s:String) { if inText,depth == 0 { text += s } }
    func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
        if name == "TitlePage" { depth -= 1 }
        guard depth == 0 else { return }
        if name == "Text" { inText = false }
        guard name == "Paragraph" else { return }
        let body = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        func add(_ l:Screenplay.Line) {
            if play.scenes.isEmpty { play.scenes.append(.init(number:"0",heading:"冒頭")) }
            play.scenes[play.scenes.count-1].lines.append(l)
        }
        switch kind {
        case "Scene Heading":play.scenes.append(.init(number:number.isEmpty ? String(play.scenes.count+1) : number,heading:body))
        case "Character":speaker = body.replacingOccurrences(of:#"\s*\([^)]*\)\s*"#,with:"",options:.regularExpression)
        case "Dialogue":add(.init(.dialogue,body,speaker:speaker))
        case "Action":add(.init(.action,body))
        default:break
        }
    }
}

public extension Project {
    /// 選んだ台詞を、素材の該当箇所だけ使ったクリップにする。前後に余白（秒）を付ける。
    func scriptClip(_ take:Screenplay.Take,lines:[UUID],handle:Double = 0.15) throws -> Clip {
        let spans = lines.compactMap { take.span($0) }
        guard let item = media(take.media),item.kind != .photo,let a = spans.map(\.start).min(),let b = spans.map(\.end).max(),
              a.isFinite,b.isFinite,b > a else { throw StudioError("このテイクには台詞がありません。") }
        let start = max(0,a-handle),end = min(item.duration,b+handle)
        guard end > start else { throw StudioError("素材の長さと台詞の位置が合いません。") }
        var c = Clip(content:.media(item.id),start:0,duration:max(1,Int((end-start)*Double(fps))),name:item.name)
        c.sourceStart = start
        c.audio.role = .original
        return c
    }
    /// 選んだテイクを台本の順につないだ、新しいシーケンスを作る。同じテイクが続く台詞は切らずにつなぐ。
    @discardableResult mutating func assembleScript(scene id:UUID) throws -> UUID {
        guard let play = screenplay,let scene = play.scene(id) else { throw StudioError("場面を選んでください。") }
        let bad = Set(media.filter { $0.log?.status == .reject }.map(\.id))
        var groups = [(take:Screenplay.Take,lines:[UUID])]()
        for l in scene.dialogue {
            guard let t = play.preferred(l.id,rejecting:bad),let now = t.span(l.id) else { continue }
            if let last = groups.last,last.take.id == t.id,let before = last.lines.last.flatMap({ t.span($0) }),before.start <= now.start { groups[groups.count-1].lines.append(l.id) }
            else { groups.append((t,[l.id])) }
        }
        guard !groups.isEmpty else { throw StudioError("この場面には照合できたテイクがありません。") }
        var p = self
        let key = try p.createSequence("S\(scene.number) \(scene.heading)")
        let track = p.mainIndex ?? p.addTrack(.video)
        var at = 0
        for g in groups {
            var c = try scriptClip(g.take,lines:g.lines)
            c.start = at;at += c.duration
            p.tracks[track].clips.append(c)
        }
        self = p
        return key
    }
}
