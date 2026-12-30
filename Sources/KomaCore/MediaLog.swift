import Foundation

/// size and three 64 KiB regions. An optional checksum covers the entire file after a verified offload.
public struct MediaFingerprint: Hashable, Sendable, Codable {
    public var bytes: Int64
    public var sample: String
    public var sha256: String?
    public init(bytes: Int64, sample: String, sha256: String? = nil) {
        self.bytes = bytes; self.sample = sample; self.sha256 = sha256
    }
    public var valid: Bool {
        let isDigest: (String) -> Bool = { $0.utf8.count == 64 && $0.allSatisfy { $0.isASCII && $0.isHexDigit } }
        return bytes >= 0 && isDigest(sample) && (sha256.map(isDigest) ?? true)
    }
}

public struct ProxyOptions: Hashable, Codable, Sendable {
    public enum Format: String, CaseIterable, Identifiable, Codable, Sendable {
        case avc, proxy, lt
        public var id: String { rawValue }
        public var title: String { switch self {
        case .avc: "H.264"
        case .proxy: "ProRes Proxy"
        case .lt: "ProRes LT"
        } }
    }
    public var longEdge = 960
    public var format = Format.avc
    public var burnIn = false
    public var includeSound = false
    public var automatic = false
    public var directory: String?
    public init() {}
}

public struct LoggedRange: Equatable, Hashable, Identifiable, Sendable, Codable {
    public var id = UUID()
    public var name: String
    public var start: Double
    public var end: Double
    public var note: String
    public init(_ name: String, start: Double, end: Double, note: String = "") {
        self.name = name; self.start = start; self.end = end; self.note = note
    }
}

