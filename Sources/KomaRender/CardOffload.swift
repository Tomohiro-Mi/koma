import Foundation
import KomaCore

/// Copy complete camera folders, including ordinary sidecars and otherwise unsupported recordings.
/// No source paths or volume names are needed to verify a receipt on another machine.
public struct CopyReceipt: Codable, Equatable, Sendable {
    public struct Record: Codable, Equatable, Sendable {
        public let file: String
        public let size: Int64
        public let sha256: String
        var valid: Bool {
            !file.hasPrefix("/") && !file.contains("\0") &&
            !file.split(separator:"/",omittingEmptySubsequences:false).contains(where:{ $0 == "." || $0 == ".." || $0.isEmpty }) &&
            size >= 0 && sha256.count == 64 && sha256.allSatisfy { $0.isASCII && $0.isHexDigit }
        }
    }
    public static let filename = "Koma-checksums.json"
    public let date: Date
    public let files: [Record]
    public var byteCount: Int64 { files.reduce(0) { $0 + $1.size } }
    func save(in root: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        guard data.count <= 128*1024*1024 else { throw StudioError("照合表が 128 MB を超えます。小分けにしてください。") }
        try data.write(to:root.appendingPathComponent(Self.filename),options:.withoutOverwriting)
    }
    public static func verify(in folder: URL, progress: @Sendable @escaping (Double)->Void = { _ in }) async throws -> Self {
        try await MediaWork.perform { flag in
            let root = folder.standardizedFileURL.resolvingSymlinksInPath()
            let manifest = root.appendingPathComponent(filename)
            guard try FileIdentity.Stat(manifest).size <= 128*1024*1024 else { throw StudioError("大きすぎる照合表です。") }
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            let r = try decoder.decode(Self.self,from:Data(contentsOf:manifest))
            guard Set(r.files.map(\.file)).count == r.files.count, r.files.allSatisfy(\.valid) else { throw StudioError("照合表に重複または無効なパスがあります。") }
            var total: Int64 = 0
            for record in r.files {
                guard record.size <= Int64.max-total else { throw StudioError("照合表の容量が不正です。") }
                total += record.size
            }
            var done: Int64 = 0
            for record in r.files {
                try flag.check()
                let file = root.appendingPathComponent(record.file)
                guard file.resolvingSymlinksInPath().path == file.path, file.path.hasPrefix(root.path + "/"),
                      (try? FileIdentity.Stat(file).size) == record.size else { throw StudioError("「\(record.file)」がないか、容量が違います。") }
                let hash = try FileIdentity.stream(file,flag:flag) { read in progress(Double(done+read)/Double(max(1,total))) }
                guard hash == record.sha256 else { throw StudioError("「\(record.file)」の SHA-256 が一致しません。") }
                done += record.size
            }
            progress(1)
            return r
        }
    }
}

