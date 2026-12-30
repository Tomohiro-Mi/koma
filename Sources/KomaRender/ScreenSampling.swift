import CoreGraphics
import ImageIO
import CoreImage
import Foundation
import KomaCore

public enum ScreenSampling {
    /// Samples a normalized rectangle at 7 × 7 locations, removing single-pixel
    /// outliers, then keeps a weighted centroid per colour cluster.
    public static func swatches(_ image:CGImage,in region:CGRect,limit:Int = 8) -> [RGBA] {
        let area = region.standardized.intersection(CGRect(x:0,y:0,width:1,height:1))
        guard !area.isNull,limit > 0 else { return [] }
        if area.width*CGFloat(image.width) < 7 || area.height*CGFloat(image.height) < 7 {
            return ColorSampler.color(in:image,at:CGPoint(x:area.midX,y:area.midY)).map { [$0] } ?? []
        }
        var values = [SIMD3<Double>]()
        for y in 0..<7 { for x in 0..<7 {
            let u = CGPoint(x:area.minX+area.width*(Double(x)+0.5)/7,y:area.minY+area.height*(Double(y)+0.5)/7)
            if let c = ColorSampler.color(in:image,at:u) { values.append(.init(c.r,c.g,c.b)) }
        } }
        guard !values.isEmpty else { return [] }
        func distance(_ a:SIMD3<Double>,_ b:SIMD3<Double>) -> Double { let d = a-b;return (d*d).sum() }
        let mean = values.reduce(.zero,+)/Double(values.count)
        var centers = [mean],counts = [values.count]
        while centers.count <= min(limit,8) {
            for _ in 0..<8 {
                counts = Array(repeating:0,count:centers.count)
                var sum = Array(repeating:SIMD3<Double>.zero,count:centers.count)
                for v in values {
                    let k = centers.indices.min { distance(v,centers[$0]) < distance(v,centers[$1]) }!
                    counts[k] += 1;sum[k] += v
                }
                for i in centers.indices where counts[i] > 0 { centers[i] = sum[i]/Double(counts[i]) }
            }
            if centers.count == min(limit,8) { break }
            let separation:[Double] = values.map { v in centers.map { distance(v,$0) }.min() ?? 0 }
            guard let candidate = separation.indices.max(by:{ separation[$0] < separation[$1] }),
                  separation[candidate] > 0.0025 else { break }
            centers.append(values[candidate])
        }
        let order = centers.indices.sorted { counts[$0] == counts[$1] ? $0 < $1:counts[$0] > counts[$1] }
        return order.filter { counts[$0] >= 2 || $0 == order.first }.map { i in
            let c = centers[i];return RGBA(c.x,c.y,c.z)
        }
    }
}

extension ScreenSampling {
    public static func plate(_ p:Project,for id:UUID,at frame:Int,beforePaint:Bool = false) async throws -> Data {
        guard p.clip(id)?.range.contains(frame) == true else { throw StudioError("参照に使うコマを選んでください。") }
        var copy = p, key = ScreenKeyer()
        key.view = .source
        if beforePaint {
            copy.update(id) { $0.rig.paint = nil;$0.rig.pins = nil;$0.rig.portrait = nil;$0.rig.matte = nil }
        } else { copy.update(id) { $0.rig.keyer = key;$0.chromaKey.isEnabled = false } }
        let size = p.settings.size, k = min(1,2560/max(size.width,size.height))
        let fit = CGSize(width:max(2,(size.width*k/2).rounded()*2),height:max(2,(size.height*k/2).rounded()*2))
        let image = try await Exporter.still(copy,frame:frame,size:fit,isolate:id)
        try Task.checkCancellation()
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil) else { throw StudioError("参照画像の作成に失敗しました。") }
        CGImageDestinationAddImage(dest,image,nil)
        guard CGImageDestinationFinalize(dest),data.length <= 12*1024*1024 else { throw StudioError("参照画像が大きすぎます。別のレイヤーを背景に指定してください。") }
        return data as Data
    }
}

enum PlateImages {
    private static let cache:NSCache<NSData,CIImage> = {
        let c = NSCache<NSData,CIImage>();c.totalCostLimit = 84*1024*1024;c.countLimit = 6;return c
    }()
    static func image(_ data:Data,size:CGSize) -> CIImage? {
        let key = data as NSData
        let original:CIImage
        if let hit = cache.object(forKey:key) { original = hit }
        else {
            guard let src = CGImageSourceCreateWithData(data as CFData,nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(src,0,[
                    kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:2560] as CFDictionary)
            else { return nil }
            original = CIImage(cgImage:image)
            cache.setObject(original,forKey:key,cost:image.width*image.height*4+data.count)
        }
        let rect = original.extent
        return original.clampedToExtent().transformed(by:CGAffineTransform(scaleX:size.width/rect.width,y:size.height/rect.height),
            highQualityDownsample:true).cropped(to:CGRect(origin:.zero,size:size))
    }
}
