import AVFoundation
import CryptoKit
import Foundation
import KomaCore

/// 生成物の置き場所
public enum CacheFolder {
    public static let root: URL = {
        #if DEBUG
        if let drive = ProcessInfo.processInfo.environment["KOMA_DRIVE"] {
            return URL(fileURLWithPath: drive, isDirectory: true).appendingPathComponent("cache", isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Koma", isDirectory: true)
    }()
    public static func folder(_ name: String) -> URL {
        let u = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func key(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }
    /// 同じパスのまま中身が差し替わったときに古い結果を使わないための印
    static func stamp(_ path: String) -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: path)
        return "\(path)|\((a?[.size] as? Int) ?? 0)|\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    }
}

/// 内蔵の音源。プロジェクトには `builtin:` で始まる名前だけを残し、必要になったら作り直す。
public enum BuiltInAudio {
    static let scheme = "builtin:"
    static let locks = NameLocks()

    public static func isBuiltIn(_ path: String) -> Bool { path.hasPrefix(scheme) }

    public static func music(_ style: MusicStyle, duration: Double, seed: UInt64 = 1) -> MediaItem {
        let d = (duration * 10).rounded(.up) / 10
        var m = MediaItem(kind: .audio, path: "\(scheme)music/\(style.id)/\(d)/\(seed)", name: style.name, duration: d, hasAudio: true)
        m.beatMap = Music.beatMap(style: style, duration: d)
        return m
    }

    public static func pattern(_ grid: BeatPattern) throws -> MediaItem {
        guard grid.valid else { throw CocoaError(.fileReadCorruptFile) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let code = try encoder.encode(grid).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        var m = MediaItem(kind: .audio, path: "\(scheme)pattern/\(code)",
                          name: "ビート・\(grid.bpm) BPM・\(grid.bars * grid.loops) 小節", duration: grid.duration, hasAudio: true)
        m.beatMap = BeatMap.regular(bpm: Double(grid.bpm), duration: grid.duration)
        return m
    }

    public static func pattern(in path: String) -> BeatPattern? {
        let prefix = scheme + "pattern/"
        guard path.hasPrefix(prefix), path.utf8.count <= 16384,
              let data = Data(base64Encoded: String(path.dropFirst(prefix.count)).replacingOccurrences(of: "_", with: "/")),
              let grid = try? JSONDecoder().decode(BeatPattern.self, from: data), grid.valid else { return nil }
        return grid
    }

    public static func effect(_ id: String) -> MediaItem? {
        guard let e = SoundEffects.all.first(where: { $0.id == id }) else { return nil }
        let path = "\(scheme)sfx/\(id)"
        guard let url = try? file(path), let f = try? AVAudioFile(forReading: url) else { return nil }
        return MediaItem(kind: .audio, path: path, name: e.label, duration: Double(f.length) / f.fileFormat.sampleRate, hasAudio: true)
    }

    /// 実ファイルを返す。無ければ合成する（音楽は数秒かかる）。
    public static func file(_ path: String) throws -> URL {
        if isScore(path) { return try scoreFile(path) }
        let parts = path.dropFirst(scheme.count).split(separator: "/").map(String.init)
        let name = parts.first == "pattern" ? "grid-v1-" + CacheFolder.key(path) : parts.joined(separator: "-")
        let url = CacheFolder.folder("audio-v1").appendingPathComponent(name + ".m4a")
        return try locks.with(path) {
            if FileManager.default.fileExists(atPath: url.path) { return url }
            let buffer: StereoBuffer?
            var repeats = 1
            switch parts.first {
            case "pattern":
                guard let grid = pattern(in: path) else { throw CocoaError(.fileReadCorruptFile) }
                buffer = try grid.renderCycle(); repeats = grid.loops
            case "music" where parts.count == 4: buffer = Music.style(parts[1]).map { Music.render($0, duration: Double(parts[2]) ?? 30, seed: UInt64(parts[3]) ?? 1) }
            case "sfx" where parts.count == 2: buffer = SoundEffects.render(parts[1])
            default: buffer = nil
            }
            guard let buffer else { throw CocoaError(.fileNoSuchFile) }
            // 途中で止まっても壊れたファイルを残さない
            let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: temp) }
            try buffer.write(to: temp, repetitions: repeats)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
            } else { try FileManager.default.moveItem(at: temp, to: url) }
            return url
        }
    }

