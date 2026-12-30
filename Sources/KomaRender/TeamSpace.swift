import CryptoKit
import Darwin
import Foundation
import KomaCore

/// Local / shared-volume editing. Each revision is immutable. Locks are owned by
/// open file descriptors, never by the text in the human-readable owner record.
public struct TeamSpace: Sendable, Equatable {
    public struct Version: Codable, Sendable, Identifiable, Equatable {
        public let id, reel:UUID
        public let previous: UUID?
        public let index:Int
        public let title:String
        public let author:String
        public let note:String
        public let date:Date
        public let clips, duration:Int
        public let checksum:String
        public let copied, reused:Int64
    }
    public struct Message: Codable, Sendable, Identifiable, Equatable {
        public let id, reel, version:UUID
        public let frame:Int
        public let author, text:String
        public let date:Date
        public let kind:Marker.Kind?
    }
    public struct Board: Sendable {
        public let history:[Version]
        public let owner:String?
        public let messages:[Message]
    }
    private struct Format: Codable, Equatable, Sendable {
        let id:UUID
        let version:Int
        let width,height:Int,fps:FrameRate
    }
    private let format: Format
    public var id:UUID { format.id }
    public let root:URL
    public var dimensions:String { "\(format.width) × \(format.height) ・ \(format.fps) fps" }

    public static func create(_ p:Project,at folder:URL) throws -> TeamSpace {
        guard folder.isFileURL, folder.pathExtension.lowercased() == "komateam" else { throw StudioError("新しい .komateam フォルダーを指定してください。") }
        let stage = try DeliveryPath.prepare(folder,directory:true)
        defer { try? FileManager.default.removeItem(at:stage) }
        let meta = Format(id:UUID(),version:1,width:p.settings.width,height:p.settings.height,fps:p.fps)
        try JSONEncoder().encode(meta).write(to:stage.appendingPathComponent("Team.json"),options:.withoutOverwriting)
        for name in ["Media","LUT","Sequences","Notes"] {
            try FileManager.default.createDirectory(at:stage.appendingPathComponent(name),withIntermediateDirectories:false)
        }
        try DeliveryPath.finish(stage,to:folder)
        return try TeamSpace(folder)
    }
    public init(_ folder:URL) throws {
        guard folder.isFileURL else { throw StudioError("ローカルまたは共有ディスクのフォルダーを指定してください。") }
        root = folder.standardizedFileURL.resolvingSymlinksInPath()
        format = try Self.read(Format.self,root.appendingPathComponent("Team.json"))
        guard format.version == 1, (1...1000).contains(format.fps),(1...65536).contains(format.width),(1...65536).contains(format.height) else {
            throw StudioError("チームの設定またはバージョンが不正です。")
        }
        for name in ["Media","LUT","Sequences","Notes"] { _ = try safe(name) }
    }
    private func safe(_ name:String) throws -> URL {
        let directory = root.appendingPathComponent(name)
        guard directory.resolvingSymlinksInPath().path == directory.path,
              try directory.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true else {
            throw StudioError("チームの \(name) フォルダーがありません。")
        }
        return directory
    }
    private static func data(_ file:URL,_ max:Int64 = 64*1024) throws -> Data {
        guard try FileIdentity.Stat(file).size <= max else { throw StudioError("共有データが大きすぎます。") }
        return try Data(contentsOf:file)
    }
    private static func read<T:Decodable>(_ type:T.Type,_ file:URL) throws -> T {
        try JSONDecoder().decode(T.self,from:data(file))
    }
    private static func author(_ name:String) throws -> String {
        let author = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !author.isEmpty,author.utf8.count <= 250 else { throw StudioError("担当者名を入力してください。") }
        return author
    }
    public func compatible(_ p:Project) -> Bool {
        p.settings.width == format.width && p.settings.height == format.height && p.fps == format.fps
    }
    private func directory(_ key:UUID) throws -> URL { try safe("Sequences/"+key.uuidString) }
    private func revision(_ key:UUID,_ number:Int) throws -> URL {
        try directory(key).appendingPathComponent(String(format:"%08d.json",number))
    }
    private func history(_ key:UUID) throws -> [Version] {
        let folder = try directory(key)
        let files = try FileManager.default.contentsOfDirectory(atPath:folder.path).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted()
        guard files.count <= 100_000 else { throw StudioError("共有の版数が上限を超えました。") }
        var versions = [Version]()
        for (i,f) in files.enumerated() {
            let v = try Self.read(Version.self,folder.appendingPathComponent(f))
            guard f == String(format:"%08d.json",i+1),v.reel == key,v.index == i+1,v.previous == versions.last?.id,
                  (0...Int(Int32.max)).contains(v.duration),v.clips >= 0,v.clips <= 160000,v.checksum.count == 64 else {
                throw StudioError("共有履歴の順序または記録が壊れています。")
            }
            versions.append(v)
        }
        return versions.reversed()
    }
    public func list() throws -> [Version] {
        let folder = try safe("Sequences")
        return try FileManager.default.contentsOfDirectory(atPath:folder.path).compactMap { f -> Version? in
            guard let u = UUID(uuidString:f) else { return nil }
            return try history(u).first
        }.sorted { $0.date > $1.date }
    }
    public func board(_ key:UUID) throws -> Board {
        let log = try history(key)
        let lockFile = try directory(key).appendingPathComponent("edit.lock")
        let owner:String?
        if try !Self.locked(lockFile) { owner = nil }
        else { owner = (try? Self.read(String.self,directory(key).appendingPathComponent("author"))) ?? "ほかの編集者" }
        let folder = try safe("Notes")
        let files = try FileManager.default.contentsOfDirectory(atPath:folder.path)
            .filter { $0.hasPrefix(key.uuidString+"-") && $0.hasSuffix(".json") }
        let versions = Dictionary(log.map{($0.id,$0)},uniquingKeysWith:{ a,_ in a })
        var notes = [Message]()
        for f in files {
            let n = try Self.read(Message.self,folder.appendingPathComponent(f))
            guard n.reel == key, f == key.uuidString+"-"+n.id.uuidString+".json",
                  let v = versions[n.version],n.frame >= 0, n.frame <= v.duration else { throw StudioError("共有メッセージの時刻または宛先が不正です。") }
            notes.append(n)
        }
        notes.sort { $0.date > $1.date }
        return Board(history:log,owner:owner,messages:notes)
    }
    public func post(on version:Version,author:String,text:String,frame:Int,marker:Marker.Kind?) throws -> Message {
        let body = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !body.isEmpty,body.utf8.count < 8000,frame >= 0,frame <= version.duration,
              try Self.read(Version.self,revision(version.reel,version.index)) == version else {
            throw StudioError("共有する版・時刻・メッセージを確認してください。")
        }
        let note = try Message(id:UUID(),reel:version.reel,version:version.id,frame:frame,author:Self.author(author),text:body,date:Date(),kind:marker)
        let file = try safe("Notes").appendingPathComponent(version.reel.uuidString+"-"+note.id.uuidString+".json")
        let stage = file.deletingLastPathComponent().appendingPathComponent("."+note.id.uuidString)
        try JSONEncoder().encode(note).write(to:stage,options:.withoutOverwriting)
        defer { try? FileManager.default.removeItem(at:stage) }
        try FileManager.default.moveItem(at:stage,to:file)
        return note
    }

