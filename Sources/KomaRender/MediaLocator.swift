import Foundation
import CryptoKit
import KomaCore

public enum FileIdentity {
    static func hex(_ hash: SHA256.Digest) -> String { hash.map { String(format:"%02x",$0) }.joined() }
    struct Stat: Equatable {
        let size: Int64
        let modified: Date
        let node: UInt64
        let volume: UInt64
        init(_ url: URL) throws {
            let a = try FileManager.default.attributesOfItem(atPath:url.path)
            guard url.isFileURL, (a[.type] as? FileAttributeType) == .typeRegular,
                  let n = a[.size] as? NSNumber, let date = a[.modificationDate] as? Date else {
                throw StudioError("「\(url.lastPathComponent)」は通常のファイルではありません。")
            }
            size = n.int64Value; modified = date
            node = (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            volume = (a[.systemNumber] as? NSNumber)?.uint64Value ?? 0
        }
        func recheck(_ file: URL) throws {
            guard try Stat(file) == self else { throw StudioError("処理中に「\(file.lastPathComponent)」が変わりました。") }
        }
    }
    public static func quick(_ url: URL) throws -> MediaFingerprint {
        let s = try Stat(url), width: Int64 = 64 * 1024
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var sum = SHA256()
        for offset in s.size <= width*3 ? [Int64(0)] : [0,(s.size-width)/2,s.size-width] {
            try file.seek(toOffset:UInt64(offset))
            var left = Int(s.size <= width*3 ? s.size : width)
            while left > 0 {
                guard let data = try file.read(upToCount:left), !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                sum.update(data:data); left -= data.count
            }
        }
        try s.recheck(url)
        let hash = hex(sum.finalize())
        return MediaFingerprint(bytes:s.size,sample:hash,sha256:s.size <= 3*width ? hash : nil)
    }
    /// One source read may feed more than one destination. Each destination is then independently reread.
    static func stream(_ url: URL, copies: [URL] = [], flag: MediaWork.Cancellation, update: (Int64)->Void = { _ in }) throws -> String {
        let s = try Stat(url), file = try FileHandle(forReadingFrom:url)
        var outputs: [FileHandle] = []
        defer { try? file.close(); for writer in outputs { try? writer.close() } }
        for u in copies {
            try Data().write(to:u,options:.withoutOverwriting)
            outputs.append(try FileHandle(forWritingTo:u))
        }
        var hash = SHA256(), count: Int64 = 0
        while count < s.size {
            try flag.check()
            try autoreleasepool {
                guard let data = try file.read(upToCount:2 * 1024 * 1024), !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                for writer in outputs { try writer.write(contentsOf:data) }
                count += Int64(data.count); hash.update(data:data); update(count)
            }
        }
        guard count == s.size else { throw CocoaError(.fileReadCorruptFile) }
        for writer in outputs { try writer.synchronize() }
        try s.recheck(url)
        return hex(hash.finalize())
    }
    public static func verified(_ url: URL, progress: @Sendable @escaping (Double)->Void = { _ in }) async throws -> MediaFingerprint {
        try await MediaWork.perform { flag in
            let s = try Stat(url)
            var identity = try quick(url)
            identity.sha256 = try stream(url,flag:flag) { progress(Double($0)/Double(max(1,s.size))) }
            try s.recheck(url)
            return identity
        }
    }
}

public struct MediaLink: Identifiable, Sendable {
    public enum Match: String, Sendable {
        case checksum = "全体一致", sample = "3 か所一致", legacy = "仕様一致・要確認", replacement = "内容が異なります"
        public var automatic: Bool { self == .checksum || self == .sample }
    }
    public let source: MediaItem
    public let candidates: [MediaItem]
    public let match: Match?
    public var id: UUID { source.id }
    public var automatic: Bool { match?.automatic == true && candidates.count == 1 }

