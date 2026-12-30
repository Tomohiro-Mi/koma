import AVFoundation
import Foundation
import ImageIO
import KomaCore
import UniformTypeIdentifiers

/// 写真・動画・音声ファイルを読み込んで素材にする
public enum MediaImporter {
    public static let types: [UTType] = [.image, .movie, .audio, .folder]

    public static func kind(_ url: URL) -> MediaKind? {
        guard let t = UTType(filenameExtension: url.pathExtension) else { return nil }
        if t.conforms(to: .image) { return .photo }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .movie) || t.conforms(to: .audiovisualContent) { return .video }
        return nil
    }

    /// フォルダーは中まで探す。Live Photos は写真だけを採り、短い動画の片割れは外す。
    public static func expand(_ urls: [URL]) -> [URL] {
        var files: [URL] = []
        for u in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue {
                let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = e?.nextObject() as? URL { if kind(f) != nil { files.append(f) } }
            } else if kind(u) != nil { files.append(u) }
        }
        let stills = Set(files.filter { ["heic", "heif", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }.map { $0.deletingPathExtension().path })
        return files.filter { !($0.pathExtension.lowercased() == "mov" && stills.contains($0.deletingPathExtension().path) && isShort($0)) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
    private static func isShort(_ u: URL) -> Bool { ((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < 15_000_000 }

    /// 順番を保ったまま並行して読む。読めなかったファイルは名前を返す。
    public static func load(_ urls: [URL], progress: (@Sendable (Int, Int) -> Void)? = nil) async -> (items: [MediaItem], failed: [String]) {
        let files = expand(urls)
        var out = [MediaItem?](repeating: nil, count: files.count)
        var next = 0, done = 0
        await withTaskGroup(of: (Int, MediaItem?).self) { group in
            func push() { if next < files.count { let i = next; next += 1; group.addTask { (i, await item(files[i])) } } }
            for _ in 0..<6 { push() }
            for await (i, m) in group { out[i] = m; done += 1; progress?(done, files.count); push() }
        }
        return (out.compactMap { $0 }, zip(files, out).filter { $0.1 == nil }.map(\.0.lastPathComponent))
    }

    public static func item(_ url: URL) async -> MediaItem? {
        var result: MediaItem?
        switch kind(url) {
        case .photo: result = photo(url)
        case .video, .audio: result = await movie(url)
        case nil: return nil
        }
        if result != nil { result?.fingerprint = try? FileIdentity.quick(url) }
        return result
    }

    static func photo(_ url: URL) -> MediaItem? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), nil) as? [CFString: Any],
              var w = p[kCGImagePropertyPixelWidth] as? Int, var h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        if ((p[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5 { swap(&w, &h) }
        var m = MediaItem(kind: .photo, path: url.path, name: url.deletingPathExtension().lastPathComponent, width: w, height: h)
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any], tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let text = (exif?[kCGImagePropertyExifDateTimeOriginal] ?? exif?[kCGImagePropertyExifDateTimeDigitized] ?? tiff?[kCGImagePropertyTIFFDateTime]) as? String
        if let camera = tiff?[kCGImagePropertyTIFFModel] as? String {
            var x = MediaLog(); x.camera = camera
            x.lens = exif?[kCGImagePropertyExifLensModel] as? String ?? ""
            m.log = x
        }
        m.createdAt = text.flatMap { date($0, zone: exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String) } ?? fileDate(url)
        return m
    }

    /// 旅先の時差があっても「その日」に並ぶよう、撮影地の日時をそのまま使う
    static func date(_ s: String, zone: String?) -> Date? {
        let n = s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard n.count >= 6, n[0] > 1900, (1...12).contains(n[1]), (1...31).contains(n[2]) else { return nil }
        return DateComponents(calendar: Calendar(identifier: .gregorian), year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4], second: n[5]).date
    }

    /// 撮影日時がないファイルは、作成日と更新日の古いほう
    private static func fileDate(_ url: URL) -> Date? {
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return [v?.creationDate, v?.contentModificationDate].compactMap { $0 }.min()
    }

    static func movie(_ url: URL) async -> MediaItem? {
        guard let e = await AssetStore.shared.load(url.path) else { return nil }
        guard let total = try? await e.asset.load(.duration).seconds, total.isFinite, total > 0 else { return nil }
        var m = MediaItem(kind: e.video == nil ? .audio : .video, path: url.path, name: url.deletingPathExtension().lastPathComponent, duration: total, hasAudio: e.audio != nil)
        if m.kind == .audio, e.audio == nil { return nil }
        if let v = e.video {
            guard let (size, t, rate) = try? await v.load(.naturalSize, .preferredTransform, .nominalFrameRate) else { return nil }
            m.orientation = orientation(t)
            m.width = Int(abs(m.orientation >= 5 ? size.height : size.width).rounded())
            m.height = Int(abs(m.orientation >= 5 ? size.width : size.height).rounded())
            if let d = try? await v.load(.formatDescriptions).first, let par = pixelAspect(d) {
                // naturalSize は伸ばしたあとの大きさなので、記録された画素数に戻しておく
                let z = CMVideoFormatDescriptionGetDimensions(d)
                m.width = Int(m.orientation >= 5 ? z.height : z.width); m.height = Int(m.orientation >= 5 ? z.width : z.height)
                m.squeeze = par
            }
            m.fps = Double(rate); m.duration = min(total, e.videoRange.duration.seconds)
        }
        let meta = ((try? await e.asset.load(.metadata)) ?? []) + ((try? await e.asset.load(.commonMetadata)) ?? [])
        for id in [AVMetadataIdentifier.quickTimeMetadataCreationDate, .commonIdentifierCreationDate] {
            guard let x = meta.first(where: { $0.identifier == id }), let s = try? await x.load(.stringValue) else { continue }
            // 世界標準時で書かれているものだけは手元の時刻に直す
            let isUTC = s.hasSuffix("Z") || s.hasSuffix("+0000") || s.hasSuffix("+00:00")
            if let d = isUTC ? (try? await x.load(.dateValue)) ?? date(s, zone: nil) : date(s, zone: nil) { m.createdAt = d; break }
        }
        if m.createdAt == nil, let c = try? await e.asset.load(.creationDate), let d = try? await c.load(.dateValue) { m.createdAt = d }
        if m.createdAt == nil { m.createdAt = fileDate(url) }
        return m
    }

    /// 正方形でない画素の記録。DV などのわずかな違いも含む。
    static func pixelAspect(_ d: CMFormatDescription) -> Double? {
        guard let table = CMFormatDescriptionGetExtension(d, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) as? [CFString: Any],
              let h = (table[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] as? NSNumber)?.doubleValue,
              let v = (table[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] as? NSNumber)?.doubleValue, h > 0, v > 0 else { return nil }
        let r = h / v
        return abs(r - 1) > 0.002 && (0.25...4).contains(r) ? r : nil
    }

    /// 回転行列を EXIF の向きに直す
    static func orientation(_ t: CGAffineTransform) -> Int {
        let r = { (v: CGFloat) in Int(v.rounded()) }
        switch (r(t.a), r(t.b), r(t.c), r(t.d)) {
        case (0, 1, -1, 0): return 6
        case (0, -1, 1, 0): return 8
        case (-1, 0, 0, -1): return 3
        case (-1, 0, 0, 1): return 2
        case (1, 0, 0, -1): return 4
        case (0, 1, 1, 0): return 5
        case (0, -1, -1, 0): return 7
        default: return 1
        }
    }
}

/// 一覧やタイムラインに出す小さな絵と波形
public final class Thumbnails: @unchecked Sendable {
    public static let shared = Thumbnails()
    private final class Box { let image: CGImage; init(_ i: CGImage) { image = i } }
    private let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.totalCostLimit = 220_000_000; return c }()
    private let lock = NSLock()
    private var generators: [String: AVAssetImageGenerator] = [:]

    private func key(_ m: MediaItem, _ time: Double, _ px: Int) -> NSString { "\(m.path)#\(m.kind == .photo ? 0 : Int(time * 4))#\(px)#\(m.squeeze ?? 1)" as NSString }
    public func cached(_ m: MediaItem, at time: Double = 0, pixels: Int = 320) -> CGImage? { cache.object(forKey: key(m, time, pixels))?.image }

    public func image(_ m: MediaItem, at time: Double = 0, pixels: Int = 320) async -> CGImage? {
        let k = key(m, time, pixels)
        if let hit = cache.object(forKey: k) { return hit.image }
        guard m.kind != .audio else { return nil }
        var image: CGImage?
        if m.kind == .photo {
            image = await Task.detached(priority: .utility) { ImageStore.load(m.path, maxPixel: pixels) }.value
        } else {
            guard let e = await AssetStore.shared.load(m.path) else { return nil }
            let g = generator(m.path, e.asset, pixels)
            image = try? await g.image(at: CMTime(seconds: min(max(0, time), max(0, m.duration - 0.05)), preferredTimescale: 600)).image
        }
        if m.squeeze != nil, let raw = image { image = Self.unsqueezed(raw, m.aspect) ?? raw }
        if let image { cache.setObject(Box(image), forKey: k, cost: image.width * image.height * 4) }
        return image
    }

    private static func unsqueezed(_ i: CGImage, _ aspect: Double) -> CGImage? {
        let w = aspect >= 1 ? i.width : Int(Double(i.height) * aspect), h = aspect >= 1 ? Int(Double(i.width) / aspect) : i.height
        guard abs(Double(i.width) / Double(max(1, i.height)) / aspect - 1) > 0.01, w > 0, h > 0,
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: ColorSpaces.srgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }

    private func generator(_ path: String, _ asset: AVAsset, _ px: Int) -> AVAssetImageGenerator {
        lock.lock(); defer { lock.unlock() }
        let k = "\(path)#\(px)"
        if let g = generators[k] { return g }
        if generators.count > 60 { generators.removeAll() }
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: px, height: px)
        g.requestedTimeToleranceBefore = CMTime(seconds: 0.4, preferredTimescale: 600)
        g.requestedTimeToleranceAfter = CMTime(seconds: 0.4, preferredTimescale: 600)
        g.dynamicRangePolicy = .forceSDR
        generators[k] = g
        return g
    }
}

