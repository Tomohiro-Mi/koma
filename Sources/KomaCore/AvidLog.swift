import Foundation

/// Avid Log Exchange, tab separated, UTF-8. Edits the source metadata only.
/// A filename or tape without an exact span is never enough to resolve a clip.
public enum AvidLog {
    public struct Row: Sendable {
        public let item: MediaItem
        public let start: Int
        public let length: Int
        public init(_ item: MediaItem, timecode: Double, fps: FrameRate) {
            self.item = item
            self.start = Int((max(0,min(172800,timecode))*Double(fps)).rounded())
            self.length = Int((max(0,min(Double(Int32.max),item.duration))*Double(fps)).rounded())
        }
    }
    static func cell(_ text: String) -> String {
        text.components(separatedBy:.controlCharacters).joined(separator:" ")
            .replacingOccurrences(of:"\u{2028}",with:" ").replacingOccurrences(of:"\u{2029}",with:" ")
    }
    public static func data(_ rows: [Row], fps: FrameRate) throws -> Data {
        guard FrameRate.choices.contains(fps), !rows.isEmpty, rows.count <= 100_000 else {
            throw StudioError("ALE は 23.976〜60 fps の動画または音声を指定してください。")
        }
        let format = fps == 25 ? "PAL" : fps.base == 30 ? "NTSC" : "1080"
        let columns = ["Name","Tracks","Start","End","Duration","Tape","Source File","Scene","Take","Camroll","Lens","Shot","Comments","Keywords","KomaID"]
        var lines = ["Heading","FIELD_DELIM\tTABS","VIDEO_FORMAT\t\(format)","AUDIO_FORMAT\t48khz","FPS\t\(fps)","","Column",columns.joined(separator:"\t"),"","Data"]
        for row in rows {
            let m = row.item, x = m.log ?? MediaLog()
            guard m.kind != .photo, row.length > 0, row.start+row.length < 86_400*fps else {
                throw StudioError("「\(m.name)」の尺またはタイムコードは 1 日の範囲に入りません。")
            }
            let tracks = m.kind == .audio ? "A1A2" : m.hasAudio ? "VA1A2" : "V"
            let t = [row.start,row.start+row.length,row.length].map { Timecode.smpte($0,fps:fps) }
            let fields = [m.name,tracks]+t+[x.reel,m.url.lastPathComponent,x.scene,x.take,x.camera,x.lens,x.shot,x.note,x.keywords,m.id.uuidString]
            lines.append(fields.map(cell).joined(separator:"\t"))
        }
        let data = Data((lines.joined(separator:"\r\n")+"\r\n").utf8)
        guard data.count <= 64*1024*1024 else { throw StudioError("64 MB を超えます。対象を絞ってください。") }
        return data
    }
    public static func merge(_ data: Data, rows: [Row], into project: inout Project) throws -> Int {
        guard data.count <= 64*1024*1024, let text = String(data:data,encoding:.utf8) else { throw StudioError("UTF-8 の ALE を選んでください。") }
        let lines = text.drop(while: { $0 == "\u{FEFF}" }).split(whereSeparator:\.isNewline).map(String.init)
        let rate = project.fps
        guard lines.first == "Heading", let head = lines.firstIndex(of:"Column"),
              let body = lines.firstIndex(of:"Data"), body == head+2, body+1 < lines.count, lines.count-body <= 100_001,
              let fps = lines[..<head].first(where:{ $0.hasPrefix("FPS\t") }),
              let stated = Double(fps.dropFirst(4)), FrameRate(nearest:stated) == rate else { throw StudioError("見出しとプロジェクトの fps が一致する ALE を選んでください。") }
        let fields = lines[head+1].components(separatedBy:"\t").map { $0.lowercased() }
        guard Set(fields).count == fields.count, fields.contains("start"), fields.contains("end"), fields.count <= 512 else {
            throw StudioError("ALE の列名、Start と End を確認してください。")
        }
        var media = project.media, changed = Set<UUID>()
        let index = Dictionary(media.enumerated().map { ($1.id,$0) },uniquingKeysWith:{ a,_ in a })
        let named = Dictionary(grouping:rows,by:{ $0.item.url.lastPathComponent })
        let tapes = Dictionary(grouping:rows,by:{ $0.item.log?.reel ?? "" })
        for line in (body+1)..<lines.count {
            let cells = lines[line].components(separatedBy:"\t")
            guard cells.count <= fields.count+1 else { throw StudioError("ALE のデータ \(line-body) 行目に列が多すぎます。") }
            let values = Dictionary(uniqueKeysWithValues:zip(fields,cells))
            let src = values["source file"] ?? "", tape = values["tape"] ?? ""
            guard let start = Timecode.parse(values["start"] ?? "",fps:rate), let end = Timecode.parse(values["end"] ?? "",fps:rate),
                  start < end, !src.isEmpty || !tape.isEmpty else { throw StudioError("ALE のデータ \(line-body) 行目の素材と時刻を確認してください。") }
            let set = (!src.isEmpty ? named[src] : tapes[tape]) ?? []
            let hits = set.filter { entry in
                entry.start == start && entry.start+entry.length == end &&
                (values["komaid"]?.isEmpty != false || values["komaid"]?.uppercased() == entry.item.id.uuidString) &&
                (tape.isEmpty || (entry.item.log?.reel ?? "").isEmpty || entry.item.log?.reel == tape)
            }
            guard hits.count == 1, let m = hits.first?.item, let i = index[m.id], media[i].path == m.path,
                  changed.insert(m.id).inserted else {
                throw StudioError("ALE のデータ \(line-body) 行目の対応先を一意に確認できません。素材名・リール・時刻・重複を確認してください。")
            }
            var x = media[i].log ?? MediaLog()
            if let label = values["name"], !label.isEmpty { media[i].name = label }
            x.scene = values["scene"] ?? x.scene; x.shot = values["shot"] ?? x.shot; x.take = values["take"] ?? x.take
            x.reel = values["tape"] ?? x.reel; x.camera = values["camroll"] ?? values["camera"] ?? x.camera
            x.keywords = values["keywords"] ?? x.keywords; x.lens = values["lens"] ?? x.lens
            x.note = values["comments"] ?? values["comment"] ?? x.note
            media[i].log = x
            guard media[i].validLog && media[i].name.utf8.count <= 4096 else { throw StudioError("ALE に長すぎる記録があります。") }
        }
        project.media = media
        return changed.count
    }
}