    /// A replacement keeps the UUID, editorial choices and logged ranges. Old analysis cannot be reused for changed content.
    public func update(_ file: MediaItem, in p: inout Project) throws {
        guard let i = p.media.firstIndex(where:{ $0.id == id && $0.path == source.path }),
              candidates.contains(where:{ $0.id == file.id && $0.path == file.path }), !file.isMissing,
              compatible(file), let f = file.fingerprint, let now = try? FileIdentity.quick(file.url),
              f.bytes == now.bytes, f.sample == now.sample else { throw StudioError("素材が変わりました。もう一度候補を確認してください。") }
        var m = p.media[i]
        m.path = file.path; m.fingerprint = file.fingerprint
        m.width = file.width; m.height = file.height; m.orientation = file.orientation
        m.fps = file.fps; m.duration = file.duration; m.hasAudio = file.hasAudio
        if match?.automatic != true {
            m.score = nil; m.highlight = nil; m.isUtility = nil; m.focusX = nil; m.focusY = nil
            m.beatMap = nil; m.attachedProxy = nil
        }
        guard m.validLog else { throw StudioError("記録した範囲を収められない素材です。") }
        p.media[i] = m
    }
    private func compatible(_ file: MediaItem) -> Bool { Self.compatible(source,file) }
    static func compatible(_ m: MediaItem, _ file: MediaItem) -> Bool {
        m.kind == file.kind && (!m.hasAudio || file.hasAudio) &&
        (m.width <= 0 || file.width == m.width) && (m.height <= 0 || file.height == m.height) &&
        (m.duration == 0 || abs(file.duration - m.duration) < 0.002) &&
        (m.fps == 0 || abs(m.fps - file.fps) < 0.05)
    }
    public static func select(_ m: MediaItem, url: URL) async throws -> MediaLink {
        AssetStore.shared.forget(url.path)
        guard var file = await MediaImporter.item(url), compatible(m,file), let f = file.fingerprint else {
            throw StudioError("同じ種類・長さ・解像度・フレームレート・必要な音声を持つ素材を選んでください。")
        }
        var kind = Match.legacy
        if let saved = m.fingerprint {
            kind = .replacement
            if saved.sample == f.sample && saved.bytes == f.bytes {
                if let sha = saved.sha256 {
                    if f.sha256 == nil { file.fingerprint = try await FileIdentity.verified(url) }
                    if file.fingerprint?.sha256 == sha { kind = .checksum }
                } else { kind = .sample }
            }
        }
        return MediaLink(source:m,candidates:[file],match:kind)
    }

    public static func search(_ items: [MediaItem], in folder: URL, progress: @Sendable @escaping (Double)->Void = { _ in }) async throws -> [MediaLink] {
        let sizes = Set(items.compactMap { $0.fingerprint?.bytes })
        let names = Set(items.map { $0.url.lastPathComponent.lowercased() })
        let paths = try await MediaWork.perform { flag in
            var paths: [URL] = []
            let e = FileManager.default.enumerator(at:folder,includingPropertiesForKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey], options:[.skipsHiddenFiles,.skipsPackageDescendants])
            while let f = e?.nextObject() as? URL {
                try flag.check()
                guard let info = try? f.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true,
                      names.contains(f.lastPathComponent.lowercased()) || sizes.contains(Int64(info.fileSize ?? -1)),
                      MediaImporter.kind(f) != nil else { continue }
                paths.append(f.resolvingSymlinksInPath())
            }
            return paths.sorted { $0.path < $1.path }
        }
        var bySample: [String:[MediaItem]] = [:], byName: [String:[MediaItem]] = [:]
        let wanted = Set(items.compactMap { $0.fingerprint?.sample })
        let strong = Set(items.compactMap { $0.fingerprint?.sha256 != nil ? $0.fingerprint?.sample : nil })
        for (i,url) in paths.enumerated() {
            try Task.checkCancellation()
            defer { progress(Double(i+1)/Double(paths.count)) }
            let name = url.lastPathComponent.lowercased()
            guard let tag = try? FileIdentity.quick(url), wanted.contains(tag.sample) || names.contains(name) else { continue }
            AssetStore.shared.forget(url.path)
            guard var m = await MediaImporter.item(url), m.fingerprint?.sample == tag.sample else { continue }
            if strong.contains(tag.sample), tag.sha256 == nil { m.fingerprint = try await FileIdentity.verified(url) }
            bySample[tag.sample,default:[]].append(m); byName[name,default:[]].append(m)
        }
        try Task.checkCancellation()
        return items.map { m in
            if let a = m.fingerprint {
                let exact = (bySample[a.sample] ?? []).filter { file in
                    file.fingerprint?.bytes == a.bytes && (a.sha256 == nil || a.sha256 == file.fingerprint?.sha256) && compatible(m,file)
                }
                if !exact.isEmpty { return MediaLink(source:m,candidates:exact,match:a.sha256 == nil ? .sample : .checksum) }
            }
            let same = (byName[m.url.lastPathComponent.lowercased()] ?? []).filter { compatible(m,$0) }
            return MediaLink(source:m,candidates:same,match:same.isEmpty ? nil : m.fingerprint == nil ? .legacy : .replacement)
        }
    }
}
