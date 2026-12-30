import Foundation
import Network
import Observation
import Security
import UIKit

/// Mac の Koma とのつながり。最後に使った Mac を探し続け、切れたら自分でつなぎ直す。
@MainActor @Observable final class Link {
    enum Phase: Equatable { case off, searching, connecting, on }
    private(set) var phase = Phase.off
    private(set) var pairings: [RemotePairing] = PairingStore.load()
    private(set) var paired: RemotePairing?
    /// 確認を待っているペアリング
    var offered: RemotePairing?
    private(set) var commands: [RemoteCommand] = []
    private(set) var status = RemoteStatus()
    private(set) var timeline = RemoteTimeline()
    private(set) var transport = RemoteTransport()
    private(set) var picture: UIImage?
    private(set) var notice: String?
    /// 近くで受け付けている Mac
    private(set) var nearby: [Nearby] = []
    private(set) var searchProblem: String?
    struct Nearby: Identifiable, Equatable { let id: UUID; let name: String; let endpoint: NWEndpoint }

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var channel: RemoteChannel?
    @ObservationIgnored private var heard = Date()
    @ObservationIgnored private var beat: Task<Void, Never>?
    @ObservationIgnored private var fade: Task<Void, Never>?
    @ObservationIgnored private var retryAt = Date.distantPast
    @ObservationIgnored private var failures = 0
    /// 触っている間のつまみは、Mac から戻る少し古い値で動かさない
    private var held: [String: (value: Double, at: Date)] = [:]
    @ObservationIgnored private var pending: [String: RemoteRequest] = [:]
    @ObservationIgnored private var jogged = 0

    init() {
        let last = UserDefaults.standard.string(forKey: "mac").flatMap(UUID.init(uuidString:))
        paired = pairings.first { $0.id == last } ?? pairings.first
    }

    var isLive: Bool { phase == .on && status.isOpen && status.blocked == nil }
    var isWorking: Bool { phase == .searching || phase == .connecting }
    /// 同じ名前の Mac が別の鍵で受け付けている（Mac でペアリングをやり直した）
    private var isStale: Bool { paired.map { p in !nearby.contains { $0.id == p.id } && nearby.contains { $0.name == p.name } } ?? false }
    var needsPairing: Bool { phase != .on && searchProblem == nil && (isStale || failures > 2) }
    var banner: String? {
        if phase != .on {
            if let searchProblem { return searchProblem }
            if needsPairing { return "「\(paired?.name ?? "Mac")」につながりません。Mac の QR を読み取り直してください" }
            return phase == .connecting ? "つないでいます" : "「\(paired?.name ?? "Mac")」を探しています。Koma の「iPad コントローラ」を確かめてください"
        }
        return status.blocked ?? notice
    }

    // MARK: ペアリング

    func offer(_ url: URL) { if let p = RemotePairing(url: url) { offered = p } }
    func pair(_ p: RemotePairing) {
        offered = nil
        // やり直す前の鍵は、一覧に残さない
        pairings.removeAll { q in q.id == p.id || q.name == p.name && !nearby.contains { $0.id == q.id } }; pairings.insert(p, at: 0)
        if !PairingStore.save(pairings) { say("ペアリングを保存できませんでした。次に開いたときは、もう一度読み取ってください") }
        use(p)
    }
    func use(_ p: RemotePairing) {
        paired = p; UserDefaults.standard.set(p.id.uuidString, forKey: "mac"); failures = 0
        drop(clearing: true); resume()
    }
    func forget(_ p: RemotePairing) {
        pairings.removeAll { $0.id == p.id }; _ = PairingStore.save(pairings)
        if paired?.id == p.id { drop(clearing: true); paired = pairings.first; if let q = paired { use(q) } else { phase = .searching } }
    }

    // MARK: 接続

    func resume() {
        if browser == nil { search() }
        if beat == nil { beat = Task { [weak self] in while !Task.isCancelled { self?.tick(); try? await Task.sleep(for: .milliseconds(33)) } } }
        if phase == .off { phase = .searching }
        connect()
    }
    func rest() { beat?.cancel(); beat = nil; browser?.cancel(); browser = nil; nearby = []; drop(); phase = .off }

