import Foundation
import KomaCore

/// 参照を残す「別のファイルに保存」とは別に、編集可能な作品と実体を同じフォルダーにまとめる。
public struct ProjectCollection: Sendable {
    public enum Failure: LocalizedError {
        case missing(String), changed(String), insufficientSpace, brokenReference, invalidDestination
        public var errorDescription: String? {
            switch self {
            case .missing(let name): "「\(name)」を読み込めません。元の素材や LUT の場所を確認してください。"
            case .changed(let name): "「\(name)」が途中で変更されました。もう一度やり直してください。"
            case .insufficientSpace: "保存先の空き容量が足りません。別の場所を選んでください。"
            case .invalidDestination: "保存先のフォルダーが見つかりません。接続と場所を確認してください。"
            case .brokenReference: "素材が登録されていないクリップがあります。素材をつなぎ直してください。"
            }
        }
    }

    public struct File: Sendable, Identifiable {
        public let source: URL
        public let bytes: Int64
        public let relative: String
        fileprivate let modified: Date
        public var id: String { relative }
    }
    public let files: [File]
    public let bytes: Int64
    public let title: String
    private let project: Project

    public static func prepare(_ original: Project, includeUnused: Bool = false) async throws -> Self {
        try await MediaWork.perform { token in
            var p = original
            let used = p.allUsedMedia
            guard used.isSubset(of: Set(p.media.map(\.id))) else { throw Failure.brokenReference }
            if !includeUnused {
                p.media.removeAll { !used.contains($0.id) }
                let heads = Set(p.media.filter { $0.isStackTop == true }.compactMap(\.stackID))
                for i in p.media.indices {
                    if let stack = p.media[i].stackID, !heads.contains(stack) {
                        p.media[i].stackID = nil; p.media[i].isStackTop = nil
                    }
                }
            }
            var files: [File] = [], names: [String: String] = [:]
            try p.transformFilePaths { path, kind in
                try token.check()
                let input = URL(fileURLWithPath: path)
                guard path.hasPrefix("/") else { throw Failure.missing(input.lastPathComponent) }
                let source = input.standardizedFileURL.resolvingSymlinksInPath()
                let key = kind + source.path
                if let target = names[key] { return target }
                let (size, modified) = try inspect(source)
                let number = String(format: "%04d", files.count+1)
                let ext = String(input.pathExtension.prefix(20))
                let suffix = ext.isEmpty ? "" : "." + ext
                let fileName = clean(input.deletingPathExtension().lastPathComponent)
                let relative = "\(kind)/\(number) \(fileName)" + suffix
                files.append(File(source: source, bytes: size, relative: relative, modified: modified))
                names[key] = "./" + relative
                return "./" + relative
            }
            // Proxy paths and automatic jobs belong to the original workstation.
            for i in p.media.indices { p.media[i].attachedProxy = nil }
            p.previewOptions = nil
            p.formatVersion = Project.currentFormat
            p.usesRelativePaths = true
            return Self(files: files, bytes: files.reduce(0) { $0 + $1.bytes }, title: clean(p.name), project: p)
        }
    }

    /// 既存フォルダーには書かず、全素材とプロジェクトの検査が完了した時だけフォルダーを公開する。
    public func write(into parent: URL, progress: @escaping @Sendable (Double, String) -> Void = { _,_ in }) async throws -> URL {
        try await MediaWork.perform { token in
            let fm = FileManager.default
            var isDirectory: ObjCBool = false
            guard parent.isFileURL, fm.fileExists(atPath: parent.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { throw Failure.invalidDestination }
            var project = self.project
            project.id = UUID()
            let folder = parent.appendingPathComponent(".koma-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            var complete = false
            defer { if !complete { try? fm.removeItem(at: folder) } }
            if let free = try? fm.attributesOfFileSystem(forPath: parent.path)[.systemFreeSize] as? NSNumber,
               free.int64Value < bytes { throw Failure.insufficientSpace }
            let total = Double(max(1,bytes)) * 2
            var completed = 0.0, lastProgress = -1.0
            var records = [CopyReceipt.Record](), hashes: [String:MediaFingerprint] = [:]
            for file in files {
                try token.check()
                let output = folder.appendingPathComponent(file.relative)
                try fm.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
                func update(_ position: Int64) {
                    let fraction = (completed+Double(position))/total
                    if fraction-lastProgress >= 0.002 || position == file.bytes {
                        lastProgress = fraction
                        progress(fraction*0.99,file.source.lastPathComponent)
                    }
                }
                try Self.checkUnchanged(file)
                let hash = try FileIdentity.stream(file.source,copies:[output],flag:token,update:update)
                completed += Double(file.bytes)
                guard try FileIdentity.stream(output,flag:token,update:update) == hash else { throw Failure.changed(file.relative) }
                completed += Double(file.bytes)
                records.append(.init(file:file.relative,size:file.bytes,sha256:hash))
                var tag = try FileIdentity.quick(output); tag.sha256 = hash
                hashes["./"+file.relative] = tag
            }
            for i in project.media.indices {
                guard let tag = hashes[project.media[i].path] else { continue }
                if let f = project.media[i].fingerprint,
                   f.sample != tag.sample || f.bytes != tag.bytes || (f.sha256 != nil && f.sha256 != tag.sha256) {
                    throw Failure.changed(project.media[i].name)
                }
                project.media[i].fingerprint = tag
            }
            try token.check()
            try CopyReceipt(date:Date(),files:records).save(in:folder)
            let projectFile = folder.appendingPathComponent(title + ".koma")
            try ProjectFile.save(project, to: projectFile)
            let check = try ProjectFile.load(projectFile)
            guard check.id == project.id, check.tracks.count == project.tracks.count,
                  check.media.count == project.media.count else { throw Failure.brokenReference }
            for item in files {
                try token.check()
                let copy = folder.appendingPathComponent(item.relative)
                guard try Self.inspect(copy).0 == item.bytes else { throw Failure.changed(item.source.lastPathComponent) }
                try Self.checkUnchanged(item)
            }
            var n = 1
            var destination: URL
            repeat {
                try token.check()
                let extra = n == 1 ? "" : " \(n)"
                destination = parent.appendingPathComponent(title + "・素材付き" + extra, isDirectory: true)
                n += 1
            } while fm.fileExists(atPath: destination.path)
            try fm.moveItem(at: folder, to: destination)
            complete = true
            progress(1, projectFile.lastPathComponent)
            return destination.appendingPathComponent(projectFile.lastPathComponent)
        }
    }

    static func clean(_ raw: String) -> String {
        let good = raw.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var result = ""
        for c in good {
            if result.utf8.count + String(c).utf8.count > 150 { break }
            result.append(c)
        }
        return result.isEmpty ? "Koma" : result
    }

    private static func inspect(_ file: URL) throws -> (Int64, Date) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber,
              let modified = attrs[.modificationDate] as? Date,
              FileManager.default.isReadableFile(atPath: file.path) else { throw Failure.missing(file.lastPathComponent) }
        return (size.int64Value, modified)
    }

    private static func checkUnchanged(_ file: File) throws {
        let (bytes, modified) = try inspect(file.source)
        guard bytes == file.bytes && modified == file.modified else { throw Failure.changed(file.source.lastPathComponent) }
    }
}