    // File-backed checkout stays held even while a tool sheet is closed.
    public final class Checkout: @unchecked Sendable {
        public let space:TeamSpace
        public let base:Version?
        public let author:String
        public let reel:UUID
        private let fd:Int32
        private var writing = false
        private let state = NSLock()
        fileprivate init(_ space:TeamSpace,_ reel:UUID,_ author:String,expect:Version?) throws {
            self.space = space; self.reel = reel; self.author = author
            let file = try space.directory(reel).appendingPathComponent("edit.lock")
            guard let descriptor = try TeamSpace.acquire(file) else {
                let name = (try? space.board(reel).owner) ?? "ほかの編集者"
                throw StudioError("\(name) が編集中です。確認用のコピーは開けます。")
            }
            do {
                let latest = try space.history(reel).first
                guard latest == expect else { throw StudioError("最新版が変わりました。更新してから取得してください。") }
                let owner = try space.directory(reel).appendingPathComponent("author")
                try JSONEncoder().encode(author).write(to:owner,options:.atomic)
                base = latest; fd = descriptor
            } catch { Darwin.close(descriptor); throw error }
        }
        deinit { _ = flock(fd,LOCK_UN); Darwin.close(fd) }
        private func validate() throws {
            var info = stat()
            let file = try space.directory(reel).appendingPathComponent("edit.lock")
            guard fstat(fd,&info) == 0, try FileIdentity.Stat(file).node == info.st_ino,
                  try TeamSpace(space.root) == space,try space.history(reel).first == base else {
                throw StudioError("保存先または最新版が変更されました。取得し直すか、新しいシーケンスとして共有してください。")
            }
            if let base {
                let data = try TeamSpace.data(space.file(base.id),256*1024*1024)
                guard FileIdentity.hex(SHA256.hash(data:data)) == base.checksum else { throw StudioError("取得した版が変更されています。保存を中止しました。") }
            }
        }
        public func commit(_ project:Project,note:String,progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> Version {
            guard state.withLock({ if writing { return false };writing = true;return true }) else { throw StudioError("保存処理中です。") }
            defer { state.withLock { writing = false } }
            guard space.compatible(project),note.utf8.count <= 8192,project.activeSequence.name.utf8.count < 1024,
                  project.activeSequence.clipCount <= 160000 else { throw StudioError("画面サイズ、fps、シーケンス名と変更メモを確認してください。") }
            return try await MediaWork.perform { [self] flag in
                try validate()
                let snapshot = try space.package(project,flag:flag,progress:progress)
                let id = UUID(), file = space.file(id)
                try snapshot.data.write(to:file,options:.withoutOverwriting)
                var published = false
                defer { if !published { try? FileManager.default.removeItem(at:file) } }
                try flag.check()
                let v = Version(id:id,reel:reel,previous:base?.id,index:(base?.index ?? 0)+1,title:project.activeSequence.name,
                                author:author,note:note,date:Date(),clips:project.activeSequence.clipCount,duration:project.duration,
                                checksum:FileIdentity.hex(SHA256.hash(data:snapshot.data)),copied:snapshot.copied,reused:snapshot.reused)
                guard try TeamSpace.data(file,256*1024*1024) == snapshot.data else { throw StudioError("共有した版を再読込できません。") }
                try validate()
                let final = try space.revision(reel,v.index)
                let stage = final.deletingLastPathComponent().appendingPathComponent("."+id.uuidString)
                try JSONEncoder().encode(v).write(to:stage,options:.withoutOverwriting)
                defer { try? FileManager.default.removeItem(at:stage) }
                try flag.check()
                try FileManager.default.moveItem(at:stage,to:final)
                published = true; progress(1)
                return v
            }
        }
    }
    private static func acquire(_ file:URL) throws -> Int32? {
        let fd = Darwin.open(file.path,O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW,mode_t(0o660))
        guard fd >= 0 else { throw StudioError("チームのロックファイルを開けません。") }
        if flock(fd,LOCK_EX | LOCK_NB) != 0 {
            let e = errno
            Darwin.close(fd)
            if e == EAGAIN || e == EWOULDBLOCK { return nil }
            throw StudioError("ファイルの排他制御に対応する共有ディスクを選択してください。")
        }
        return fd
    }
    private static func locked(_ file:URL) throws -> Bool {
        guard let fd = try acquire(file) else { return true }
        _ = flock(fd,LOCK_UN); Darwin.close(fd)
        return false
    }
    public func createReel(author:String) throws -> Checkout {
        let who = try Self.author(author), key = UUID()
        let folder = try safe("Sequences").appendingPathComponent(key.uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        return try Checkout(self,key,who,expect:nil)
    }
    public func checkout(_ latest:Version,author:String) throws -> Checkout {
        try Checkout(self,latest.reel,Self.author(author),expect:latest)
    }
    fileprivate func file(_ id:UUID) -> URL { root.appendingPathComponent(id.uuidString+".komasnapshot") }


    /// Keep only descendants of the chosen section. Shared revisions never include
    /// other local drafts, absolute paths, preview destinations or review threads.
    func scoped(_ original:Project) throws -> Project {
        try original.checkSequenceLinks()
        var p = original, todo = p.activeSequence.links, needed = Set<UUID>()
        let bank = Dictionary(original.sequences.map{($0.id,$0)},uniquingKeysWith:{ a,_ in a })
        while let key = todo.popLast() {
            guard needed.insert(key).inserted else { continue }
            guard let s = bank[key] else { throw StudioError("シーケンスの参照先が不明です。") }
            todo.append(contentsOf:s.links)
        }
        p.sequenceBank?.removeAll { !needed.contains($0.id) }
        p.sequenceKey = original.activeSequence.id; p.name = original.activeSequence.name; p.id = UUID()
        let used = p.allUsedMedia
        p.media.removeAll { !used.contains($0.id) }
        guard used == Set(p.media.map(\.id)) else { throw ProjectCollection.Failure.brokenReference }
        for i in p.media.indices { p.media[i].attachedProxy = nil; p.media[i].stackID = nil; p.media[i].isStackTop = nil }
        p.previewOptions = nil; p.review = nil; p.smartBins = nil; p.usesRelativePaths = true
        return p
    }
    private func package(_ project:Project,flag:MediaWork.Cancellation,progress:@Sendable (Double)->Void) throws -> (data:Data,copied:Int64,reused:Int64) {
        var p = try scoped(project)
        var paths = [String:URL](), originals = [String:FileIdentity.Stat]()
        try p.transformFilePaths { path,kind in
            guard path.hasPrefix("/") else { throw ProjectCollection.Failure.missing(path) }
            let url = URL(fileURLWithPath:path).resolvingSymlinksInPath()
            paths[kind+path] = url; originals[path] = try FileIdentity.Stat(url)
            return path
        }
        var copied:Int64 = 0, reused:Int64 = 0
        let total = max(1.0,originals.values.reduce(0.0){$0+Double($1.size)})
        var substitutions = [String:String](), fingerprints = [String:MediaFingerprint]()
        try p.transformFilePaths { path,kind in
            if let known = substitutions[kind+path] { return known }
            guard let u = paths[kind+path],let stat = originals[path] else { throw ProjectCollection.Failure.brokenReference }
            try flag.check()
            let prefix = Double(copied+reused)
            func step(_ k:Double,_ v:Int64) { progress(min(0.99,(prefix+(k*Double(stat.size)+Double(v))/3)/total)) }
            var tag = try FileIdentity.quick(u)
            let sha = try FileIdentity.stream(u,flag:flag) { step(0,$0) }
            tag.sha256 = sha; fingerprints[path] = tag
            let ext = u.pathExtension.lowercased()
            guard ext.utf8.count <= 20,ext.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter) }) else { throw StudioError("素材の拡張子を確認してください。") }
            let suffix = ext.isEmpty ? "" : "."+ext
            let folder = try safe(kind), file = folder.appendingPathComponent(sha+suffix)
            let fm = FileManager.default
            if !fm.fileExists(atPath:file.path) {
                let stage = folder.appendingPathComponent(".koma-"+UUID().uuidString)
                defer { try? fm.removeItem(at:stage) }
                guard try FileIdentity.stream(u,copies:[stage],flag:flag,update:{step(1,$0)}) == sha,
                      try FileIdentity.stream(stage,flag:flag,update:{step(2,$0)}) == sha else { throw ProjectCollection.Failure.changed(u.lastPathComponent) }
                try flag.check()
                do { try fm.moveItem(at:stage,to:file); copied += stat.size }
                catch {
                    guard fm.fileExists(atPath:file.path),try FileIdentity.stream(file,flag:flag) == sha else { throw error }
                    reused += stat.size
                }
            } else {
                guard try FileIdentity.stream(file,flag:flag,update:{step(2,$0)}) == sha else { throw StudioError("共有済みの素材が変わっています。管理者に確認してください。") }
                reused += stat.size
            }
            try stat.recheck(u)
            let result = "./"+kind+"/"+file.lastPathComponent
            substitutions[kind+path] = result
            return result
        }
        let byID = Dictionary(project.media.map{($0.id,$0)},uniquingKeysWith:{a,_ in a})
        for i in p.media.indices {
            guard let m = byID[p.media[i].id],let tag = fingerprints[m.path] else { continue }
            if let f = m.fingerprint {
                guard f.sample == tag.sample,f.bytes == tag.bytes,f.sha256 == nil || f.sha256 == tag.sha256 else {
                    throw ProjectCollection.Failure.changed(m.name)
                }
            }
            p.media[i].fingerprint = tag
        }
        let data = try ProjectFile.encode(p)
        guard data.count <= 256*1024*1024 else { throw StudioError("シーケンスが大きすぎます。別の章に分けてください。") }
        _ = try ProjectFile.decode(data)
        return (data,copied,reused)
    }

    public func fetch(_ version:Version,progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> Project {
        try await MediaWork.perform { flag in
            guard try TeamSpace(root) == self, try Self.read(Version.self,revision(version.reel,version.index)) == version else {
                throw StudioError("読み込む版が見つかりません。")
            }
            let data = try Self.data(file(version.id),256*1024*1024)
            guard FileIdentity.hex(SHA256.hash(data:data)) == version.checksum else { throw StudioError("共有した版の内容が変わっています。") }
            var p = try ProjectFile.decode(data)
            guard compatible(p),p.usesRelativePaths == true,p.previewOptions == nil,p.media.allSatisfy({$0.attachedProxy == nil}),
                  p.activeSequence.name == version.title,p.activeSequence.duration == version.duration else { throw ProjectFile.LoadError.unreadable }
            var checked = Set<String>()
            let total = Double(max(1,p.media.count))
            try p.transformFilePaths { path,kind in
                try flag.check()
                let prefix = "./"+kind+"/"
                let name = String(path.dropFirst(prefix.count))
                guard path.hasPrefix(prefix),DeliveryPath.safeName(name),name.utf8.count >= 64 else { throw ProjectFile.LoadError.unreadable }
                let target = try safe(kind).appendingPathComponent(name)
                guard target.resolvingSymlinksInPath().path == target.path else { throw ProjectFile.LoadError.unreadable }
                if checked.insert(path).inserted {
                    guard try FileIdentity.stream(target,flag:flag) == target.deletingPathExtension().lastPathComponent else {
                        throw StudioError("共有素材の照合に失敗しました。")
                    }
                    progress(min(0.99,Double(checked.count)/total))
                }
                return target.path
            }
            p.usesRelativePaths = nil
            try flag.check(); progress(1)
            return p
        }
    }
}