    private func search() {
        let p = NWParameters(); p.includePeerToPeer = true
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteLink.service, domain: nil), using: p)
        b.stateUpdateHandler = { [weak self, weak b] s in MainActor.assumeIsolated {
            guard let self, self.browser === b else { return }
            switch s {
            case .ready: self.searchProblem = nil
            case .waiting, .failed:
                self.searchProblem = "Mac を探せません。設定の「プライバシーとセキュリティ」→「ローカルネットワーク」で Koma Control を許可してください"
                if case .failed = s { self.browser = nil }
            default: break
            }
        } }
        b.browseResultsChangedHandler = { [weak self] r, _ in MainActor.assumeIsolated {
            guard let self else { return }
            self.nearby = r.compactMap { x in
                guard case .bonjour(let t) = x.metadata, let id = t["id"].flatMap(UUID.init(uuidString:)), case .service(let name, _, _, _) = x.endpoint else { return nil }
                return Nearby(id: id, name: name, endpoint: x.endpoint)
            }.sorted { $0.name < $1.name }
            self.connect()
        } }
        browser = b; b.start(queue: .main)
    }
    private func connect() {
        guard channel == nil, phase != .off, Date() >= retryAt, let p = paired, let place = nearby.first(where: { $0.id == p.id }) else { return }
        phase = .connecting; heard = Date()
        let c = RemoteChannel(NWConnection(to: place.endpoint, using: p.parameters()))
        channel = c
        c.start(state: { [weak self, weak c] s in
            guard let self, let c, self.channel === c else { return }
            switch s {
            case .ready: c.send(RemoteRequest.hello(version: RemoteLink.version, name: UIDevice.current.name)); c.send(RemoteRequest.preview(true))
            case .waiting: break
            case .closed: self.lost()
            }
        }, receive: { [weak self, weak c] p in if let self, let c, self.channel === c { self.receive(p) } })
    }
    private func lost() {
        if phase != .on { failures += 1 }
        drop(); retryAt = Date() + min(5, 0.5 * Double(1 + failures))
    }
    /// 途切れただけなら直前の表示を薄く残し、つなぎ直したときに画面を揺らさない
    private func drop(clearing: Bool = false) {
        channel?.close(); channel = nil; pending = [:]; held = [:]; jogged = 0
        if clearing { picture = nil; status = RemoteStatus(); timeline = RemoteTimeline(); transport = RemoteTransport() }
        if phase != .off { phase = .searching }
        UIApplication.shared.isIdleTimerDisabled = false
    }
    private var beats = 0
    private func tick() {
        beats += 1
        guard let channel else { if beats % 15 == 0 { if browser == nil { search() }; connect() }; return }
        if Date().timeIntervalSince(heard) > 7 { lost(); return }
        guard phase == .on else { return }
        if beats % 60 == 0 { channel.send(RemoteRequest.ping) }
        if jogged != 0 { channel.send(RemoteRequest.jog(jogged)); jogged = 0 }
        for m in pending.values { channel.send(m) }
        pending = [:]
        if !held.isEmpty { let now = Date(); if held.values.contains(where: { now.timeIntervalSince($0.at) > 0.7 }) { held = held.filter { now.timeIntervalSince($0.value.at) <= 0.7 } } }
    }

    private func receive(_ p: RemoteChannel.Packet) {
        heard = Date()
        switch p {
        case .picture(let d): picture = UIImage(data: d)
        case .message(let d):
            guard let m = try? JSONDecoder().decode(RemoteUpdate.self, from: d) else { return }
            switch m {
            case .hello(_, let name, let list):
                phase = .on; failures = 0; commands = list; UIApplication.shared.isIdleTimerDisabled = true
                if var q = paired, q.name != name { q.name = name; paired = q; if let i = pairings.firstIndex(where: { $0.id == q.id }) { pairings[i] = q; _ = PairingStore.save(pairings) } }
            case .status(let s): status = s; if !s.isOpen { picture = nil }
            case .timeline(let t): timeline = t
            case .transport(let t): transport = t
            case .notice(let s): say(s)
            case .pong: break
            }
        }
    }
    private func say(_ s: String) {
        notice = s; fade?.cancel()
        fade = Task { try? await Task.sleep(for: .seconds(2.6)); if !Task.isCancelled { notice = nil } }
    }

    // MARK: 操作

    func send(_ m: RemoteRequest) { if phase == .on { channel?.send(m) } }
    func run(_ id: String) { send(.command(id)) }
    func jog(_ n: Int) { jogged += n }
    func seek(_ f: Int) { pending["seek"] = .seek(f) }

    func color(_ key: String) -> Double { held["color." + key]?.value ?? status.color?[key] ?? 0 }
    func setColor(_ values: [String: Double]) {
        for (k, v) in values { held["color." + k] = (v, Date()) }
        // 同じ周期に動かした別のつまみもまとめて送る
        let group = RemoteWheel.all.first { w in values.keys.contains { w.keys.contains($0) } }?.id ?? values.keys.sorted().joined()
        pending["color." + group] = .color(values)
    }
    func strip(_ s: RemoteStrip, _ f: RemoteStrip.Field) -> Double {
        if let h = held["strip.\(s.role).\(f.rawValue)"] { return h.value }
        return switch f { case .decibels: s.decibels; case .balance: s.balance; case .mute: s.mute ? 1 : 0; case .solo: s.solo ? 1 : 0 }
    }
    func setStrip(_ s: RemoteStrip, _ f: RemoteStrip.Field, _ v: Double) {
        let k = "strip.\(s.role).\(f.rawValue)"
        held[k] = (v, Date()); pending[k] = .strip(role: s.role, field: f, value: v)
    }
    var master: Double { held["master"]?.value ?? status.master }
    func setMaster(_ v: Double) { held["master"] = (v, Date()); pending["master"] = .master(v) }
}

/// 合言葉は iPad のキーチェーンに置く。バックアップや別の端末には移らない。
enum PairingStore {
    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "koma-control", kSecAttrAccount: "pairings"]
    static func load() -> [RemotePairing] {
        var q = query; q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return [] }
        return (try? JSONDecoder().decode([RemotePairing].self, from: d)) ?? []
    }
    static func save(_ list: [RemotePairing]) -> Bool {
        guard let d = try? JSONEncoder().encode(list) else { return false }
        let values: [CFString: Any] = [kSecValueData: d, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let r = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if r == errSecItemNotFound { return SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess }
        return r == errSecSuccess
    }
}
