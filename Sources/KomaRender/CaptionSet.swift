import Foundation
import KomaCore

/// Package each language independently. Cue times start at zero after trimming to In/Out.
public struct CaptionSet:Sendable,Equatable {
    public let name:String,language:String,cues:[SubtitleCue]
    public var iso:String {
        let code=language.lowercased().split(whereSeparator:{ $0=="-" || $0=="_" }).first.map(String.init) ?? "und"
        if code.count == 3 && code.allSatisfy({ $0.isASCII && $0.isLetter }) { return code }
        return ["en":"eng","ja":"jpn","de":"deu","zh":"zho","es":"spa","ko":"kor","pt":"por","fr":"fra","it":"ita","ru":"rus",
                "ar":"ara","pl":"pol","nl":"nld","sv":"swe","el":"ell","da":"dan","fi":"fin","no":"nor","tr":"tur","he":"heb",
                "hi":"hin","th":"tha","uk":"ukr","id":"ind","ms":"msa","vi":"vie","tl":"tgl","bn":"ben","ta":"tam","cs":"ces"][code] ?? "und"
    }
    public static func collect(_ p:Project,range:Range<Int>?,hidden:Bool) -> [CaptionSet] {
        let span=(range ?? 0..<p.duration).clamped(to:0..<p.duration)
        let begin=p.seconds(span.lowerBound),end=p.seconds(span.upperBound)
        return p.captionTracks.filter { hidden || !$0.isHidden }.compactMap { lane in
            let items=p.captions(on:lane.id,includeHidden:hidden).compactMap { original -> SubtitleCue? in
                var cue=original
                cue.start=max(begin,cue.start)-begin;cue.end=min(end,cue.end)-begin
                return cue.end>cue.start && !cue.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? cue : nil
            }
            return items.isEmpty ? nil : Self(name:lane.name,language:lane.captionLanguage ?? "und",cues:items)
        }
    }
    static func store(_ sets:[Self],at folder:URL,fps:FrameRate) throws {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        for (i,track) in sets.enumerated() {
            for format in CaptionFormat.allCases {
                let name=String(format:"%02d",i+1)+"-"+track.iso+"."+format.rawValue
                try format.write(track.cues,language:track.language,fps:fps).write(to:folder.appendingPathComponent(name),options:.withoutOverwriting)
            }
        }
    }

    static func chapters(_ p:Project,range:Range<Int>?) -> String {
        let span=(range ?? 0..<p.duration).clamped(to:0..<p.duration)
        var seen=Set<Int>()
        let list=p.markers.filter { $0.kind == .chapter && span.contains($0.frame) && seen.insert($0.frame).inserted }.sorted { $0.frame < $1.frame }
        func escape(_ text:String) -> String {
            var s=""
            for ch in text.prefix(1024) where !ch.isNewline && ch != "\0" {
                if "\\;#=".contains(ch) { s.append("\\") }
                s.append(ch)
            }
            return s
        }
        var file=";FFMETADATA1\ntitle=\(escape(p.name))\n"
        for (i,c) in list.enumerated() {
            let last=i+1<list.count ? list[i+1].frame : span.upperBound
            file += "[CHAPTER]\nTIMEBASE=1/\(p.fps)\nSTART=\(c.frame-span.lowerBound)\nEND=\(last-span.lowerBound)\ntitle=\(escape(c.name.isEmpty ? "Chapter \(i+1)" : c.name))\n"
        }
        return file
    }
}
