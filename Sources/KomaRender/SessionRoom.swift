import Foundation
import KomaCore

/// File transport for distributed recording. Each participant publishes an immutable package
/// under a new ID. No shared append, opening of project-specified paths, or network service.
public struct SessionRoom: Sendable, Equatable {
    public let directory: URL
    public let room: Room
    public struct Room: Codable, Equatable, Sendable {
        public let id: UUID
        public let title: String
        public let scheduled: Date?
        public let fps: FrameRate
    }
    public struct Package: Codable, Sendable, Identifiable, Equatable {
        public let room: UUID
        public let id: UUID
        public let person: String
        public let file: String
        public let began: Date
        public let marks: [Double]
        public let bytes: Int64
        public let checksum: String
        public var name: String { id.uuidString+".komatake" }
        func validate(for group:Room) throws {
            guard room == group.id, !person.isEmpty, person.utf8.count < 512, file.hasPrefix("Track."),
                  DeliveryPath.safeName(file), Self.supported.contains(String(file.dropFirst(6))),
                  began.timeIntervalSince1970.isFinite, abs(began.timeIntervalSince1970)<1e11,marks.count <= 10_000,
                  marks.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 604800 }),bytes > 0,
                  checksum.count == 64,checksum.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw StudioError("収録データを確認できませんでした。") }
        }
        static let supported = ["mov","mp4","m4v","wav","aiff","aif","m4a","caf","mp3","flac"]
    }
    private static func read<T:Decodable>(_ file:URL,as:T.Type) throws -> T {
        guard try FileIdentity.Stat(file).size <= 1024*1024 else { throw StudioError("収録情報が大きすぎます。") }
        return try JSONDecoder().decode(T.self,from:Data(contentsOf:file))
    }
    public static func create(in parent:URL,title:String,scheduled:Date?,fps:FrameRate) throws -> Self {
        let name = title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,name.utf8.count < 512,(1...1000).contains(fps) else { throw StudioError("短い収録名を指定してください。") }
        let root = parent.standardizedFileURL.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(ProjectCollection.clean(name)+".komaroom",isDirectory:true)
        let stage = try DeliveryPath.prepare(url,directory:true)
        defer { try? FileManager.default.removeItem(at:stage) }
        let group = Room(id:UUID(),title:name,scheduled:scheduled,fps:fps)
        try JSONEncoder().encode(group).write(to:stage.appendingPathComponent("Room.json"),options:.withoutOverwriting)
        try DeliveryPath.finish(stage,to:url)
        return Self(directory:url,room:group)
    }
    public static func open(_ folder:URL) throws -> Self {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard root.isFileURL,root.pathExtension.lowercased() == "komaroom" else { throw StudioError(".komaroom フォルダーを指定してください。") }
        let group = try read(root.appendingPathComponent("Room.json"),as:Room.self)
        guard (1...1000).contains(group.fps), !group.title.isEmpty,group.title.utf8.count < 512,
              abs(group.scheduled?.timeIntervalSince1970 ?? 0)<1e11 else { throw StudioError("収録フォルダーの情報を確認できません。") }
        return Self(directory:root,room:group)
    }
    private func package(_ folder:URL) throws -> Package {
        let root = folder.resolvingSymlinksInPath()
        guard try folder.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true,
              root.deletingLastPathComponent().path == directory.path,root.pathExtension == "komatake" else { throw StudioError("収録ファイルの場所が不正です。") }
        let info = try Self.read(root.appendingPathComponent("Take.json"),as:Package.self)
        try info.validate(for:room)
        guard folder.lastPathComponent == info.name, try FileIdentity.Stat(root.appendingPathComponent(info.file)).size == info.bytes else {
            throw StudioError("転送中のテイクか、収録情報と一致しないファイルがあります。")
        }
        return info
    }
    public func list() async throws -> (items:[Package],pending:[String]) {
        try await MediaWork.perform { flag in
            guard try Self.open(directory) == self else { throw StudioError("収録先を開き直してください。") }
            var items = [Package](),pending = [String]()
            let folders = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
            for f in folders where f.pathExtension == "komatake" {
                try flag.check()
                if let entry = try? package(f) { items.append(entry) }
                else { pending.append(f.lastPathComponent) }
            }
            return (items.sorted { $0.began < $1.began },pending)
        }
    }
    public func publish(_ take: SessionTake, progress: @escaping @Sendable (Double)->Void = { _ in }) async throws -> Package {
        guard try Self.open(directory) == self else { throw StudioError("収録先が変更されています。") }
        let url = take.item.url
        let ext = url.pathExtension.lowercased()
        guard Package.supported.contains(ext), take.item.kind != .photo else { throw StudioError("動画または音声ファイルを指定してください。") }
        let id = UUID()
        let target = directory.appendingPathComponent(id.uuidString+".komatake",isDirectory:true)
        let stage = try DeliveryPath.prepare(target,directory:true)
        defer { try? FileManager.default.removeItem(at:stage) }
        let info = try await MediaWork.perform { flag in
            let source = try FileIdentity.Stat(url)
            let base = "Track."+ext
            let copy = stage.appendingPathComponent(base)
            let hash = try FileIdentity.stream(url,copies:[copy],flag:flag) { progress(0.5*Double($0)/Double(max(1,source.size))) }
            let saved = try FileIdentity.stream(copy,flag:flag) { progress(0.5+0.5*Double($0)/Double(max(1,source.size))) }
            guard hash == saved, take.item.fingerprint?.sha256.map({ $0 == hash }) ?? true else { throw StudioError("共有先の検査でファイルの違いを検出しました。") }
            try source.recheck(url)
            let info = Package(room:room.id,id:id,person:take.person,file:base,began:take.began,marks:take.marks,bytes:source.size,checksum:hash)
            try info.validate(for:room)
            try JSONEncoder().encode(info).write(to:stage.appendingPathComponent("Take.json"),options:.withoutOverwriting)
            return info
        }
        try DeliveryPath.finish(stage,to:target)
        return info
    }
    public func receive(_ requested:Package,into local:URL,progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> SessionTake {
        guard try Self.open(directory) == self else { throw StudioError("収録フォルダーを選び直してください。") }
        let folder = directory.appendingPathComponent(requested.name)
        let info = try package(folder)
        guard info == requested else { throw StudioError("収録情報が更新されています。テイク一覧を更新してください。") }
        let root = local.standardizedFileURL.resolvingSymlinksInPath()
        guard root.path != directory.path,!root.path.hasPrefix(directory.path+"/") else { throw StudioError("収録フォルダーの外の受け取り先を選んでください。") }
        let target = root.appendingPathComponent(info.id.uuidString+"-"+info.file)
        let input = folder.appendingPathComponent(info.file)
        if FileManager.default.fileExists(atPath:target.path) {
            let found = try await FileIdentity.verified(target,progress:progress)
            guard found.sha256 == info.checksum else { throw StudioError("受け取り先に同名の異なるファイルがあります。別の場所を選んでください。") }
        } else {
            let staged = try DeliveryPath.prepare(target,directory:false)
            defer { try? FileManager.default.removeItem(at:staged) }
            try await MediaWork.perform { flag in
                let hash = try FileIdentity.stream(input,copies:[staged],flag:flag) { progress(0.5*Double($0)/Double(info.bytes)) }
                let written = try FileIdentity.stream(staged,flag:flag) { progress(0.5+0.5*Double($0)/Double(info.bytes)) }
                guard hash == info.checksum,hash == written else { throw StudioError("テイクの照合に失敗しました。同期後にもう一度受け取ってください。") }
            }
            try DeliveryPath.finish(staged,to:target)
        }
        guard var item = await MediaImporter.item(target), item.kind != .photo,
              let entry = await AssetStore.shared.load(target.path) else { throw StudioError("受け取ったテイクを再生できません。") }
        item.fingerprint?.sha256 = info.checksum
        item.name = info.person; item.bin = room.title; item.createdAt = info.began
        return SessionTake(person:info.person,item:item,began:info.began,tracks:entry.streams.count,marks:info.marks)
    }
}