public enum LogLabel: String, Codable, Sendable, CaseIterable, Identifiable {
    case none, red, orange, yellow, green, blue, purple, gray
    public var id: String { rawValue }
    public var title: String { switch self {
    case .none: "色なし"
    case .red: "赤"
    case .orange: "橙"
    case .yellow: "黄"
    case .green: "緑"
    case .blue: "青"
    case .purple: "紫"
    case .gray: "グレー"
    } }
}
public enum TakeRating: String, Codable, Sendable, CaseIterable, Identifiable {
    case unrated, pick, hold, reject
    public var id: String { rawValue }
    public var title: String { switch self {
    case .unrated: "未判定"
    case .pick: "採用"
    case .hold: "保留"
    case .reject: "不採用"
    } }
}
public struct MediaLog: Codable, Hashable, Sendable {
    public var rating = 0
    public var status = TakeRating.unrated
    public var color = LogLabel.none
    public var custom:[String:String]?
    public var columns:[String:String] {
        get { custom ?? [:] }
        set { custom = newValue.isEmpty ? nil:newValue }
    }
    public static func validColumn(_ name:String) -> Bool {
        !name.isEmpty && name.utf8.count<=128 && name.trimmingCharacters(in:.whitespacesAndNewlines) == name &&
        name.rangeOfCharacter(from:.controlCharacters) == nil
    }
    public var keywords = ""
    public var reel = ""
    public var camera = ""
    public var lens = ""
    public var scene = ""
    public var shot = ""
    public var take = ""
    public var note = ""
    public var ranges: [LoggedRange] = []
    public init() {}
    public var tags: [String] {
        keywords.split { ",、;；，\n".contains($0) }.map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    public var fields: [String] { [keywords, reel, camera, lens, scene, shot, take, note] }
}

public extension MediaItem {
    var validLog: Bool {
        guard fingerprint?.valid != false, attachedProxy?.contains("\0") != true else { return false }
        guard let x = log else { return true }
        return (0...5).contains(x.rating) && x.columns.count<=64 && x.columns.allSatisfy { MediaLog.validColumn($0.key) && $0.value.utf8.count<=65536 } &&
            x.fields.allSatisfy { $0.utf8.count <= 65_536 } &&
            x.ranges.count <= 8192 && Set(x.ranges.map(\.id)).count == x.ranges.count &&
            x.ranges.allSatisfy { !$0.name.isEmpty && $0.name.utf8.count <= 4096 && $0.note.utf8.count <= 65_536 &&
                $0.start >= 0 && $0.start < $0.end && $0.end <= duration + 0.000_01 }
    }
    func matches(_ query: String, any: Bool = false) -> Bool {
        guard !query.isEmpty else { return true }
        let fields = [name, bin ?? "", url.lastPathComponent] + (log?.fields ?? []) +
            (log?.ranges.flatMap { [$0.name,$0.note] } ?? [])
        let custom = (log?.columns ?? [:]).flatMap { [$0.key,$0.value,$0.key+"="+$0.value] }
        let match: (Substring) -> Bool = { word in
            fields.contains { $0.localizedStandardContains(String(word)) } || custom.contains { $0.localizedStandardContains(String(word)) }
        }
        let words = query.split(whereSeparator: \.isWhitespace)
        return words.isEmpty || (any ? words.contains(where: match) : words.allSatisfy(match))
    }
    func subclip(_ range: LoggedRange) throws -> Self {
        var item = self
        item.id = UUID(); item.name = range.name
        item.useFrom = range.start; item.useTo = range.end
        item.stackID = nil; item.isStackTop = nil; item.isLoose = true
        item.log?.ranges = [range]
        if item.log == nil { item.log = MediaLog(); item.log?.ranges = [range] }
        guard kind != .photo, item.validLog else { throw StudioError("素材の中で開始と終了を選んでください。") }
        return item
    }
}

public struct MediaQuery: Identifiable, Equatable, Sendable, Codable {
    public var id = UUID()
    public var name = ""
    public var query = ""
    public var anyWord = false
    public var kind: MediaKind?
    public var favoriteOnly = false
    public var status: TakeRating?
    public var minStars = 0
    public var color: LogLabel?
    public var bin = ""
    public var camera = ""
    public var used: Bool?
    public var vertical = false
    public var minWidth = 0
    public var minDuration = 0.0
    public var from: Date?
    public var through: Date?
    public var hasRanges = false
    public init() {}
    public var valid: Bool {
        (0...5).contains(minStars) && minWidth >= 0 && minDuration.isFinite && minDuration >= 0 &&
        [name,query,bin,camera].allSatisfy { $0.utf8.count <= 4096 } &&
        (from == nil || through == nil || from! <= through!)
    }
    public func accepts(_ m: MediaItem, used ids: Set<UUID>) -> Bool {
        let x = m.log ?? MediaLog()
        guard kind == nil || m.kind == kind, !favoriteOnly || m.isFavorite, status == nil || status == x.status,
              minStars <= x.rating, color == nil || color == x.color,
              bin.isEmpty || bin == m.bin, camera.isEmpty || x.camera.localizedStandardContains(camera),
              used == nil || used == ids.contains(m.id), !vertical || m.height > m.width,
              m.width >= minWidth, m.duration >= minDuration, !hasRanges || !x.ranges.isEmpty else { return false }
        if let from, (m.createdAt ?? .distantPast) < from { return false }
        if let through, (m.createdAt ?? .distantFuture) > through { return false }
        return m.matches(query,any:anyWord)
    }
}

public extension Project {
    var validMediaQueries: Bool {
        if let o = previewOptions, ![512,960,1280,1920].contains(o.longEdge) || o.directory?.contains("\0") == true { return false }
        guard let list = smartBins else { return true }
        return list.count <= 1024 && Set(list.map(\.id)).count == list.count && list.allSatisfy { !$0.name.isEmpty && $0.valid }
    }
    mutating func remember(_ query: MediaQuery) throws {
        let title = query.name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty && query.valid else { throw StudioError("分類名と検索条件を確認してください。") }
        var bins = smartBins ?? [], q = query
        q.name = title
        if let i = bins.firstIndex(where:{ $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }) {
            q.id = bins[i].id; bins[i] = q
        } else {
            guard bins.count < 1024 else { throw StudioError("保存できる検索条件は 1,024 件です。") }
            q.id = UUID(); bins.append(q)
        }
        smartBins = bins
    }
    mutating func removeSources(_ ids: Set<UUID>) throws {
        guard renderedPictures.isDisjoint(with:ids) else {
            throw StudioError("使用中の固定映像です。「レンダーして置換」で固定を解除してください。")
        }
        guard !(sequenceBank ?? []).contains(where: { !$0.mediaIDs.isDisjoint(with:ids) }) else {
            throw StudioError("ほかのシーケンスで使われています。先に使用箇所を確認してください。")
        }
        var used = Set<UUID>()
        for t in tracks { for c in t.clips {
            let live = c.mediaID.map(ids.contains) ?? false
            let take = c.takes?.contains(where: { ids.contains($0.media) }) ?? false
            if (live || take) && t.isLocked { throw StudioError("ロック中の「\(t.name)」で使われています。ロックを外すと削除できます。") }
            if live { used.insert(c.id) }
        } }
        for i in tracks.indices where !tracks[i].isLocked {
            for j in tracks[i].clips.indices { tracks[i].clips[j].takes?.removeAll { ids.contains($0.media) } }
        }
        delete(used); media.removeAll { ids.contains($0.id) }
    }
}
