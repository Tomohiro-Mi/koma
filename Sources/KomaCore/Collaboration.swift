import Foundation

/// 共有先で他の人が更新した作品を、遅れて届いた自動保存で上書きしない。
public struct ProjectRevision: Sendable, Equatable {
    private var inode: UInt64
    private var bytes: UInt64
    private var modified: Date
    public static func read(_ url: URL) throws -> Self? {
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        let attrs = try FileManager.default.attributesOfItem(atPath:url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular, let date = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? NSNumber else { throw StudioError("通常の編集ファイルを選んでください。") }
        return Self(inode:(attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,bytes:size.uint64Value,modified:date)
    }
    @discardableResult public static func save(_ p:Project,to url:URL,expecting old:Self?) throws -> Self {
        try coordinated(url) { actual in
            guard try read(actual) == old else { throw StudioError("別の場所で変更されました。自動保存先を変更すると両方の編集を残せます。") }
            try ProjectFile.save(p,to:actual)
            guard let result = try read(actual) else { throw StudioError("保存結果を確認できませんでした。") }
            return result
        }
    }

    static func coordinated<T>(_ url:URL,_ block:(URL)throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter:nil)
        var error:NSError?
        var result: Result<T,Error>?
        coordinator.coordinate(writingItemAt:url,options:.forReplacing,error:&error) { target in
            result = Result { try block(target) }
        }
        if let error { throw error }
        guard let result else { throw StudioError("共有ファイルの更新を開始できませんでした。") }
        return try result.get()
    }
}

/// 作品そのものと分けて交換する時刻付きのコメント履歴。メディアの場所は含めない。
public struct ReviewLog: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public enum Action: String, Codable, Sendable { case comment, reply, resolve, reopen }
        public var id = UUID()
        public var at: Double
        public var author: String
        public var action: Action
        public var note: String
        public var parent:UUID?
        public var sequence:UUID
        public var frame:Int
        public var anchor:UUID?
        public var relative:Int
    }
    public struct Thread: Sendable, Identifiable {
        public var initial:Entry
        public var replies:[Entry]
        public var id:UUID { initial.id }
        public var done:Bool { replies.last { $0.action == .resolve || $0.action == .reopen }?.action == .resolve }
        public func position(in p:Project) -> Int {
            guard let anchor = initial.anchor, let clip = p.clip(anchor) else { return initial.frame }
            return clip.start + min(clip.duration-1,max(0,initial.relative))
        }
    }
    public var project:UUID
    public var fps:FrameRate
    public var entries:[Entry]
    public init(_ p:Project) { project = p.id; fps = p.fps; entries = [] }
    public func threads(in p:Project) -> [Thread] {
        let sequence = p.activeSequence.id
        let byComment = Dictionary(grouping:entries.filter { $0.parent != nil },by:{ $0.parent! })
        return entries.filter { $0.action == .comment && $0.sequence == sequence }.map { root in
            Thread(initial:root,replies:(byComment[root.id] ?? []).sorted(by:Self.order))
        }.sorted { $0.position(in:p) < $1.position(in:p) }
    }
    static func order(_ l:Entry,_ r:Entry) -> Bool { l.at == r.at ? l.id.uuidString < r.id.uuidString : l.at < r.at }
    public mutating func merge(_ other:ReviewLog) throws {
        guard project == other.project && fps == other.fps else { throw StudioError("別の作品またはフレームレートのコメントです。") }
        var known = [UUID:Entry]()
        for e in entries + other.entries {
            guard e.author.count <= 128, e.note.count <= 8192, e.frame >= 0 && e.frame <= Int(Int32.max),
                  (e.action == .comment) == (e.parent == nil),
                  known[e.id] == nil || known[e.id] == e else { throw StudioError("コメントに矛盾したデータがあります。") }
            known[e.id] = e
        }
        guard known.count <= 100_000, known.values.allSatisfy({ e in
            guard let id = e.parent else { return true }
            return known[id]?.action == .comment && known[id]?.sequence == e.sequence
        }) else { throw StudioError("返信先が見つからないか、件数が上限を超えています。") }
        entries = known.values.sorted(by:Self.order)
    }
    public func synchronize(_ url:URL) throws -> Self {
        guard url.pathExtension.lowercased() == "komareview" else { throw StudioError(".komareview のファイルを指定してください。") }
        return try ProjectRevision.coordinated(url) { file in
            var combined = self
            if FileManager.default.fileExists(atPath:file.path) {
                let data = try Data(contentsOf:file,options:.mappedIfSafe)
                guard data.count <= 32*1024*1024 else { throw StudioError("共有ファイルが大きすぎます。") }
                try combined.merge(JSONDecoder().decode(Self.self,from:data))
            }
            let d = try JSONEncoder().encode(combined)
            guard d.count <= 32*1024*1024 else { throw StudioError("共有ファイルが大きすぎます。") }
            try d.write(to:file,options:.atomic)
            return combined
        }
    }
}

