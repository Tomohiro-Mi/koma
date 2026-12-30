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
    private let masters:NSCache<NSString,Box> = {
        let c = NSCache<NSString,Box>();c.countLimit = 6;c.totalCostLimit = 512*1024*1024;return c
    }()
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

    /// Keep the embedded color profile and optional HEIF gain map for a
    /// high-bit-depth export. Preview thumbnails retain their smaller cache.
    func master(_ path:String,hdr:Bool) -> CIImage? {
        let key = "\(hdr)-\(path)" as NSString
        if let hit = masters.object(forKey:key) { return hit.image }
        guard let source = CIImage(contentsOf:URL(fileURLWithPath:path),options:[.applyOrientationProperty:true,.expandToHDR:hdr]),
              source.extent.width > 0,source.extent.height > 0,source.extent.width <= 100000,source.extent.height <= 100000 else { return nil }
        masters.setObject(Box(source),forKey:key,cost:Int(source.extent.width*source.extent.height*8))
        return source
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

    public func table(_ path: String, reload: Bool = false) -> Table? {
        lock.lock(); defer { lock.unlock() }
        if !reload, let t = tables[path] { return t }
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
            let line = raw.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            switch parts[0] {
            case "TITLE": title = line.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            case "LUT_3D_SIZE":
                guard size == 0, let n = Int(parts.last ?? ""), (2...128).contains(n) else { return nil }
                size = n; values.reserveCapacity(n*n*n*4)
            case "LUT_1D_SIZE": return nil
            case "DOMAIN_MIN": low = parts.dropFirst().compactMap { Float($0) }
            case "DOMAIN_MAX": high = parts.dropFirst().compactMap { Float($0) }
            default:
                let rgb = parts.compactMap { Float($0) }
                if let first = parts.first, Float(first) != nil {
                    guard size > 0, values.count < size*size*size*4, rgb.count == 3, rgb.allSatisfy(\.isFinite) else { return nil }
                    values += [rgb[0], rgb[1], rgb[2], 1]
                }
            }
        }
        guard (2...128).contains(size), values.count == size * size * size * 4, low.count == 3, high.count == 3 else { return nil }
        guard (0..<3).allSatisfy({ low[$0].isFinite && high[$0].isFinite && (high[$0]-low[$0]).isFinite && high[$0] > low[$0] }) else { return nil }
        // .cube の入力範囲を Core Image の 0…1 に合わせる。大きい表も最近点でなく三線形補間で縮小する。
        let remap = low.contains(where: { $0 != 0 }) || high.contains(where: { $0 != 1 })
        if size > 64 || remap {
            (values, size) = resample(values, size, remap ? 64 : min(64,size), low, high)
        }
        return Table(size: size, data: values.withUnsafeBufferPointer { Data(buffer: $0) }, title: title)
    }

    private static func resample(_ v: [Float], _ n: Int, _ m: Int, _ low: [Float], _ high: [Float]) -> ([Float], Int) {
        struct Axis {
            let i: Int
            let f: Float
        }
        func axis(_ channel: Int) -> [Axis] {
            (0..<m).map { index in
                let input = Float(index) / Float(m-1)
                let source = ((input - low[channel]) / (high[channel] - low[channel])).clamped(to: 0...1)
                let position = source * Float(n-1), i = min(n-2, Int(position))
                return Axis(i: i, f: position - Float(i))
            }
        }
        let red = axis(0), green = axis(1), blue = axis(2)
        var out = [Float](); out.reserveCapacity(m*m*m*4)
        func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a*(1-t) + b*t }
        for b in blue { for g in green { for r in red {
            let base = ((b.i*n+g.i)*n+r.i)*4
            for i in 0...2 {
                func plane(_ k: Int) -> Float {
                    let a = mix(v[k], v[k+4], r.f)
                    let c = mix(v[k+4*n], v[k+4*n+4], r.f)
                    return mix(a, c, g.f)
                }
                out.append(mix(plane(base+i), plane(base+i+4*n*n), b.f))
            }
            out.append(1)
        } } }
        return (out, m)
    }
}