public enum CardOffload {
    public struct Result: Sendable {
        public let folders: [URL]
        public let receipt: CopyReceipt
        public let sameVolume: Bool
    }
    struct File {
        let path: String
        let source: URL
        let stat: FileIdentity.Stat
    }
    static func list(_ root: URL, flag: MediaWork.Cancellation) throws -> [File] {
        var error: Error?
        let fm = FileManager.default
        guard let walker = fm.enumerator(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],
                                         options:[.skipsHiddenFiles],errorHandler:{ _,e in error = e; return false }) else {
            throw StudioError("カードの内容を取得できません。")
        }
        var files: [File] = []
        while let file = walker.nextObject() as? URL {
            try flag.check()
            let v = try file.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            let real = file.resolvingSymlinksInPath()
            guard v.isSymbolicLink != true, real.path.hasPrefix(root.path + "/") else {
                throw StudioError("「\(file.lastPathComponent)」はリンクです。実体のあるフォルダーを指定してください。")
            }
            if v.isDirectory == true { continue }
            files.append(File(path:"Originals/"+String(real.path.dropFirst(root.path.count+1)),source:real,stat:try FileIdentity.Stat(real)))
            guard files.count <= 200_000 else { throw StudioError("20 万ファイルを超えます。フォルダーを分けてください。") }
        }
        if let error { throw error }
        guard !files.isEmpty else { throw StudioError("カードにコピーできるファイルがありません。") }
        return files.sorted { $0.path < $1.path }
    }
    public static func copy(_ directory: URL, into destinations: [URL], named name: String,
                            progress: @Sendable @escaping (Double)->Void = { _ in }) async throws -> Result {
        try await MediaWork.perform { flag in
            let root = directory.standardizedFileURL.resolvingSymlinksInPath()
            let parents = destinations.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
            let fm = FileManager.default
            let title = ProjectCollection.clean(name)
            guard (1...2).contains(parents.count), !name.isEmpty, Set(parents.map(\.path)).count == parents.count,
                  root.isFileURL, root.path != "/", try root.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true,
                  parents.allSatisfy({ $0.isFileURL && $0.path != root.path && !$0.path.hasPrefix(root.path + "/") }) else {
                throw StudioError("元のカードの外にある保存先を 1 か所か 2 か所、別々に指定してください。")
            }
            let targets = parents.map { $0.appendingPathComponent(title,isDirectory:true) }
            guard !targets.contains(where:{ fm.fileExists(atPath:$0.path) }) else { throw StudioError("同名の項目があります。新しいカード名にしてください。") }
            let sources = try list(root,flag:flag)
            let volumeIDs = try parents.map { (try fm.attributesOfItem(atPath:$0.path)[.systemNumber] as? NSNumber)?.uint64Value }
            let sameVolume = parents.count == 2 && volumeIDs.first! == volumeIDs.last!
            var bytes: Int64 = 0
            for f in sources {
                guard f.stat.size <= Int64.max/3 - bytes else { throw StudioError("カードが大きすぎます。") }
                bytes += f.stat.size
            }
            var temps: [URL] = []
            defer { for temp in temps { try? fm.removeItem(at:temp) } }
            for parent in parents {
                let attrs = try fm.attributesOfFileSystem(forPath:parent.path)
                if let free = attrs[.systemFreeSize] as? NSNumber, free.int64Value < bytes * (sameVolume ? 2 : 1) {
                    throw ProjectCollection.Failure.insufficientSpace
                }
                let temp = parent.appendingPathComponent(".koma-card-\(UUID().uuidString)",isDirectory:true)
                try fm.createDirectory(at:temp,withIntermediateDirectories:false)
                temps.append(temp)
            }
            var done: Int64 = 0, reported = -1.0
            func update(_ n: Int64) {
                let value = Double(done+n)/Double(max(1,bytes)*Int64(1+temps.count))
                if value - reported >= 0.001 { reported = value; progress(value*0.995) }
            }
            var records: [CopyReceipt.Record] = []
            for f in sources {
                try flag.check(); try f.stat.recheck(f.source)
                let copies = temps.map { $0.appendingPathComponent(f.path) }
                for u in copies { try fm.createDirectory(at:u.deletingLastPathComponent(),withIntermediateDirectories:true) }
                let check = try FileIdentity.stream(f.source,copies:copies,flag:flag,update:update)
                done += f.stat.size
                for u in copies {
                    guard try FileIdentity.stream(u,flag:flag,update:update) == check else { throw StudioError("「\(f.path)」のコピー後の照合に失敗しました。") }
                    try fm.setAttributes([.modificationDate:f.stat.modified],ofItemAtPath:u.path)
                    done += f.stat.size
                }
                records.append(CopyReceipt.Record(file:f.path,size:f.stat.size,sha256:check))
            }
            let receipt = CopyReceipt(date:Date(),files:records)
            for temp in temps { try receipt.save(in:temp) }
            let end = try list(root,flag:flag)
            guard sources.count == end.count, zip(sources,end).allSatisfy({ $0.path == $1.path && $0.stat == $1.stat }) else {
                throw StudioError("コピー中に元のカードが変わりました。収録完了後にもう一度お試しください。")
            }
            try flag.check()
            var published: [String] = []
            for (temp,target) in zip(temps,targets) {
                do { try fm.moveItem(at:temp,to:target); published.append(target.path) }
                catch {
                    if !published.isEmpty { throw StudioError("最初のコピーは照合済みです。\(published[0])\n2 つ目の保存に失敗しました。\(error.localizedDescription)") }
                    throw error
                }
            }
            progress(1)
            return Result(folders:targets,receipt:receipt,sameVolume:sameVolume)
        }
    }
}