public extension Project {
    @discardableResult mutating func comment(_ text:String,author:String,at frame:Int,anchor:UUID? = nil,
                                             action:ReviewLog.Entry.Action = .comment,thread:UUID? = nil,now:Date = Date()) throws -> UUID {
        let body = text.trimmingCharacters(in:.whitespacesAndNewlines), who = author.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !who.isEmpty, who.count <= 128, body.count <= 8192, (!body.isEmpty || action == .resolve || action == .reopen) else {
            throw StudioError("名前とコメントを入力してください。")
        }
        var log = review ?? ReviewLog(self)
        let root = thread.flatMap { key in log.entries.first { $0.id == key } }
        let ref = anchor.flatMap { clip($0) }
        let type = root?.sequence ?? activeSequence.id
        guard (action == .comment && thread == nil) || (root?.action == .comment && type == activeSequence.id) else { throw StudioError("この位置に返信できません。") }
        let valid = ref?.range.contains(frame) == true
        let e = ReviewLog.Entry(at:now.timeIntervalSince1970,author:who,action:action,note:body,parent:thread,sequence:type,frame:root?.frame ?? max(0,frame),
                                anchor:valid ? anchor : nil,relative:valid ? frame - (ref?.start ?? 0) : 0)
        log.entries.append(e); review = log
        if sequenceKey == nil { sequenceKey = id }
        return e.id
    }

    func compareSequence(_ other:FilmSequence) -> [String] {
        var out = [String]()
        let a = activeSequence
        for i in 0..<max(a.tracks.count,other.tracks.count) {
            guard i < a.tracks.count else { out.append("追加　\(other.tracks[i].name)"); continue }
            guard i < other.tracks.count else { out.append("削除　\(a.tracks[i].name)"); continue }
            let track = a.tracks[i], candidate = other.tracks[i]
            if track.isMuted != candidate.isMuted || track.isHidden != candidate.isHidden || track.volume != candidate.volume { out.append("表示・音量　\(track.name)") }
            let byID = Dictionary(candidate.clips.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
            let left = Set(track.clips.map(\.id))
            for c in track.clips {
                let label = Timecode.smpte(c.start,fps:fps) + "　" + track.name + "　" + c.name
                guard let alt = byID[c.id] else { out.append("削除　" + label); continue }
                if c == alt { continue }
                var changes = [String]()
                if c.range != alt.range || c.sourceStart != alt.sourceStart || c.speed != alt.speed { changes.append("位置・尺") }
                if c.content != alt.content { changes.append("中身") }
                if c.audio != alt.audio { changes.append("音") }
                if c.color != alt.color || c.filterID != alt.filterID { changes.append("色") }
                if c.effects != alt.effects || c.transform != alt.transform || c.keyframes != alt.keyframes { changes.append("動き・効果") }
                out.append((changes.isEmpty ? "変更" : changes.joined(separator:"／")) + "　" + label)
            }
            for c in candidate.clips where !left.contains(c.id) {
                out.append("追加　" + Timecode.smpte(c.start,fps:fps) + "　" + candidate.name + "　" + c.name)
            }
        }
        if a.markers != other.markers { out.append("マーカーの変更") }
        return out
    }
}
