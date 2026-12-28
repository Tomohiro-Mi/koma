import CoreImage
import CoreVideo
import Foundation
import KomaCore
import ImageIO

enum ColorSpaces {
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    /// 動画の BT.709。`itur_709` は明るさの曲線が違い、動画を通すたびに暗部が明るくなるので使わない。
    static let video = CGColorSpace(name: CGColorSpace.coreMedia709)!
}

/// GPU が直接読める画像バッファ
enum PixelBuffers {
    private static let lock = NSLock()
    private static var pools: [Int: CVPixelBufferPool] = [:]

    static func make(_ w: Int, _ h: Int) -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        let key = w << 20 | h
        if pools[key] == nil {
            if pools.count > 12 { pools.removeAll() }
            let attrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true,
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 1] as CFDictionary, attrs as CFDictionary, &pool)
            pools[key] = pool
        }
        guard let pool = pools[key] else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    /// 左下原点の CGContext で描いて CIImage にする
    static func draw(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) -> CIImage? {
        guard w > 0, h > 0, let buffer = make(w, h) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: ColorSpaces.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        body(ctx)
        ctx.flush()
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: ColorSpaces.srgb])
    }
}

/// 写真の読み込みとキャッシュ。向きを直し、必要な大きさまで縮めて持つ。
public final class ImageStore: @unchecked Sendable {
    public static let shared = ImageStore()
    private final class Box { let image: CIImage; init(_ i: CIImage) { image = i } }
    private let cache = NSCache<NSString, Box>()
    private let queue = DispatchQueue(label: "koma.images", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var pending: Set<String> = []

    init() { cache.totalCostLimit = 700_000_000 }

    private static func bucket(_ n: Int) -> Int { [256, 512, 1024, 1600, 2200, 3000, 4400, 6000].first { $0 >= n } ?? 8000 }
    private func key(_ path: String, _ size: Int) -> String { "\(path)#\(size)" }

    public func image(_ path: String, maxPixel: Int) -> CIImage? {
        let size = Self.bucket(maxPixel), k = key(path, size)
        if let b = cache.object(forKey: k as NSString) { return b.image }
        guard let cg = Self.load(path, maxPixel: size), let image = Self.upload(cg) else { return nil }
        cache.setObject(Box(image), forKey: k as NSString, cost: cg.width * cg.height * 4)
        return image
    }

    public func prefetch(_ path: String, maxPixel: Int) {
        let k = key(path, Self.bucket(maxPixel))
        lock.lock()
        if cache.object(forKey: k as NSString) != nil || pending.contains(k) { lock.unlock(); return }
        pending.insert(k)
        lock.unlock()
        queue.async { [self] in
            _ = image(path, maxPixel: maxPixel)
            lock.lock(); pending.remove(k); lock.unlock()
        }
    }

    public static func load(_ path: String, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    static func upload(_ cg: CGImage) -> CIImage? {
        PixelBuffers.draw(cg.width, cg.height) { $0.interpolationQuality = .high; $0.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height)) }
    }
}

/// .cube 形式の LUT
public final class LUTStore: @unchecked Sendable {
    public static let shared = LUTStore()
    public struct Table: Sendable { public let size: Int; public let data: Data; public let title: String }
    private var tables: [String: Table?] = [:]
    private let lock = NSLock()

    public func table(_ path: String) -> Table? {
        lock.lock(); defer { lock.unlock() }
        if let t = tables[path] { return t }
        let t = (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(Self.parse)
        tables[path] = t
        return t
    }

    /// フィルムの色の変換表。組み合わせごとに一度だけ計算する。
    func film(_ f: FilmLook) -> Table? {
        guard let s = Films.stock(f.stock) else { return nil }
        let p = Films.print(f.print), key = "film:\(s.id)/\(p.id)"
        lock.lock(); defer { lock.unlock() }
        if let t = tables[key] { return t }
        let v = FilmMath(s, print: p).table(33).flatMap { c -> [Float] in [c.x, c.y, c.z, 1] }
        let t = Table(size: 33, data: v.withUnsafeBufferPointer { Data(buffer: $0) }, title: s.label)
        tables[key] = t
        return t
    }

    public static func parse(_ text: String) -> Table? {
        var size = 0, title = ""
        var low: [Float] = [0, 0, 0], high: [Float] = [1, 1, 1]
        var values: [Float] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            switch parts[0] {
            case "TITLE": title = line.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            case "LUT_3D_SIZE": size = Int(parts.last ?? "") ?? 0; values.reserveCapacity(size * size * size * 4)
            case "LUT_1D_SIZE": return nil
            case "DOMAIN_MIN": low = parts.dropFirst().compactMap { Float($0) }
            case "DOMAIN_MAX": high = parts.dropFirst().compactMap { Float($0) }
            default:
                let rgb = parts.compactMap { Float($0) }
                if rgb.count >= 3 { values += [rgb[0], rgb[1], rgb[2], 1] }
            }
        }
        guard (2...128).contains(size), values.count == size * size * size * 4, low.count == 3, high.count == 3 else { return nil }
        // Core Image が扱える格子は 64 まで
        if size > 64 { (values, size) = resample(values, size, 64) }
        return Table(size: size, data: values.withUnsafeBufferPointer { Data(buffer: $0) }, title: title)
    }

    private static func resample(_ v: [Float], _ n: Int, _ m: Int) -> ([Float], Int) {
        var out: [Float] = []
        out.reserveCapacity(m * m * m * 4)
        for b in 0..<m { for g in 0..<m { for r in 0..<m {
            let k = { (i: Int) in Int((Double(i) / Double(m - 1) * Double(n - 1)).rounded()) }
            let at = (k(b) * n * n + k(g) * n + k(r)) * 4
            out += v[at..<(at + 4)]
        } } }
        return (out, m)
    }
}
