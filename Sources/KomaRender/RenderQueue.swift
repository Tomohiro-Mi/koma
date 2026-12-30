import Darwin
import Foundation
import KomaCore

/// Each job owns an immutable project, recipe and source manifest. Only its small state file changes.
/// Workers acquire a non-blocking advisory lock, released by the OS even after a process crash.
public struct RenderQueue:Sendable {
    public enum Mode:String,Sendable,Codable { case local,shared }
    public enum State:String,Sendable,Codable,CaseIterable {
        case waiting="待機中",running="作成中",hold="保留",cancelled="中止",failed="エラー",done="完了"
    }
    public enum Command:Sendable { case pause,resume,cancel,earlier,later,remove,redirect(URL),acceptSources }
    public struct Ticket:Identifiable,Sendable,Codable,Equatable {
        public let id:UUID
        public let title:String
        public let format:OutputRecipe.Format
        public let directory:Bool
        public let created:Date
        public let frames:Int
        public let fps:FrameRate
        public let copiedBytes:Int64
        fileprivate var localPath:String?
        fileprivate var order:Double
        fileprivate var nonce:UUID?
        public fileprivate(set) var state:State = .waiting
        public fileprivate(set) var progress:Double = 0
        public fileprivate(set) var detail:String = ""
        public fileprivate(set) var machine:String = ""
        public fileprivate(set) var started:Date?
        public fileprivate(set) var ended:Date?
        public fileprivate(set) var attempts=0
        public var elapsed:Double { started.map { max(0,(ended ?? Date()).timeIntervalSince($0)) } ?? 0 }
        public var canRetry:Bool { [.hold,.failed,.cancelled].contains(state) }
    }
    public struct Snapshot:Sendable {
        public var tickets:[Ticket]
        public var unreadable:[String]
        public var waiting:Int { tickets.filter { $0.state == .waiting }.count }
    }
    private struct Stamp:Sendable,Codable,Equatable {
        let key:String
        let bytes:Int64
        let date:Int64?
    }
    private struct Envelope:Sendable,Codable {
        var mode:Mode
        var projectName:String
        var recipe:OutputRecipe
        var files:[Stamp]
    }
    public let root:URL
    public let mode:Mode
    public init(at root:URL,mode:Mode = .local) throws {
        guard root.isFileURL else { throw StudioError("書き込み可能なフォルダを選んでください。") }
        let dir=root.resolvingSymlinksInPath().standardizedFileURL
        let fm=FileManager.default
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:mode == .local ? [.posixPermissions:0o700] : nil)
        let marker=dir.appendingPathComponent(".koma-render-v1")
        let data=Data(("Koma "+mode.rawValue+"\n").utf8)
        if !fm.fileExists(atPath:marker.path) {
            do { try data.write(to:marker,options:.withoutOverwriting) }
            catch { if !fm.fileExists(atPath:marker.path) { throw error } }
        }
        guard try Self.read(marker,limit:80)==data else { throw StudioError("ローカルと共有キューは異なるフォルダに置いてください。") }
        self.root=dir;self.mode=mode
    }
    private static func read(_ file:URL,limit:Int) throws -> Data {
        let meta=try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard meta.isRegularFile==true,meta.isSymbolicLink != true,let size=meta.fileSize,size>0,size<=limit else { throw ProjectFile.LoadError.unreadable }
        return try Data(contentsOf:file,options:.mappedIfSafe)
    }
    private func folder(_ id:UUID) -> URL { root.appendingPathComponent(id.uuidString+".komarender",isDirectory:true) }
    private func safeFolder(_ id:UUID) throws -> URL {
        let f=folder(id)
        let info=try f.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard info.isDirectory==true,info.isSymbolicLink != true,f.resolvingSymlinksInPath().deletingLastPathComponent().path==root.path else {
            throw StudioError("キュー内のフォルダを確認してください。")
        }
        return f
    }
    public func destination(_ row:Ticket) -> URL {
        if mode == .local,let path=row.localPath { return URL(fileURLWithPath:path,isDirectory:row.directory) }
        return folder(row.id).appendingPathComponent(row.directory ? "Output" : "Output."+row.format.suffix,isDirectory:row.directory)
    }
    private func ticket(_ id:UUID) throws -> Ticket {
        let url=try safeFolder(id).appendingPathComponent("ticket.json")
        let row=try JSONDecoder().decode(Ticket.self,from:Self.read(url,limit:128*1024))
        guard row.id==id,row.order.isFinite,(0...1).contains(row.progress),row.attempts>=0,row.attempts<1000000,
              (1...1000).contains(row.fps),(1...Int(Int32.max)).contains(row.frames),
              mode == .shared ? row.localPath==nil : (row.localPath?.hasPrefix("/") == true) else { throw ProjectFile.LoadError.unreadable }
        return row
    }
    private func write(_ ticket:Ticket) throws {
        try JSONEncoder().encode(ticket).write(to:safeFolder(ticket.id).appendingPathComponent("ticket.json"),options:.atomic)
    }
    private func envelope(_ folder:URL) throws -> Envelope {
        let data=try Self.read(folder.appendingPathComponent("recipe.json"),limit:96*1024*1024)
        let job=try JSONDecoder().decode(Envelope.self,from:data)
        guard mode==job.mode,DeliveryPath.safeName(job.projectName),job.projectName.hasSuffix(".koma") else { throw ProjectFile.LoadError.unreadable }
        return job
    }

    private final class Lease:@unchecked Sendable {
        let fd:Int32
        init?(_ file:URL) throws {
            let descriptor=Darwin.open(file.path,O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW,mode_t(0o660))
            guard descriptor>=0 else { throw StudioError("キューの排他制御ファイルを開けません。") }
            if flock(descriptor,LOCK_EX | LOCK_NB) != 0 {
                let status=errno
                Darwin.close(descriptor)
                if status==EAGAIN || status==EWOULDBLOCK { return nil }
                throw StudioError("この場所では同時書き込みを防げません。排他ロックに対応したディスクを選んでください。")
            }
            fd=descriptor
        }
        deinit { _=flock(fd,LOCK_UN);Darwin.close(fd) }
    }
    private static func manifest(_ p:Project,scope:URL?) throws -> [Stamp] {
        var copy=p,found=[String:Stamp]()
        let fm=FileManager.default
        try copy.transformFilePaths { path,kind in
            guard path.hasPrefix("/"),!path.contains("\0") else { throw ProjectFile.LoadError.unreadable }
            let source=URL(fileURLWithPath:path).standardizedFileURL
            let resolved=source.resolvingSymlinksInPath()
            let key:String
            if let scope {
                let parent=scope.resolvingSymlinksInPath().appendingPathComponent(kind)
                guard source.path==resolved.path,resolved.deletingLastPathComponent().path==parent.path else {
                    throw StudioError("共有ジョブは同梱の素材と LUT だけを読み込めます。")
                }
                key=kind+"/"+resolved.lastPathComponent
            } else { key=path }
            if found[key]==nil {
                let info=try resolved.resourceValues(forKeys:[.isRegularFileKey,.contentModificationDateKey,.fileSizeKey])
                guard info.isRegularFile == true,let size=info.fileSize,let modified=info.contentModificationDate,fm.isReadableFile(atPath:resolved.path) else {
                    throw ProjectCollection.Failure.missing(resolved.lastPathComponent)
                }
                let stamp=Int64((modified.timeIntervalSince1970*1000).rounded())
                found[key]=Stamp(key:key,bytes:Int64(size),date:scope==nil ? stamp : nil)
            }
            return path
        }
        return found.values.sorted { $0.key<$1.key }
    }
    /// Restrict the snapshot to the active edit and nested sequences it actually references.
    public static func snapshot(_ project:Project) -> Project {
        var p=project
        var keep=Set(p.activeSequence.links)
        let book=p.sequenceBank ?? []
        for _ in 0..<12 {
            let n=keep.count
            for row in book where keep.contains(row.id) { keep.formUnion(row.links) }
            if n==keep.count { break }
        }
        p.sequenceBank=book.filter { keep.contains($0.id) }
        let ids=p.allUsedMedia
        p.media.removeAll { !ids.contains($0.id) }
        p.usesRelativePaths=nil
        return p
    }
    public func submit(_ project:Project,recipe:OutputRecipe,to output:URL? = nil,hold:Bool = false,
                       progress:@escaping @Sendable(Double)->Void = { _ in }) async throws -> Ticket {
        let p=Self.snapshot(project)
        try recipe.check(p)
        if mode == .local {
            guard let output,output.isFileURL,recipe.directory || output.pathExtension.lowercased()==recipe.format.suffix,
                  !FileManager.default.fileExists(atPath:output.path) else { throw StudioError("新しい出力先を選んでください。") }
            let key=output.standardizedFileURL.resolvingSymlinksInPath().path
            guard !(try list()).tickets.contains(where:{ [.waiting,.running,.hold].contains($0.state) && destination($0).standardizedFileURL.resolvingSymlinksInPath().path==key }) else { throw StudioError("同じ出力先のジョブがすでにあります。") }
        }
        let id=UUID(),fm=FileManager.default
        let stage=root.appendingPathComponent(".submit-\(id)",isDirectory:true)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:stage) }
        let sources=stage.appendingPathComponent("Sources",isDirectory:true)
        let file:URL
        var copied:Int64=0
        switch mode {
        case .local:
            try fm.createDirectory(at:sources,withIntermediateDirectories:false)
            file=sources.appendingPathComponent("Snapshot.koma")
            try ProjectFile.save(p,to:file)
        case .shared:
            let collection=try await ProjectCollection.prepare(p)
            copied=collection.bytes
            let package=try await collection.write(into:stage) { amount,_ in progress(amount*0.98) }
            try fm.moveItem(at:package.deletingLastPathComponent(),to:sources)
            file=sources.appendingPathComponent(package.lastPathComponent)
        }
        let snapshot=try ProjectFile.load(file)
        let manifest=try Self.manifest(snapshot,scope:mode == .shared ? sources : nil)
        let info=Envelope(mode:mode,projectName:file.lastPathComponent,recipe:recipe,files:manifest)
        let start=Date()
        let label=recipe.name.trimmingCharacters(in:.whitespacesAndNewlines)
        var ticket=Ticket(id:id,title:String((label.isEmpty ? p.name : label).prefix(200)),format:recipe.format,directory:recipe.directory,
            created:start,frames:recipe.settings.range?.count ?? p.duration,fps:p.fps,copiedBytes:copied,
            localPath:mode == .local ? output?.standardizedFileURL.path : nil,order:start.timeIntervalSince1970)
        if hold { ticket.state = .hold }
        try JSONEncoder().encode(ticket).write(to:stage.appendingPathComponent("ticket.json"),options:.withoutOverwriting)
        try JSONEncoder().encode(info).write(to:stage.appendingPathComponent("recipe.json"),options:.withoutOverwriting)
        try Task.checkCancellation()
        try fm.moveItem(at:stage,to:folder(id));progress(1)
        return ticket
    }

    public func list(includingRemoved:Bool=false) throws -> Snapshot {
        let files=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])
        var items=[Ticket](),bad=[String]()
        for file in files where file.pathExtension=="komarender" {
            do {
                guard let id=UUID(uuidString:file.deletingPathExtension().lastPathComponent) else { throw ProjectFile.LoadError.unreadable }
                if !includingRemoved && FileManager.default.fileExists(atPath:file.appendingPathComponent(".removed").path) { continue }
                var row=try ticket(id)
                // Recheck under the lease. A slow live worker retains its lock and is never stolen.
                if row.state == .running,let token=try Lease(file.appendingPathComponent(".worker")) {
                    defer { withExtendedLifetime(token) {} }
                    row=try ticket(id)
                    if row.state == .running {
                        row.state = .hold;row.nonce=nil;row.ended=Date()
                        row.detail="前回の処理が中断されました。保存先を確認してから再開できます。"
                        try write(row)
                    }
                }
                items.append(row)
            } catch { bad.append(file.lastPathComponent) }
        }
        items.sort { $0.order==$1.order ? $0.id.uuidString < $1.id.uuidString : $0.order<$1.order }
        return Snapshot(tickets:items,unreadable:bad)
    }

    private func source(_ id:UUID,checkChanges:Bool=true) throws -> (Project,Envelope) {
        let job=try safeFolder(id)
        let envelope=try envelope(job)
        let sources=job.appendingPathComponent("Sources",isDirectory:true)
        guard sources.resolvingSymlinksInPath().path==sources.path else { throw ProjectFile.LoadError.unreadable }
        let file=sources.appendingPathComponent(envelope.projectName)
        let data=try Self.read(file,limit:512*1024*1024)
        if mode == .shared {
            var raw=try ProjectFile.decode(data)
            guard raw.usesRelativePaths == true, raw.previewOptions == nil, raw.media.allSatisfy({ $0.attachedProxy == nil }) else { throw ProjectFile.LoadError.unreadable }
            try raw.transformFilePaths { path,kind in
                guard path.hasPrefix("./"+kind+"/"),!path.contains("\0") else { throw ProjectFile.LoadError.unreadable }
                return path
            }
        }
        let project=try ProjectFile.load(file)
        let stamps=try Self.manifest(project,scope:mode == .shared ? sources : nil)
        if checkChanges && stamps != envelope.files {
            throw StudioError("登録後に素材が変わりました。内容を確認し、登録し直してください。")
        }
        return (project,envelope)
    }
    public func recipe(_ id:UUID) throws -> OutputRecipe { try envelope(safeFolder(id)).recipe }
    public func control(_ id:UUID,_ command:Command) throws {
        let path=try safeFolder(id)
        guard let lock=try Lease(path.appendingPathComponent(".worker")) else {
            let request:String
            switch command {
            case .pause:request="hold"
            case .cancel:request="cancel"
            default:throw StudioError("ほかの処理がジョブを使用中です。")
            }
            guard let nonce=try ticket(id).nonce else { throw StudioError("状態が変わりました。もう一度確認してください。") }
            try Data(request.utf8).write(to:path.appendingPathComponent("stop-\(nonce)"),options:.atomic)
            return
        }
        defer { withExtendedLifetime(lock) {} }
        var row=try ticket(id)
        switch command {
        case .pause:
            guard [.waiting,.running].contains(row.state) else { return }
            row.state = .hold;row.detail="処理を保留しました。"
        case .resume:
            guard row.canRetry else { throw StudioError("保留・中止・エラーのジョブを選んでください。") }
            guard !FileManager.default.fileExists(atPath:destination(row).path) else { throw StudioError("すでに出力があります。保存先を確認してください。") }
            row.state = .waiting;row.progress=0;row.detail="";row.started=nil;row.ended=nil;row.machine=""
        case .cancel:
            guard row.state != .done else { return }
            row.state = .cancelled;row.detail="中止しました。";row.ended=Date()
        case .earlier,.later:
            let sequence=try list().tickets.filter { $0.state == .waiting || $0.state == .hold }
            guard let i=sequence.firstIndex(where:{ $0.id==id }) else { return }
            if case .earlier=command,i>0 {
                row.order=i>1 ? (sequence[i-2].order+sequence[i-1].order)*0.5 : sequence[0].order-1
            } else if case .later=command,i+1<sequence.count {
                row.order=i+2<sequence.count ? (sequence[i+1].order+sequence[i+2].order)*0.5 : sequence[i+1].order+1
            }
        case .remove:
            guard row.state != .running else { throw StudioError("先に中止してください。") }
            // This never removes a delivered movie or somebody else's copy of the sources.
            try Data("archived\n".utf8).write(to:path.appendingPathComponent(".removed"),options:.atomic)
            return
        case .redirect(let url):
            guard mode == .local,row.state != .done,url.isFileURL,row.directory || url.pathExtension.lowercased()==row.format.suffix,
                  !FileManager.default.fileExists(atPath:url.path) else { throw StudioError("新しい保存先を選んでください。") }
            row.localPath=url.standardizedFileURL.path
        case .acceptSources:
            guard mode == .local,row.canRetry else { throw StudioError("ローカルで停止しているジョブを選んでください。") }
            let (p,original)=try source(id,checkChanges:false)
            var next=original
            next.files=try Self.manifest(p,scope:nil)
            try JSONEncoder().encode(next).write(to:path.appendingPathComponent("recipe.json"),options:.atomic)
            row.detail="現在の素材を再登録しました。"
        }
        row.nonce=nil;try write(row)
    }

    private final class Pulse:@unchecked Sendable {
        private let lock=NSLock()
        private var fraction:Double=0
        private var message=""
        func note(_ text:String) { lock.withLock { message=String(text.prefix(300)) } }
        func update(_ f:Double) { if f.isFinite { lock.withLock { fraction=max(fraction,min(f,0.999)) } } }
        func values() -> (Double,String) { lock.withLock { (fraction,message) } }
    }
    public typealias Status = @Sendable(Ticket)->Void

    /// Acquire one waiting job. The queue has no listener, network service or implicit startup.
    @discardableResult public func workOne(machine:String,only:UUID? = nil,status:@escaping Status = { _ in }) async throws -> Ticket? {
        let rows=try list().tickets
        for candidate in rows where candidate.state == .waiting && (only == nil || only == candidate.id) {
            try Task.checkCancellation()
            let path=try safeFolder(candidate.id)
            guard let lease=try Lease(path.appendingPathComponent(".worker")) else { continue }
            defer { withExtendedLifetime(lease) {} }
            var row=try ticket(candidate.id)
            guard row.state == .waiting,!FileManager.default.fileExists(atPath:path.appendingPathComponent(".removed").path) else { continue }
            let nonce=UUID()
            row.machine=String(machine.prefix(128));row.nonce=nonce;row.state = .running;row.started=Date();row.ended=nil;row.attempts+=1
            row.detail="素材を確認しています";row.progress=0
            try write(row);status(row)
            let stop=path.appendingPathComponent("stop-\(nonce)")
            let progress=Pulse(),snapshot=row
            let target=destination(row)
            let fm=FileManager.default
            let temp=target.deletingLastPathComponent().appendingPathComponent(".koma-queue-\(nonce)",isDirectory:true)
            let output=temp.appendingPathComponent(row.directory ? "Result" : "Result."+row.format.suffix,isDirectory:row.directory)
            var created=false
            defer {
                if created { try? fm.removeItem(at:temp) }
                try? fm.removeItem(at:stop)
            }
            do {
                guard !fm.fileExists(atPath:target.path) else { throw StudioError("同名の出力がすでにあります。上書きはしません。") }
                try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                created=true
                let worker=Task.detached(priority:.utility) {
                    let (project,job)=try self.source(snapshot.id)
                    guard job.recipe.format==snapshot.format,job.recipe.directory==snapshot.directory else { throw ProjectFile.LoadError.unreadable }
                    try Task.checkCancellation()
                    try await job.recipe.write(project,to:output,note:{ progress.note($0) },progress:{ progress.update($0) })
                    try Task.checkCancellation()
                    let sources=path.appendingPathComponent("Sources",isDirectory:true)
                    guard try Self.manifest(project,scope:self.mode == .shared ? sources : nil)==job.files else {
                        throw StudioError("処理中に元の素材が変わりました。")
                    }
                }
                let monitor=Task.detached(priority:.utility) {
                    var last=snapshot
                    while !Task.isCancelled {
                        do { try await Task.sleep(for:.milliseconds(350)) } catch { break }
                        if fm.fileExists(atPath:stop.path) { worker.cancel();break }
                        do {
                            guard try self.ticket(last.id).nonce==nonce else { worker.cancel();break }
                            let (f,note)=progress.values()
                            if abs(last.progress-f)>=0.002 || last.detail != note {
                                last.progress=f;last.detail=note
                                try self.write(last);status(last)
                            }
                        } catch { worker.cancel();break }
                    }
                }
                let result=await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
                monitor.cancel();await monitor.value
                try result.get()
                try Task.checkCancellation()
                guard try ticket(row.id).nonce==nonce,!fm.fileExists(atPath:stop.path) else { throw CancellationError() }
                try DeliveryPath.finish(output,to:target)
                row.progress=1;row.state = .done;row.detail="完了"
            } catch {
                let command=try? String(decoding:Self.read(stop,limit:16),as:UTF8.self)
                row.progress=progress.values().0
                if command=="cancel" { row.state = .cancelled;row.detail="中止しました。" }
                else if command=="hold" || Task.isCancelled || error is CancellationError {
                    row.state = .hold;row.detail="処理を保留しました。再開時はこのジョブの先頭から作成します。"
                } else {
                    row.state = .failed
                    row.detail=String(error.localizedDescription.replacingOccurrences(of:root.path,with:"キュー").prefix(700))
                }
            }
            guard try ticket(row.id).nonce==nonce else { throw StudioError("キューの担当が変更されました。") }
            row.ended=Date();row.nonce=nil;try write(row);status(row)
            return row
        }
        return nil
    }
}
