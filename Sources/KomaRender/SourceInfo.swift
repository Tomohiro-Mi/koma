import AVFoundation
import Foundation
import KomaCore

public struct SourceInfo: Sendable {
    public var rows: [String] = []
    public var clock: Double?
    public static func read(_ m: MediaItem, fps: FrameRate) async -> Self {
        var result = SourceInfo()
        if let bytes = m.fingerprint?.bytes ?? (try? FileIdentity.Stat(m.url).size) {
            result.rows.append(ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file))
        }
        if let k = m.squeeze { result.rows.append(String(format:"アナモルフィック %.2f 倍",k)) }
        if m.width > 0 { result.rows.append("\(m.width) × \(m.height)" + (m.fps > 0 ? "    " + String(format:"%.3f fps",m.fps) : "")) }
        if let date = m.createdAt { result.rows.append(date.formatted(date:.numeric,time:.standard)) }
        guard m.kind != .photo, let e = await AssetStore.shared.load(m.path) else { return result }
        if let seconds = await CameraSync.clock(m) {
            result.clock = seconds
            result.rows.append("TC  " + Timecode.smpte(max(0,Int((seconds*Double(fps)).rounded())),fps:fps) + "  （作品の fps）")
        }
        if let track = e.video, let desc = try? await track.load(.formatDescriptions).first {
            let code = name(CMFormatDescriptionGetMediaSubType(desc))
            let bps = (try? await track.load(.estimatedDataRate)) ?? 0
            var line = code + (e.isHDR ? "  HDR" : "")
            if bps > 0 { line += String(format:"  %.1f Mb/s",bps/1_000_000) }
            result.rows.append(line)
            let keys = [kCMFormatDescriptionExtension_ColorPrimaries,kCMFormatDescriptionExtension_TransferFunction,kCMFormatDescriptionExtension_YCbCrMatrix]
            let tags = keys.compactMap { CMFormatDescriptionGetExtension(desc,extensionKey:$0) as? String }
            if !tags.isEmpty { result.rows.append(tags.joined(separator:" / ")) }
        }
        for (i,track) in e.streams.enumerated() {
            if Task.isCancelled { return result }
            if let d = try? await track.load(.formatDescriptions).first,
               let stream = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                let codec = name(stream.mFormatID)
                result.rows.append("A\(i+1)  \(codec)  \(stream.mChannelsPerFrame) ch  " + String(format:"%.0f Hz",stream.mSampleRate))
            }
        }
        for x in (try? await e.asset.load(.commonMetadata)) ?? [] {
            if Task.isCancelled { return result }
            guard let key = x.commonKey?.rawValue, let text = try? await x.load(.stringValue), !text.isEmpty else { continue }
            result.rows.append("\(key)　\(text.prefix(256))")
        }
        return result
    }
    private static func name(_ id: FourCharCode) -> String {
        let bytes = [24,16,8,0].map { UInt8(truncatingIfNeeded:id >> $0) }
        switch String(bytes:bytes,encoding:.ascii)?.trimmingCharacters(in:.whitespaces) {
        case "avc1": return "H.264"
        case "hvc1","hev1": return "HEVC"
        case "apch": return "ProRes 422 HQ"
        case "apcn": return "ProRes 422"
        case "apcs": return "ProRes 422 LT"
        case "apco": return "ProRes Proxy"
        case "ap4h": return "ProRes 4444"
        case "ap4x": return "ProRes 4444 XQ"
        case "aac": return "AAC"
        case "lpcm": return "PCM"
        default: return bytes.allSatisfy({ (32...126).contains($0) }) ? String(decoding:bytes,as:UTF8.self) : String(format:"0x%08X",id)
        }
    }
    public static func logRows(_ media: [MediaItem], fps: FrameRate, progress: @Sendable @escaping (Double)->Void) async throws -> [AvidLog.Row] {
        var rows: [AvidLog.Row] = []
        for (i,m) in media.enumerated() where m.kind != .photo {
            try Task.checkCancellation()
            let seconds = await CameraSync.clock(m) ?? 0
            rows.append(.init(m,timecode:seconds,fps:fps))
            progress(Double(i+1)/Double(media.count))
        }
        return rows
    }
}