    /// テンプレートが置いた効果音の枠を、鳴らせる素材に置き換える
    public static func fillEffects(_ project: inout Project) {
        for t in project.tracks.indices where project.tracks[t].kind == .audio {
            for c in project.tracks[t].clips.indices {
                guard case .placeholder(let s) = project.tracks[t].clips[c].content, s.hasPrefix("sfx:"), let made = effect(String(s.dropFirst(4))) else { continue }
                let item = project.media.first { $0.path == made.path } ?? made
                if !project.media.contains(where: { $0.id == item.id }) { project.media.append(item) }
                project.tracks[t].clips[c].content = .media(item.id)
                if project.tracks[t].clips[c].name.isEmpty { project.tracks[t].clips[c].name = item.name }
            }
        }
    }
}

final class NameLocks: @unchecked Sendable {
    private var table: [String: NSLock] = [:]
    private let guardLock = NSLock()
    func with<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        guardLock.lock()
        let l = table[name] ?? NSLock(); table[name] = l
        guardLock.unlock()
        l.lock(); defer { l.unlock() }
        return try body()
    }
}

public extension MediaItem {
    /// 内蔵音源なら合成済みファイルの場所を返す
    func resolvedURL() -> URL? { BuiltInAudio.isBuiltIn(path) ? try? BuiltInAudio.file(path) : url }
    var isMissing: Bool { !BuiltInAudio.isBuiltIn(path) && !FileManager.default.fileExists(atPath: path) }
}

/// 開いた動画・音声の情報を持っておき、編集のたびに読み直さずに済ませる
public final class AssetStore: @unchecked Sendable {
    public static let shared = AssetStore()
    public struct Entry: @unchecked Sendable {
        public let asset: AVURLAsset
        public let video: AVAssetTrack?, audio: AVAssetTrack?
        public let videoRange: CMTimeRange, audioRange: CMTimeRange
        public let streams: [AVAssetTrack]
        let soundRanges: [CMTimeRange]
        func range(_ audio:AVAssetTrack) -> CMTimeRange {
            if let i = streams.firstIndex(where:{ $0.trackID == audio.trackID }) { return soundRanges[i] }
            return audioRange
        }
        public let frameDuration: Double
        public let isHDR: Bool
        let colorHint:VideoSignal?
    }
    private var entries: [String: Entry] = [:]
    private let lock = NSLock()

    public func entry(_ path: String) -> Entry? { lock.lock(); defer { lock.unlock() }; return entries[path] }
    public func forget(_ path: String) { lock.lock(); entries[path] = nil; lock.unlock() }

    @discardableResult public func load(_ path: String, url: URL? = nil) async -> Entry? {
        if let e = entry(path) { return e }
        let file: URL
        if let url { file = url } else if BuiltInAudio.isBuiltIn(path) {
            guard let u = await Task.detached(priority: .userInitiated, operation: { try? BuiltInAudio.file(path) }).value else { return nil }
            file = u
        } else { file = URL(fileURLWithPath: path) }
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let tracks = try? await asset.load(.tracks) else { return nil }
        let video = tracks.first { $0.mediaType == .video }, audio = tracks.first { $0.mediaType == .audio }
        let vr = (try? await video?.load(.timeRange)) ?? .zero, ar = (try? await audio?.load(.timeRange)) ?? .zero
        let streams = tracks.filter { $0.mediaType == .audio }
        var ranges = [CMTimeRange]()
        for track in streams {
            let span = track == audio ? ar : ((try? await track.load(.timeRange)) ?? .zero)
            ranges.append(span)
        }
        let rate = Double((try? await video?.load(.nominalFrameRate)) ?? 30)
        let hdr = ((try? await video?.load(.mediaCharacteristics)) ?? []).contains(.containsHDRVideo)
        let fallback = await SourceColor.missingTag(asset,track:video)
        let e = Entry(asset: asset, video: video, audio: audio, videoRange: vr, audioRange: ar, streams: streams, soundRanges:ranges, frameDuration: 1 / max(1, rate > 0 ? rate : 30), isHDR: hdr || fallback?.hdr == true,colorHint:fallback)
        store(path, e)
        return e
    }
    private func store(_ path: String, _ e: Entry) { lock.lock(); entries[path] = e; lock.unlock() }
}
