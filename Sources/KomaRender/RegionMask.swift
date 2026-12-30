import CoreImage
import KomaCore
import Vision

extension FrameRenderer {
    /// Produce an opaque grayscale mask. Used by both compositing and colour windows.
    func regionMask(_ contour:Contour,_ image:CIImage,_ size:CGSize,feather:Double,expand:Double = 0,edits:RegionEffect? = nil,time:Double = 0,requireSubject:Bool = false) -> CIImage? {
        let rect = CGRect(origin:.zero,size:size), unit = min(size.width,size.height)
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard w > 0,h > 0 else { return nil }
        let b = contour.bounds
        var raw:CIImage?
        if contour.shape == .subject {
            raw = ForegroundCache.shared.mask(image.cropped(to:rect),in:size,seed:CGPoint(x:b.x+b.w/2,y:b.y+b.h/2),context:context)
        }
        if raw == nil && requireSubject && contour.shape == .subject { return nil }
        // If the object disappears, a conventional tracked window remains. Do not
        // silently leave an obscured region fully visible when segmentation fails.
        if raw == nil {
            raw = PixelBuffers.draw(w,h) { ctx in
                ctx.setFillColor(CGColor(gray:0,alpha:1)); ctx.fill(rect)
                ctx.setFillColor(CGColor(gray:1,alpha:1))
                ctx.addPath(contour.path(size:size,flipped:true))
                ctx.fillPath(using:.evenOdd)
            }
        }
        guard var result = raw else { return nil }
        if let strokes = edits?.strokes?.filter({$0.active(at:time)}),!strokes.isEmpty {
            if let ink = PixelBuffers.draw(w,h,{ ctx in
                ctx.setLineCap(.round); ctx.setLineJoin(.round)
                for stroke in strokes {
                    let r = stroke.follow ? b : UnitRect.full
                    let shade = CGColor(gray:stroke.subtract ? 0 : 1,alpha:1)
                    ctx.setStrokeColor(shade);ctx.setFillColor(shade)
                    let width = max(0.5,stroke.diameter*unit)
                    ctx.setLineWidth(width)
                    func at(_ p:SIMD2<Float>) -> CGPoint {
                        CGPoint(x:(r.x+Double(p.x)*r.w)*size.width,y:(1-r.y-Double(p.y)*r.h)*size.height)
                    }
                    if let start = stroke.points.first {
                        let p = at(start)
                        ctx.fillEllipse(in:CGRect(x:p.x-width/2,y:p.y-width/2,width:width,height:width))
                        ctx.beginPath();ctx.move(to:p)
                        for q in stroke.points.dropFirst() { ctx.addLine(to:at(q)) }
                        ctx.strokePath()
                    }
                }
            }) { result = ink.composited(over:result).cropped(to:rect) }
        }
        if abs(expand*unit) >= 0.5 {
            result = result.clampedToExtent().applyingFilter(expand > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum",
                                                             parameters:["inputRadius":min(100,abs(expand*unit))]).cropped(to:rect)
        }
        if feather*unit >= 0.2 { result = result.clampedToExtent().applyingGaussianBlur(sigma:feather*unit*0.5).cropped(to:rect) }
        if let strength = edits?.edgeContrast, strength > 0.001,let k = Kernels.kernel("matteCurve") as? CIColorKernel {
            result = k.apply(extent:rect,arguments:[result,strength]) ?? result
        }
        return result
    }
}

private final class ForegroundCache: @unchecked Sendable {
    static let shared = ForegroundCache()
    private let lock = NSLock()
    private final class Box {
        let mask:CIImage
        init(_ mask:CIImage) { self.mask = mask }
    }
    private let cache:NSCache<NSString,Box> = {
        let c = NSCache<NSString,Box>(); c.totalCostLimit = 32 * 1024 * 1024; c.countLimit = 120; return c
    }()
    func mask(_ image:CIImage,in size:CGSize,seed:CGPoint,context:CIContext) -> CIImage? {
        let k = min(1,768/max(size.width,size.height))
        let scaled = image.transformed(by:CGAffineTransform(scaleX:k,y:k))
        guard let cg = context.createCGImage(scaled,from:scaled.extent),let data = cg.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else { return nil }
        let x = min(1,max(0,seed.x)), y = min(1,max(0,seed.y))
        var hasher = Hasher(); hasher.combine(bytes:UnsafeRawBufferPointer(start:ptr,count:CFDataGetLength(data)))
        let id = "\(hasher.finalize())-\(cg.width)-\(cg.height)-\(Int(x*1000))-\(Int(y*1000))" as NSString
        func fit(_ value:CIImage) -> CIImage {
            value.transformed(by:CGAffineTransform(scaleX:size.width/value.extent.width,y:size.height/value.extent.height))
        }
        if let box = cache.object(forKey:id) { return fit(box.mask) }
        // Serialize only Vision inference, never the caller's frame evaluation.
        return lock.withLock {
            if let box = cache.object(forKey:id) { return fit(box.mask) }
            let handler = VNImageRequestHandler(cgImage:cg)
            let request = VNGenerateForegroundInstanceMaskRequest()
            do {
                try handler.perform([request])
                guard let obs = request.results?.first else { return nil }
                let labels = obs.instanceMask
                guard CVPixelBufferGetPixelFormatType(labels) == kCVPixelFormatType_OneComponent8,
                      CVPixelBufferLockBaseAddress(labels,.readOnly) == kCVReturnSuccess else { return nil }
                let w = CVPixelBufferGetWidth(labels), h = CVPixelBufferGetHeight(labels)
                let idx = min(w-1,Int(x*Double(w))) + min(h-1,Int(y*Double(h)))*CVPixelBufferGetBytesPerRow(labels)
                let number = CVPixelBufferGetBaseAddress(labels)?.assumingMemoryBound(to:UInt8.self)[idx] ?? 0
                CVPixelBufferUnlockBaseAddress(labels,.readOnly)
                guard number > 0,obs.allInstances.contains(Int(number)) else { return nil }
                let buf = try obs.generateScaledMaskForImage(forInstances:IndexSet(integer:Int(number)),from:handler)
                let value = CIImage(cvPixelBuffer:buf,options:[.colorSpace:NSNull()])
                cache.setObject(Box(value),forKey:id,cost:CVPixelBufferGetDataSize(buf))
                return fit(value)
            } catch { return nil }
        }
    }
}
