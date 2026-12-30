import Foundation
import Network

/// 長さ 4 バイト、種類 1 バイト、本体の順に流す。種類は JSON か、再生画面の JPEG。
public final class RemoteChannel: @unchecked Sendable {
    public enum Packet: Sendable { case message(Data), picture(Data) }
    public enum State: Equatable, Sendable { case waiting(String), ready, closed(String?) }
    public static let limit = 16 << 20

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let limit: Int
    private var receive: (@MainActor (Packet) -> Void)?
    private var state: (@MainActor (State) -> Void)?
    private var isClosed = false
    /// 送り終えていない画像があるうちは次を送らず、操作の返事を遅らせない
    private var isSendingPicture = false

    /// limit は相手から受け取る 1 件の上限
    public init(_ connection: NWConnection, limit: Int = RemoteChannel.limit) {
        self.connection = connection; self.limit = limit
        queue = DispatchQueue(label: "koma.remote.channel", qos: .userInteractive)
    }

    public func start(state: @escaping @MainActor (State) -> Void, receive: @escaping @MainActor (Packet) -> Void) {
        queue.async { [self] in
            self.state = state; self.receive = receive
            connection.stateUpdateHandler = { [weak self] s in
                guard let self else { return }
                switch s {
                case .ready: self.tell(.ready); self.header()
                case .waiting(let e): self.tell(.waiting(e.localizedDescription))
                case .failed(let e): self.finish(e.localizedDescription)
                case .cancelled: self.finish(nil)
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }
    private func tell(_ s: State) { guard let state else { return }; DispatchQueue.main.async { MainActor.assumeIsolated { state(s) } } }
    private func finish(_ why: String?) {
        guard !isClosed else { return }
        isClosed = true; tell(.closed(why)); receive = nil; state = nil
        connection.stateUpdateHandler = nil; connection.cancel()
    }
    public func close() { queue.async { [self] in finish(nil) } }

    private func header() {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self] d, _, _, e in
            guard let self, !self.isClosed else { return }
            guard let d, d.count == 5, e == nil else { self.finish(e?.localizedDescription); return }
            let b = [UInt8](d), n = b[0..<4].reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, n <= self.limit, b[4] <= 1 else { self.finish("読み取れない内容が届きました"); return }
            self.body(n, picture: b[4] == 1)
        }
    }
    private func body(_ n: Int, picture: Bool) {
        connection.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] d, _, _, e in
            guard let self, !self.isClosed else { return }
            guard let d, d.count == n, e == nil else { self.finish(e?.localizedDescription); return }
            if let receive = self.receive { DispatchQueue.main.async { MainActor.assumeIsolated { receive(picture ? .picture(d) : .message(d)) } } }
            self.header()
        }
    }

    private static func pack(_ d: Data, _ kind: UInt8) -> Data {
        var out = Data([UInt8(d.count >> 24 & 255), UInt8(d.count >> 16 & 255), UInt8(d.count >> 8 & 255), UInt8(d.count & 255), kind])
        out.append(d); return out
    }
    public func send<T: Encodable>(_ value: T) {
        guard let d = try? JSONEncoder().encode(value) else { return }
        queue.async { [self] in
            guard !isClosed else { return }
            connection.send(content: Self.pack(d, 0), completion: .contentProcessed { [weak self] e in if let e { self?.finish(e.localizedDescription) } })
        }
    }
    public func send(picture d: Data) {
        queue.async { [self] in
            guard !isClosed, !isSendingPicture, !d.isEmpty else { return }
            isSendingPicture = true
            connection.send(content: Self.pack(d, 1), completion: .contentProcessed { [weak self] e in
                self?.isSendingPicture = false
                if let e { self?.finish(e.localizedDescription) }
            })
        }
    }
}
