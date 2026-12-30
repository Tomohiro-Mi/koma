import Foundation
import Network
import Testing
@testable import KomaLink

@Suite(.serialized) @MainActor struct RemoteLinkTests {
    @Test func codeRoundTripsAndRejectsMistakes() throws {
        for _ in 0..<50 {
            let p = RemotePairing.make(name: "編集室の Mac & 1")
            #expect(p.secret.count == 10 && p.code.count == 19)
            #expect(RemotePairing.secret(code: p.code.lowercased().replacingOccurrences(of: "-", with: " ")) == p.secret)
            #expect(RemotePairing(url: p.url) == p)
        }
        #expect(RemotePairing.secret(code: "ABCD-EFGH") == nil)
        #expect(RemotePairing.secret(code: "ABCD-EFGH-JKLM-NPQ0") == nil)
        #expect(RemotePairing(url: URL(string: "https://example.com/pair?id=x")!) == nil)
    }
    @Test func wheelRoundTrips() {
        for w in RemoteWheel.all {
            for (x, y, l) in [(0.0, 0.0, 0.0), (0.5, -0.3, 0.1), (-0.9, 0.2, -0.2), (0, 1, 0)] {
                let q = w.position(w.values(.init(x: x, y: y, level: l)))
                #expect(abs(q.x-x) < 1e-9 && abs(q.y-y) < 1e-9 && abs(q.level-l) < 1e-9)
            }
            let far = w.position(w.values(.init(x: 3, y: 4)))
            #expect(abs(hypot(far.x, far.y)-1) < 1e-9)
        }
    }

    private final class Box { var states: [RemoteChannel.State] = [], got: [RemoteRequest] = [], updates: [RemoteUpdate] = [], pictures: [Data] = [], channels: [RemoteChannel] = [] }
    private func wait(_ limit: Double = 6, _ done: () -> Bool) async { let end = Date() + limit; while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) } }
    private func listen(_ p: RemotePairing, _ box: Box, limit: Int = 1 << 16) async throws -> NWListener {
        let q = p.parameters(); q.requiredInterfaceType = .loopback; q.includePeerToPeer = false
        let l = try NWListener(using: q, on: .any)
        l.newConnectionHandler = { c in DispatchQueue.main.async { MainActor.assumeIsolated {
            let ch = RemoteChannel(c, limit: limit); box.channels.append(ch)
            ch.start(state: { box.states.append($0) }) { if case .message(let d) = $0, let m = try? JSONDecoder().decode(RemoteRequest.self, from: d) { box.got.append(m) } }
        } } }
        l.start(queue: .main)
        await wait { l.port != nil && l.port != .any }
        return l
    }
    private func dial(_ p: RemotePairing, _ port: NWEndpoint.Port, _ box: Box) -> RemoteChannel {
        let q = p.parameters(); q.includePeerToPeer = false
        let ch = RemoteChannel(NWConnection(host: "127.0.0.1", port: port, using: q))
        ch.start(state: { box.states.append($0) }) {
            switch $0 { case .message(let d): if let u = try? JSONDecoder().decode(RemoteUpdate.self, from: d) { box.updates.append(u) }; case .picture(let d): box.pictures.append(d) }
        }
        return ch
    }

    @Test func pairedDevicesTalkInOrder() async throws {
        let p = RemotePairing.make(name: "Mac"), mac = Box(), pad = Box(), l = try await listen(p, mac); defer { l.cancel() }
        let c = dial(p, l.port!, pad)
        await wait { pad.states.contains(.ready) && mac.states.contains(.ready) }
        #expect(pad.states == [.ready])
        let sent: [RemoteRequest] = [.hello(version: 1, name: "iPad"), .color(["liftR": 0.1]), .strip(role: "music", field: .decibels, value: -6), .select(UUID(), adding: true), .preview(true)] + (0..<200).map { .jog($0) }
        for m in sent { c.send(m) }
        await wait { mac.got.count == sent.count }
        #expect(mac.got == sent)
        var t = RemoteTimeline(); t.duration = 172_627
        t.tracks = [.init(id: UUID(), name: "メイン", isSound: false, isLocked: false, clips: (0..<1500).map { .init(id: UUID(), start: $0 * 100, count: 100, name: "カット \($0)", tint: .media) })]
        let image = Data((0..<90_000).map { UInt8($0 % 251) })
        mac.channels[0].send(RemoteUpdate.timeline(t)); mac.channels[0].send(picture: image)
        await wait { !pad.pictures.isEmpty && !pad.updates.isEmpty }
        #expect(pad.updates == [.timeline(t)] && pad.pictures == [image])
        c.close()
        await wait { mac.states.count == 2 }
        #expect(mac.states.count == 2)
    }
    @Test func strangersCannotConnect() async throws {
        let p = RemotePairing.make(name: "Mac"), mac = Box(), l = try await listen(p, mac); defer { l.cancel() }
        // 合言葉違い、暗号なしのどちらもつながらない
        let pad = Box(), wrong = dial(RemotePairing(id: p.id, name: "", secret: Data(repeating: 7, count: 10)), l.port!, pad)
        wrong.send(RemoteRequest.command("remove"))
        let bare = NWConnection(host: "127.0.0.1", port: l.port!, using: .tcp), text = Data(#"{"command":{"_0":"remove"}}"#.utf8)
        bare.start(queue: .main)
        bare.send(content: Data([0, 0, 0, UInt8(text.count), 0]) + text, completion: .contentProcessed { _ in })
        try await Task.sleep(for: .seconds(1.5))
        #expect(!pad.states.contains(.ready) && !mac.states.contains(.ready) && mac.got.isEmpty)
        wrong.close(); bare.cancel()
    }
    @Test func oversizedPacketsCloseTheLine() async throws {
        let p = RemotePairing.make(name: "Mac"), mac = Box(), pad = Box(), l = try await listen(p, mac, limit: 1000); defer { l.cancel() }
        let c = dial(p, l.port!, pad)
        await wait { pad.states.contains(.ready) }
        c.send(RemoteRequest.hello(version: 1, name: String(repeating: "長", count: 2000)))
        await wait { mac.states.count == 2 }
        #expect(mac.got.isEmpty && mac.states.count == 2)
    }
}
