import CoreGraphics
import Foundation
import KomaCore
import Vision

/// 似た写真を見分けるための手がかりを、端末の中だけで調べる
public enum PhotoSense {
    public static func traits(_ items: [MediaItem], progress: (@Sendable (Int) -> Void)? = nil) async -> [UUID: PhotoTraits] {
        let photos = items.filter { $0.kind == .photo && !$0.isMissing }
        var out: [UUID: PhotoTraits] = [:], next = 0, done = 0
        await withTaskGroup(of: (UUID, PhotoTraits?).self) { group in
            func push() { if next < photos.count, !Task.isCancelled { let m = photos[next]; next += 1; group.addTask(priority: .userInitiated) { (m.id, one(m.path)) } } }
            for _ in 0..<4 { push() }
            for await (id, t) in group { out[id] = t; done += 1; progress?(done); push() }
        }
        return out
    }

    static func one(_ path: String) -> PhotoTraits? {
        let file = CacheFolder.folder("traits-v1").appendingPathComponent(CacheFolder.key(CacheFolder.stamp(path)))
        if let d = try? Data(contentsOf: file), d.count > 16, d.count % 4 == 0 {
            let v = d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            return PhotoTraits(print: Array(v.dropFirst(2)), sharpness: Double(v[0]), face: v[1] < 0 ? nil : Double(v[1]))
        }
        guard let image = ImageStore.load(path, maxPixel: 900), let t = traits(image) else { return nil }
        try? ([Float(t.sharpness), Float(t.face ?? -1)] + t.print).withUnsafeBufferPointer { Data(buffer: $0) }.write(to: file)
        return t
    }

    static func traits(_ image: CGImage) -> PhotoTraits? {
        let print = VNGenerateImageFeaturePrintRequest(), face = VNDetectFaceCaptureQualityRequest()
        // 小さくしてから見ると、ぶれた1枚も同じ場面だとわかる
        guard let small = shrink(image, 112) else { return nil }
        try? VNImageRequestHandler(cgImage: small).perform([print]); try? VNImageRequestHandler(cgImage: image).perform([face])
        guard let p = print.results?.first, p.elementType == .float else { return nil }
        let faces = (face.results ?? []).filter { $0.confidence > 0.5 }.compactMap { f in f.faceCaptureQuality.map { (Double($0), Double(f.boundingBox.width * f.boundingBox.height)) } }
        let area = faces.reduce(0) { $0 + $1.1 }
        return PhotoTraits(print: p.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }, sharpness: sharpness(image), face: area > 0 ? faces.reduce(0) { $0 + $1.0 * $1.1 } / area : nil)
    }

    private static func shrink(_ image: CGImage, _ side: Double) -> CGImage? {
        let k = min(1, side / Double(max(image.width, image.height))), w = max(8, Int((Double(image.width) * k).rounded())), h = max(8, Int((Double(image.height) * k).rounded()))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: ColorSpaces.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { return nil }
        c.interpolationQuality = .high; c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }

    /// 輪郭の強さ。同じ場面どうしなら、ぶれやピンぼけほど小さくなる。
    static func sharpness(_ image: CGImage) -> Double {
        let k = min(1, 512 / Double(max(image.width, image.height))), w = max(3, Int(Double(image.width) * k)), h = max(3, Int(Double(image.height) * k))
        var px = [UInt8](repeating: 0, count: w * h)
        guard let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return 0 }
        c.interpolationQuality = .high; c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px.withUnsafeBufferPointer { p in
            var sum = 0.0
            for y in 1..<(h - 1) { for x in 1..<(w - 1) { let i = y * w + x, v = 4 * Int(p[i]) - Int(p[i - 1]) - Int(p[i + 1]) - Int(p[i - w]) - Int(p[i + w]); sum += Double(v * v) } }
            return (sum / Double((w - 2) * (h - 2))).squareRoot()
        }
    }
}
