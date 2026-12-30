import Darwin
import Foundation

/// 開いている Koma とコマンドの通信。同じ利用者だけが使える、この Mac の中のソケットで 1 往復する。
public enum AgentLink {
    public struct Request: Codable, Sendable {
        public enum Action: String, Codable, Sendable { case status, project, apply, undo, redo, seek, play, pause, select, save, open }
        public var action: Action
        public var batch: AgentBatch?
        public var label: String?
        /// 読んだときの revision。違っていれば書き込まない。
        public var expect: String?
        public var isTrial: Bool?
        public var seconds: Double?
        public var clips: [String]?
        public var path: String?
        public init(_ action: Action) { self.action = action }
    }
    /// body は成功したときの JSON
    public struct Reply: Codable, Sendable {
        public var body: Data?
        public var failure: AgentFailure?
        public init(_ body: Data) { self.body = body }
        public init(_ failure: AgentFailure) { self.failure = failure }
    }

    static let limit = 256 << 20

    public static var socket: URL {
        if let p = ProcessInfo.processInfo.environment["KOMA_AGENT_SOCKET"], p.hasPrefix("/") { return URL(fileURLWithPath: p) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Koma/agent.sock")
    }

    private static func address<T>(_ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(url.path.utf8), room = MemoryLayout.size(ofValue: a.sun_path)
        guard bytes.count < room else { throw AgentFailure("socket_path", "ソケットの場所の名前が長すぎます: \(url.path)") }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }
    private static func open(timeout: Int) -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd >= 0 { ready(fd, timeout: timeout) }
        return fd
    }
    fileprivate static func ready(_ fd: Int32, timeout: Int) {
        var on: Int32 = 1, t = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    }

    // MARK: 送る・受ける（長さ 8 バイトのあとに本体）

    fileprivate static func write(_ fd: Int32, _ data: Data) -> Bool {
        var packet = withUnsafeBytes(of: UInt64(data.count).bigEndian) { Data($0) }; packet.append(data)
        return packet.withUnsafeBytes { b in
            var sent = 0
            while sent < b.count {
                let n = Darwin.write(fd, b.baseAddress! + sent, b.count - sent)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                sent += n
            }
            return true
        }
    }
    private static func read(_ fd: Int32, count: Int) -> Data? {
        var out = Data(), part = [UInt8](repeating: 0, count: min(count, 1 << 16))
        while out.count < count {
            let n = Darwin.read(fd, &part, min(part.count, count - out.count))
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            out.append(contentsOf: part[0..<n])
        }
        return out
    }
    fileprivate static func read(_ fd: Int32) -> Data? {
        guard let head = read(fd, count: 8) else { return nil }
        let size = head.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard size > 0, size <= UInt64(limit) else { return nil }
        return read(fd, count: Int(size))
    }

    // MARK: コマンド側

    /// 受け付けている Koma があれば true
    public static func isListening(_ url: URL = socket) -> Bool {
        let fd = open(timeout: 1); guard fd >= 0 else { return false }
        defer { close(fd) }
        return ((try? address(url) { connect(fd, $0, $1) }) ?? -1) == 0
    }

    public static func send(_ request: Request, to url: URL = socket) throws -> Data {
        let fd = open(timeout: 60)
        guard fd >= 0 else { throw AgentFailure("not_running", "ソケットを作れませんでした。") }
        defer { close(fd) }
        guard try address(url, { connect(fd, $0, $1) }) == 0 else {
            throw AgentFailure("not_running", "Koma が起動していないか、エージェントの受け付けが切れています。",
                               hint: "本人に、Koma で Command + K →「AI エージェント」の受け付けを入れてもらってください。画面を使わないなら、--live の代わりに .koma ファイルを指定できます。")
        }
        guard write(fd, try JSONEncoder().encode(request)), let d = read(fd) else { throw AgentFailure("no_reply", "Koma から返事がありませんでした。", hint: "操作が届いた可能性があります。inspect --live で確かめてから、やり直してください。") }
        let reply = try JSONDecoder().decode(Reply.self, from: d)
        if let f = reply.failure { throw f }
        return reply.body ?? Data("{}".utf8)
    }
}

/// アプリ側の受け口
public final class AgentServer: @unchecked Sendable {
    private let fd: Int32, url: URL, inode: UInt64
    private let accepting = DispatchQueue(label: "koma.agent.accept"), working = DispatchQueue(label: "koma.agent.work", attributes: .concurrent)
    private let source: DispatchSourceRead
    private let seats = DispatchSemaphore(value: 8)

    public init(at url: URL = AgentLink.socket, handle: @escaping @Sendable (AgentLink.Request) async -> AgentLink.Reply) throws {
        guard !AgentLink.isListening(url) else { throw AgentFailure("in_use", "別の Koma が受け付けています。") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // 前回の終わり方で残ったソケットだけを片付ける
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK else { throw AgentFailure("in_use", "同じ名前のファイルがあります: \(url.path)") }
            unlink(url.path)
        }
        let fd = try Self.listen(url)
        guard lstat(url.path, &info) == 0 else { close(fd); throw AgentFailure("socket", "受け付けを始められませんでした。") }
        self.fd = fd; self.url = url; inode = UInt64(info.st_ino)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: accepting)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [working, seats] in
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            var uid = uid_t.max, gid = gid_t.max
            guard getpeereid(c, &uid, &gid) == 0, uid == getuid(), seats.wait(timeout: .now()) == .success else { close(c); return }
            // 待ち受け側の設定を引き継いで、待たない読み書きにならないようにする
            _ = fcntl(c, F_SETFL, fcntl(c, F_GETFL) & ~O_NONBLOCK)
            AgentLink.ready(c, timeout: 10)
            working.async {
                func finish() { close(c); seats.signal() }
                guard let d = AgentLink.read(c) else { finish(); return }
                guard let request = try? JSONDecoder().decode(AgentLink.Request.self, from: d) else {
                    if let out = try? JSONEncoder().encode(AgentLink.Reply(AgentFailure("version_mismatch", "Koma とコマンドの版が合いません。", hint: "Koma.app の中の koma-cli を使ってください。"))) { _ = AgentLink.write(c, out) }
                    finish(); return
                }
                Task {
                    let reply = await handle(request)
                    working.async { if let out = try? JSONEncoder().encode(reply) { _ = AgentLink.write(c, out) }; finish() }
                }
            }
        }
        source.resume()
    }

    private static func listen(_ url: URL) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AgentFailure("socket", "受け付けを始められませんでした。") }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(url.path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { close(fd); throw AgentFailure("socket_path", "ソケットの場所の名前が長すぎます。") }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        // ほかの利用者が触れない状態にしてから、待ち受けを始める
        guard bound == 0, chmod(url.path, 0o600) == 0, Darwin.listen(fd, 8) == 0 else { close(fd); throw AgentFailure("socket", "受け付けを始められませんでした。\(String(cString: strerror(errno)))") }
        return fd
    }

    public func stop() {
        source.cancel()
        // 自分が作ったものだけを消す
        var info = stat()
        if lstat(url.path, &info) == 0, UInt64(info.st_ino) == inode { unlink(url.path) }
    }
}
