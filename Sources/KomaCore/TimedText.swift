import Foundation

public enum CaptionFormat: String, Identifiable, CaseIterable, Sendable {
    case srt, vtt, ttml, itt
    public var id: String { rawValue }
    public var label: String { switch self { case .srt: "SRT"; case .vtt: "WebVTT"; case .ttml: "TTML"; case .itt: "iTunes Timed Text" } }

    public func read(_ data: Data) throws -> [SubtitleCue] {
        guard data.count <= 16 * 1024 * 1024 else { throw StudioError("字幕は 16 MB 以下にしてください。") }
        var cues = [SubtitleCue]()
        switch self {
        case .srt, .vtt:
            guard var text = String(data:data,encoding:.utf8) ?? String(data:data,encoding:.shiftJIS) else { throw StudioError("UTF-8 または Shift JIS の字幕を選んでください。") }
            text = text.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n").replacingOccurrences(of:"\u{FEFF}", with:"")
            for block in text.components(separatedBy:"\n\n") {
                if self == .vtt && (block.hasPrefix("NOTE") || block.hasPrefix("STYLE") || block.hasPrefix("REGION")) { continue }
                guard var c = SubRip.parse(block).first else { continue }
                if self == .vtt, let start = block.range(of:"<v "), let end = block[start.upperBound...].firstIndex(of:">") {
                    c.speaker = String(block[start.upperBound..<end]).decodingCaptionEntities
                }
                c.text = c.text.decodingCaptionEntities
                cues.append(c)
            }
        case .ttml, .itt:
            let root = try EditXML.root(data)
            guard root.localName == "tt" else { throw StudioError("TTML の tt 要素がありません。") }
            let raw = Double(root.field("ttp:frameRate") ?? "30") ?? 30
            let mul = (root.field("ttp:frameRateMultiplier") ?? "").split(separator:" ").compactMap { Double($0) }
            let fps = raw * (mul.count == 2 && mul[1] > 0 ? mul[0]/mul[1] : 1)
            let ticks = Double(root.field("ttp:tickRate") ?? "1") ?? 1
            guard (0.1...1000).contains(fps), ticks.isFinite && ticks > 0 else { throw StudioError("TTML のレートが不正です。") }
            func time(_ s:String) throws -> Double {
                for (suffix, factor) in [("ms",0.001),("s",1.0),("m",60.0),("h",3600.0),("f",1/fps),("t",1/ticks)] {
                    if s.hasSuffix(suffix),let n = Double(s.dropLast(suffix.count)),n.isFinite,n >= 0 { return n*factor }
                }
                let parts = s.split(separator:":",omittingEmptySubsequences:false)
                let v = parts.compactMap { Double($0) }
                guard (3...4).contains(v.count), v.count == parts.count, v.allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw StudioError("TTML の時刻を読み取れません。") }
                return v[0]*3600 + v[1]*60 + v[2] + (v.count == 4 ? v[3]/fps : 0)
            }
            func plain(_ node:XMLNode) -> String {
                if node.kind == .text { return node.stringValue ?? "" }
                if node.localName == "br" { return "\n" }
                return (node.children ?? []).map(plain).joined()
            }
            func collect(_ node:XMLElement,offset:Double,until:Double,depth:Int) throws {
                guard depth < 40 else { throw StudioError("字幕の階層が深すぎます。") }
                let start = offset + (try node.field("begin").map(time) ?? 0)
                let end = try node.field("end").map { try offset + time($0) } ?? until
                let last = try node.field("dur").map { try start+time($0) } ?? end
                let stop = min(last,end,until)
                if node.localName == "p" {
                    let content = plain(node).trimmingCharacters(in:.whitespacesAndNewlines)
                    if !content.isEmpty {
                        guard start >= 0, stop > start, stop < 2_000_000 else { throw StudioError("TTML の字幕に開始・終了時刻が必要です。") }
                        cues.append(.init(start:start,end:stop,text:content))
                    }
                } else {
                    var cursor = offset
                    for c in node.nodes {
                        if node.field("timeContainer") == "seq" { cursor = max(cursor,start); let count = cues.count
                            try collect(c,offset:cursor,until:stop,depth:depth+1)
                            if cues.count > count { cursor = cues.last!.end }
                        } else { try collect(c,offset:start,until:stop,depth:depth+1) }
                    }
                }
            }
            for body in root.childrenNamed("body") { try collect(body,offset:0,until:2_000_000,depth:0) }
        }
        guard !cues.isEmpty, cues.count <= 100_000 else { throw StudioError("読み込める時刻付きの字幕がありません。") }
        return cues.sorted { $0.start < $1.start }
    }

    public func write(_ cues: [SubtitleCue], language: String = "und", fps:FrameRate = 30) throws -> Data {
        guard !cues.isEmpty, (1...240).contains(fps), cues.allSatisfy({ $0.start >= 0 && $0.end > $0.start && $0.end <= 2_000_000 }) else { throw StudioError("字幕の時刻や件数を確認してください。") }
        let x = EditXML.escape
        func stamp(_ f:Double) -> String {
            if self == .itt { return Timecode.smpte(Int((f * Double(fps)).rounded()),fps:fps) }
            let ms = Int((f*1000).rounded())
            return String(format:"%02d:%02d:%02d.%03d",ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
        }
        let text:String
        switch self {
        case .srt: text = SubRip.format(cues)
        case .vtt:
            let lines = cues.map { c in
                let body = x(c.text).replacingOccurrences(of:"&#10;",with:"\n")
                let full = c.speaker.map { "<v \(x($0))>\(body)</v>" } ?? body
                return "\(stamp(c.start)) --> \(stamp(c.end))\n\(full)\n"
            }
            text = "WEBVTT\n\n" + lines.joined(separator:"\n")
        case .ttml, .itt:
            let lang = x(language.isEmpty ? "und" : language)
            let body = cues.enumerated().map { (i,c) in
                let label = x(c.text).replacingOccurrences(of:"&#10;", with:"<br/>")
                return "<p xml:id=\"c\(i+1)\" begin=\"\(stamp(c.start))\" end=\"\(stamp(c.end))\">\(label)</p>"
            }.joined(separator:"\n")
            let timebase = self == .itt ? "smpte" : "media"
            text = """
            <?xml version="1.0" encoding="UTF-8"?>
            <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttp="http://www.w3.org/ns/ttml#parameter" xml:lang="\(lang)" ttp:timeBase="\(timebase)" ttp:frameRate="\(fps)">
            <head/><body><div>
            \(body)
            </div></body></tt>
            """
        }
        return Data(text.utf8)
    }
}

private extension String {
    var decodingCaptionEntities: String {
        self.replacingOccurrences(of:"&lt;",with:"<").replacingOccurrences(of:"&gt;",with:">").replacingOccurrences(of:"&quot;",with:"\"")
            .replacingOccurrences(of:"&apos;",with:"'").replacingOccurrences(of:"&nbsp;",with:" ").replacingOccurrences(of:"&amp;",with:"&")
    }
}

public extension Project {
    var captionTracks: [Track] { tracks.filter { $0.captionLanguage != nil || $0.clips.contains(where:\.isCaption) } }
    func captions(on id:UUID?, includeHidden:Bool = false) -> [SubtitleCue] {
        var items = [SubtitleCue]()
        for t in captionTracks where (id == nil || t.id == id) && (includeHidden || !t.isHidden) {
            for c in t.clips where c.isEnabled && c.isCaption {
                var cue = SubtitleCue(start:seconds(c.start),end:seconds(c.end),text:c.title?.texts.joined(separator:"\n") ?? "")
                cue.speaker = c.speaker
                items.append(cue)
            }
        }
        return items.sorted { $0.start < $1.start }
    }
}
