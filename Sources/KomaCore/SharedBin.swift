import Foundation

/// 共有フォルダー用ビン。編集権の取得に排他的なファイル作成を使い、読み手は常に確定版を受け取る。
public struct SharedBin: Codable, Sendable, Equatable {
    public let id: UUID
    public var name:String
    public var items:[MediaItem]
    public var revision:Int
    public var modifiedBy:String
    public init(name:String,items:[MediaItem],author:String) {
        id = UUID(); self.name = name; self.items = items; revision = 1; modifiedBy = author
    }
    public static func read(_ file:URL) throws -> Self {
        guard file.pathExtension.lowercased() == "komabin" else { throw StudioError(".komabin を開いてください。") }
        let data = try Data(contentsOf:file,options:.mappedIfSafe)
        guard data.count < 64*1024*1024 else { throw StudioError("共有ビンが大きすぎます。") }
        let bin = try JSONDecoder().decode(Self.self,from:data)
        try bin.validate()
        return bin
    }
    func validate() throws {
        guard revision > 0, revision < 1_000_000_000, items.count < 100_000, !name.isEmpty,
              Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ $0.validLog && $0.path.hasPrefix("/") && !$0.path.hasPrefix("//") && !$0.path.contains("\0") && (0...2_000_000).contains($0.duration) })
        else { throw StudioError("ビンにはローカル素材の参照だけを入れてください。") }
    }
    public func create(at file:URL) throws {
        try validate()
        guard file.pathExtension.lowercased() == "komabin", file.isFileURL else { throw StudioError("新しい .komabin を指定してください。") }
        let data = try JSONEncoder().encode(self)
        guard data.count < 64*1024*1024 else { throw StudioError("共有ビンが大きすぎます。") }
        try data.write(to:file,options:.withoutOverwriting)
    }
    private struct Owner:Codable { let id:UUID; let name:String }
    public struct Lease: Sendable {
        public let file:URL
        public let author:String
        fileprivate let token:Data
        fileprivate var flag:URL { file.appendingPathExtension("writing") }
        private func check() throws {
            guard (try? Data(contentsOf:flag)) == token else { throw StudioError("編集権が変わりました。ビンを開き直してください。") }
        }
        public func release() throws { try check(); try FileManager.default.removeItem(at:flag) }
        public func update(_ bin:SharedBin, with items:[MediaItem]) throws -> SharedBin {
            try check()
            return try ProjectRevision.coordinated(file) { actual in
                let other = try SharedBin.read(actual)
                guard other.id == bin.id && other.revision == bin.revision && other == bin else { throw StudioError("ビンが更新されました。読み直してから操作してください。") }
                var next = bin
                next.revision += 1; next.modifiedBy = author; next.items = items
                try next.validate()
                let data = try JSONEncoder().encode(next)
                guard data.count < 64*1024*1024 else { throw StudioError("共有ビンが大きすぎます。") }
                try check()
                try data.write(to:actual,options:.atomic)
                return next
            }
        }
    }
    public static func owner(_ url:URL) -> String? {
        let flag = url.resolvingSymlinksInPath().appendingPathExtension("writing")
        guard FileManager.default.fileExists(atPath:flag.path) else { return nil }
        return (try? JSONDecoder().decode(Owner.self,from:Data(contentsOf:flag)).name) ?? "ほかの編集者"
    }
    public static func lock(_ url:URL,as name:String) throws -> Lease {
        let actual = url.resolvingSymlinksInPath()
        let who = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !who.isEmpty && who.count <= 128 else { throw StudioError("名前を入力してください。") }
        _ = try read(actual)
        let lease = Lease(file:actual,author:who,token:try JSONEncoder().encode(Owner(id:UUID(),name:who)))
        do { try lease.token.write(to:lease.flag,options:.withoutOverwriting) }
        catch {
            if let busy = owner(actual) { throw StudioError("\(busy) さんが編集中です。読み取りのみで開けます。") }
            throw error
        }
        return lease
    }
}

private struct BinRange:Hashable {
    let path:String
    let start,end:Double?
    init(_ m:MediaItem) { path = m.path; start = m.useFrom; end = m.useTo }
}

public extension Project {
    @discardableResult mutating func include(_ bin:SharedBin) -> Int {
        var count = 0
        var used = Set(media.map(\.id))
        var ranges = Set(media.map(BinRange.init))
        for var item in bin.items {
            guard ranges.insert(BinRange(item)).inserted else { continue }
            if !used.insert(item.id).inserted { item.id = UUID(); used.insert(item.id) }
            item.bin = bin.name; item.stackID = nil; item.isStackTop = nil
            media.append(item); count += 1
        }
        return count
    }
}