/// 音の読み出し
public enum AudioReader {
    /// モノラルにまとめた標本を順に渡す
    static func read(_ asset: AVAsset, _ track: AVAssetTrack, rate: Double, channels:Int = 1, range:CMTimeRange? = nil, checking flag: MediaWork.Cancellation, _ body: (UnsafeBufferPointer<Float>) -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(out)
        if let range { reader.timeRange = range }
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { if reader.status == .reading { reader.cancelReading() } }
        while let s = out.copyNextSampleBuffer() {
            try flag.check()
            guard let block = s.dataBuffer else { continue }
            try? block.withUnsafeMutableBytes { body(UnsafeBufferPointer($0.bindMemory(to: Float.self))) }
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
    }

    public static func samples(_ m: MediaItem, rate: Double) async -> [Float]? {
        guard let e = await AssetStore.shared.load(m.path), let a = e.audio else { return nil }
        guard rate > 0, rate.isFinite, m.duration >= 0, m.duration.isFinite else { return nil }
        return try? await MediaWork.perform { flag in
            var out: [Float] = []
            out.reserveCapacity(Int(min(m.duration * rate, 1_000_000)) + 1024)
            try read(e.asset, a, rate: rate, checking: flag) { out.append(contentsOf: $0) }
            return out
        }
    }
}

/// 波形。1秒を100に区切った最大値。
public final class Waveforms: @unchecked Sendable {
    public static let shared = Waveforms()
    public static let rate = 100.0
    private var table: [String: [Float]] = [:]
    private let lock = NSLock()
    private func key(_ path:String,_ patch:AudioPatch) -> String {
        if patch.stream == 0 && patch.routing == .stereo { return path }
        return "#\(patch.stream)#\(patch.routing.rawValue)#"+path
    }
    public func cached(_ path:String,patch:AudioPatch = .init()) -> [Float]? {
        let k = key(path,patch);lock.lock();defer { lock.unlock() };return table[k]
    }
    private func store(_ path: String, _ v: [Float]) { lock.lock(); table[path] = v; lock.unlock() }

