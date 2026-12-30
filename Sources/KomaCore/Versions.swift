import CryptoKit
import Foundation

/// 保存のたびに残しておく、前の状態
public struct VersionStore: Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let url: URL
        public let date: Date
        public var id: String { url.lastPathComponent }
    }
    /// 続けて編集している間に残す間隔（秒）
    public static let interval = 300.0
    public let root: URL
    public init(_ root: URL) { self.root = root }

    private func folder(_ project: UUID) -> URL { root.appendingPathComponent(project.uuidString, isDirectory: true) }
    private static let ext = "komaz"
    // ファイル名は 1970 年からのミリ秒。日時の書式や地域に左右されない。
    private static func date(_ u: URL) -> Date? { u.pathExtension == ext ? Double(u.deletingPathExtension().lastPathComponent).map { Date(timeIntervalSince1970: $0 / 1000) } : nil }

    /// 新しい順
    public func list(_ project: UUID) -> [Entry] {
        ((try? FileManager.default.contentsOfDirectory(at: folder(project), includingPropertiesForKeys: nil)) ?? [])
            .compactMap { u in Self.date(u).map { Entry(url: u, date: $0) } }.sorted { $0.date > $1.date }
    }

    public func load(_ e: Entry, from file: URL? = nil) throws -> Project {
        let data = try (Data(contentsOf: e.url) as NSData).decompressed(using: .zlib) as Data
        let origin = file ?? source(e.url.deletingLastPathComponent()).map { URL(fileURLWithPath: $0) }
        return try ProjectFile.decode(data, relativeTo: origin)
    }

    private func source(_ directory: URL) -> String? {
        try? String(contentsOf: directory.appendingPathComponent("source.txt"), encoding: .utf8)
    }

    /// いまの状態を残す。force でなければ、前に残してから間もないときは何もしない。前と同じ内容なら残さない。
    @discardableResult
    public func add(_ p: Project, from file: URL? = nil, force: Bool = false, now: Date = Date()) throws -> Bool {
        let before = list(p.id)
        let dir = folder(p.id)
        if let last = before.first {
            // フォルダーごと移動した直後は、編集がなくても復元先を更新する。
            if let file, source(dir) != file.path {
                try? file.path.write(to: dir.appendingPathComponent("source.txt"), atomically: true, encoding: .utf8)
            }
            if !force, now.timeIntervalSince(last.date) < Self.interval, now >= last.date { return false }
            if let old = try? load(last, from: file), old.isSameWork(as: p) { return false }
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try (ProjectFile.encode(p, relativeTo: file) as NSData).compressed(using: .zlib) as Data
        var stamp = Int(now.timeIntervalSince1970 * 1000)
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(stamp).\(Self.ext)").path) { stamp += 1 }
        try data.write(to: dir.appendingPathComponent("\(stamp).\(Self.ext)"), options: .atomic)
        // 元のファイルが壊れて番号を読めないときに、場所から探せるようにする
        if let file { try? file.path.write(to: dir.appendingPathComponent("source.txt"), atomically: true, encoding: .utf8) }
        for e in Self.surplus(list(p.id), now: now) { try? FileManager.default.removeItem(at: e.url) }
        return true
    }

    /// 古いものほど間を空けて残す。1日以内は全部、1週間以内は1時間に1つ、それより前は1日に1つで90日分。いちばん新しいものは必ず残す。
    static func surplus(_ entries: [Entry], now: Date) -> [Entry] {
        var seen: Set<String> = [], out: [Entry] = []
        for (i, e) in entries.sorted(by: { $0.date > $1.date }).enumerated() where i > 0 {
            let age = now.timeIntervalSince(e.date), t = e.date.timeIntervalSince1970
            if age < 86400 { continue }
            if age > 90 * 86400 { out.append(e); continue }
            if !seen.insert(age < 7 * 86400 ? "h\(Int(t / 3600))" : "d\(Int(t / 86400))").inserted { out.append(e) }
        }
        return out
    }

    /// そのファイルから最後に残した状態
    public func latest(for file: URL) -> (Project, Date)? {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let all = dirs.filter { source($0) == file.path }
            .compactMap { UUID(uuidString: $0.lastPathComponent) }.flatMap(list).sorted { $0.date > $1.date }
        for e in all { if let p = try? load(e, from: file) { return (p, e.date) } }
        return nil
    }
}

extension Project {
    /// 写りの解析など、裏で書き足される情報の違いは数えない
    func isSameWork(as o: Project) -> Bool { withoutAnalysis == o.withoutAnalysis }

    private var withoutAnalysis: Project {
        var p = self
        // 保存すると日時は秒までになる
        p.createdAt = .distantPast
        p.formatVersion = Project.currentFormat
        for i in p.media.indices { let m = p.media[i]; p.media[i].score = nil; p.media[i].isUtility = nil; p.media[i].highlight = nil; p.media[i].focusX = nil; p.media[i].focusY = nil; p.media[i].beatMap = m.kind == .audio ? nil : m.beatMap; p.media[i].createdAt = nil }
        return p
    }

    /// 編集内容を表す短い印。読んでから書くまでに、ほかの編集が入っていないかを確かめるのに使う。
    public var workStamp: String {
        guard let d = try? ProjectFile.encode(withoutAnalysis) else { return "" }
        return SHA256.hash(data: d).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
