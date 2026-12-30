import CryptoKit
import Foundation
import Network
import Security

/// Mac と iPad が同じ合言葉を持つときだけつながる。合言葉は乱数 80 ビットで、QR か手入力で一度だけ渡す。
public struct RemotePairing: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var secret: Data
    private static let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    public static let secretBytes = 10

    public init(id: UUID, name: String, secret: Data) { self.id = id; self.name = name; self.secret = secret }

    public static func make(name: String) -> RemotePairing {
        RemotePairing(id: UUID(), name: name, secret: SymmetricKey(size: .init(bitCount: secretBytes * 8)).withUnsafeBytes { Data($0) })
    }

    /// 4 文字ずつに区切った 16 文字。紛らわしい I・O・0・1 は使わない。
    public var code: String {
        var bits = 0, held = 0, out = ""
        for b in secret {
            bits = bits << 8 | Int(b); held += 8
            while held >= 5 { held -= 5; out.append(Self.letters[bits >> held & 31]); bits &= (1 << held) - 1 }
        }
        return stride(from: 0, to: out.count, by: 4).map { String(out.dropFirst($0).prefix(4)) }.joined(separator: "-")
    }
    public static func secret(code: String) -> Data? {
        let half = code.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? code
        let clean = half.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard clean.count == secretBytes * 8 / 5 else { return nil }
        var bits = 0, held = 0, out = Data()
        for c in clean {
            guard let v = letters.firstIndex(of: c) else { return nil }
            bits = bits << 5 | v; held += 5
            if held >= 8 { held -= 8; out.append(UInt8(bits >> held & 255)); bits &= (1 << held) - 1 }
        }
        return out
    }

    public var url: URL {
        var u = URLComponents(); u.scheme = RemoteLink.scheme; u.host = "pair"
        u.queryItems = [.init(name: "v", value: "\(RemoteLink.version)"), .init(name: "id", value: id.uuidString), .init(name: "k", value: code), .init(name: "n", value: name)]
        return u.url!
    }
    public init?(url: URL) {
        guard url.scheme == RemoteLink.scheme, url.host() == "pair", let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func v(_ k: String) -> String? { q.first { $0.name == k }?.value }
        guard let id = v("id").flatMap(UUID.init(uuidString:)), let s = v("k").flatMap(Self.secret(code:)) else { return nil }
        self.init(id: id, name: String((v("n") ?? "Mac").prefix(80)), secret: s)
    }

    /// 合言葉そのものは送らず、ここから作った鍵で TLS の相手確認と暗号化をする
    public func parameters() -> NWParameters {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(id.uuidString.utf8), info: Data("koma-control-v1".utf8), outputByteCount: 32)
        let tls = NWProtocolTLS.Options(), o = tls.securityProtocolOptions
        let psk = key.withUnsafeBytes { DispatchData(bytes: $0) }, hint = Data(id.uuidString.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(o, psk as __DispatchData, hint as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(o, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(o, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true; tcp.enableKeepalive = true; tcp.keepaliveIdle = 5; tcp.connectionTimeout = 8
        let p = NWParameters(tls: tls, tcp: tcp)
        p.includePeerToPeer = true
        p.serviceClass = .responsiveData
        return p
    }
}