public extension Project {
    /// Import into a fresh local sequence, remapping link collisions and all
    /// alternative takes. The active edit and the user's existing media are retained.
    @discardableResult mutating func includeTeamRevision(_ source:Project,activate:Bool = true) throws -> UUID {
        guard source.fps == fps,source.settings.width == settings.width,source.settings.height == settings.height,
              sequences.count + source.sequences.count <= 256 else { throw StudioError("作品の画面サイズ、fps、シーケンス数を確認してください。") }
        var local = self
        var mediaMap = [UUID:UUID](), sequenceMap = [UUID:UUID]()
        var occupied = Set(media.map(\.id)), existing = Set(sequences.map(\.id))
        for var item in source.media {
            let key = item.id
            if let known = local.media.first(where:{ $0.id == key && $0.path == item.path && $0.fingerprint == item.fingerprint }) {
                mediaMap[key] = known.id; continue
            }
            if occupied.contains(key) { item.id = UUID() }
            occupied.insert(item.id)
            mediaMap[key] = item.id; local.media.append(item)
        }
        for s in source.sequences {
            let new = existing.contains(s.id) ? UUID() : s.id
            existing.insert(new); sequenceMap[s.id] = new
        }
        var rows = [FilmSequence]()
        for var s in source.sequences {
            guard let next = sequenceMap[s.id] else { throw ProjectFile.LoadError.unreadable }
            s.id = next
            for t in s.tracks.indices {
                for j in s.tracks[t].clips.indices {
                    var c = s.tracks[t].clips[j]
                    if let key = c.sequenceID {
                        guard let other = sequenceMap[key] else { throw ProjectFile.LoadError.unreadable }
                        c.content = .sequence(other)
                    }
                    if let key = c.mediaID {
                        guard let media = mediaMap[key] else { throw ProjectFile.LoadError.unreadable }
                        c.content = .media(media)
                    }
                    if let key = c.renderedVideo {
                        guard let media = mediaMap[key] else { throw ProjectFile.LoadError.unreadable }
                        c.renderedVideo = media
                    }
                    if var takes = c.takes {
                        for k in takes.indices {
                            guard let media = mediaMap[takes[k].media] else { throw ProjectFile.LoadError.unreadable }
                            takes[k].media = media
                        }
                        c.takes = takes
                    }
                    s.tracks[t].clips[j] = c
                }
            }
            rows.append(s)
        }
        guard let next = rows.first?.id else { throw ProjectFile.LoadError.unreadable }
        local.sequenceKey = local.activeSequence.id
        local.sequenceBank = (local.sequenceBank ?? []) + rows
        try local.checkSequenceLinks()
        if activate { try local.switchSequence(next) }
        self = local; return next
    }
}