    @discardableResult public func load(_ m:MediaItem,patch:AudioPatch = .init()) async -> [Float]? {
        if let hit = cached(m.path,patch:patch) { return hit }
        guard m.hasAudio, let e = await AssetStore.shared.load(m.path),e.streams.indices.contains(patch.stream) else { return nil }
        let k = key(m.path,patch),a = e.streams[patch.stream]
        let file = CacheFolder.folder("waveforms-v2").appendingPathComponent(CacheFolder.key(key(CacheFolder.stamp(m.path),patch)))
        if let d = try? Data(contentsOf:file),d.count >= 4,d.count % 4 == 0 {
            let v = d.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
            store(k,v);return v
        }
        let v: [Float]? = try? await MediaWork.perform { flag in
            var out: [Float] = [], peak: Float = 0, n = 0
            try AudioReader.read(e.asset,a,rate:8000,channels:2,checking:flag) { samples in
                for i in stride(from:0,to:samples.count-1,by:2) {
                    let l = samples[i],r = samples[i+1]
                    let amount:Float
                    switch patch.routing {
                    case .mono:amount = abs(l+r)*0.5
                    case .difference:amount = abs(l-r)*0.5
                    case .left:amount = abs(l)
                    case .right:amount = abs(r)
                    default:amount = max(abs(l),abs(r))
                    }
                    peak = max(peak, amount); n += 1
                    if n == 80 { out.append(peak); peak = 0; n = 0 }
                }
            }
            return out
        }
        guard let v else { return nil }
        try? v.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: file, options: .atomic)
        store(k,v)
        return v
    }
}
