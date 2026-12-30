import CoreImage
import KomaCore
import simd

/// A mask only occupies the stroke's bounds. The cache contains neither
/// colour samples from the footage nor a dependency on the user's project.
private enum BrushMask {
    final class Key:NSObject {
        let path:[SIMD4<Float>]
        let width,angle,roundness,taper:Double
        let pressure:Bool
        let size:CGSize
        init(_ s:PaintLayer.Stroke,_ v:[SIMD4<Float>],_ w:Double,_ z:CGSize) {
            path = v;width = w;angle = s.angle;roundness = s.roundness
            taper = s.taper;pressure = s.pressure;size = z
        }
        override var hash:Int {
            var h = Hasher()
            h.combine(path.count);h.combine(path.first);h.combine(path.last);h.combine(width);h.combine(angle)
            h.combine(roundness);h.combine(taper);h.combine(pressure);h.combine(size.width);h.combine(size.height)
            return h.finalize()
        }
        override func isEqual(_ object:Any?) -> Bool {
            guard let k = object as? Key else { return false }
            return width == k.width && angle == k.angle && roundness == k.roundness && taper == k.taper &&
                pressure == k.pressure && size == k.size && path == k.path
        }
    }
    static let images:NSCache<Key,CIImage> = {
        let c = NSCache<Key,CIImage>();c.countLimit = 1024;c.totalCostLimit = 80*1024*1024;return c
    }()
    static func mask(_ s:PaintLayer.Stroke,_ time:Double,_ portion:ClosedRange<Double>,_ shift:SIMD2<Double>,_ size:CGSize) -> CIImage? {
        let width = max(0.3,min(size.width,size.height)*s.diameter*s.size.sample(time))
        let path = s.segment(portion)
        let key = Key(s,path,width,size)
        let mask:CIImage
        let sigma = min(120,s.softness*width*0.26)
        let translate = CGAffineTransform(translationX:shift.x*size.width,y:-shift.y*size.height)
        if let hit = images.object(forKey:key) { mask = hit.transformed(by:translate) }
        else {
            var x = Double.infinity,y = Double.infinity,right = -Double.infinity,top = -Double.infinity
            for v in path {
                let u = Double(v.x)*size.width,w = (1-Double(v.y))*size.height
                x = min(x,u);y = min(y,w);right = max(right,u);top = max(top,w)
            }
            let pad = width*0.5+1
            let full = CGRect(x:x-pad,y:y-pad,width:right-x+2*pad,height:top-y+2*pad).integral
            let output = CGRect(origin:.zero,size:size)
            let region = full.applying(translate).intersection(output.insetBy(dx:-sigma*3-2,dy:-sigma*3-2)).integral
            guard !region.isEmpty else { return nil }
            let cacheable = full.width*full.height < 3500000 && full.width<=8192 && full.height<=8192
            let rect = cacheable ? full:region.applying(translate.inverted()).integral
            guard let image = render(key,rect:rect) else { return nil }
            mask = image.transformed(by:translate)
            if cacheable {
                images.setObject(image,forKey:key,cost:Int(rect.width*rect.height)*4+16*path.count)
            }
        }
        let blurred = sigma>=0.28 ? mask.applyingGaussianBlur(sigma:sigma):mask
        let alpha = s.opacity.sample(time)
        return alpha >= 0.99999 ? blurred:blurred.applyingFilter("CIColorMatrix",parameters:[
            "inputAVector":CIVector(x:0,y:0,z:0,w:alpha)])
    }
    private static func render(_ k:Key,rect:CGRect) -> CIImage? {
        let w = Int(rect.width),h = Int(rect.height)
        let stamp = CGAffineTransform(rotationAngle:-k.angle*Double.pi/180).scaledBy(x:1,y:k.roundness)
        let inverse = stamp.inverted()
        let image = PixelBuffers.draw(w,h) { ctx in
            ctx.setFillColor(CGColor(gray:1,alpha:1))
            ctx.setStrokeColor(CGColor(gray:1,alpha:1))
            ctx.translateBy(x:-rect.minX,y:-rect.minY)
            ctx.concatenate(stamp)
            ctx.setLineCap(.round);ctx.setLineJoin(.round)
            func position(_ p:SIMD4<Float>)->CGPoint {
                CGPoint(x:Double(p.x)*k.size.width,y:(1-Double(p.y))*k.size.height).applying(inverse)
            }
            func disc(_ p:CGPoint,_ r:Double) {
                ctx.fillEllipse(in:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
            }
            if !k.pressure && k.taper == 0 && k.path.count > 1 {
                ctx.setLineWidth(k.width)
                ctx.beginPath();ctx.move(to:position(k.path[0]))
                for next in k.path.dropFirst() { ctx.addLine(to:position(next)) }
                ctx.strokePath()
                return
            }
            var last:CGPoint?,r0 = 0.0
            for (i,p) in k.path.enumerated() {
                let f = k.path.count>1 ? Double(i)/Double(k.path.count-1):0.5
                let tip = k.taper>0 ? min(1,min(f,1-f)*2/k.taper):1
                let r = max(0.08,k.width*0.5*tip*(k.pressure ? max(0.02,Double(p.z)):1))
                let q = position(p)
                if let a = last {
                    let dx = q.x-a.x,dy = q.y-a.y,d = hypot(dx,dy)
                    if d>0.00001 {
                        let u = -dy/d,v = dx/d
                        ctx.beginPath()
                        ctx.move(to:CGPoint(x:a.x-u*r0,y:a.y-v*r0))
                        ctx.addLine(to:CGPoint(x:a.x+u*r0,y:a.y+v*r0))
                        ctx.addLine(to:CGPoint(x:q.x+u*r,y:q.y+v*r))
                        ctx.addLine(to:CGPoint(x:q.x-u*r,y:q.y-v*r))
                        ctx.closePath();ctx.fillPath()
                    }
                }
                disc(q,r);r0 = r;last = q
            }
        }
        return image?.transformed(by:CGAffineTransform(translationX:rect.minX,y:rect.minY))
    }
}

extension FrameRenderer {
    func paintPass(_ input:CIImage,_ layer:PaintLayer,time:Double,size:CGSize,regions:[RegionEffect],
                   reference:(UUID)->CIImage?) -> CIImage {
        guard layer.enabled,!layer.strokes.isEmpty else { return input }
        let rect = CGRect(origin:.zero,size:size)
        let clear = CIImage(color:.clear).cropped(to:rect)
        let base = layer.transparent ? clear:input
        var result = base,count = 0,bytes = 0
        for s in layer.strokes {
            guard let portion = s.range(at:time) else { continue }
            let delta = s.offset(time,regions:regions)
            guard let mask = BrushMask.mask(s,time,portion,delta,size) else { continue }
            let area = mask.extent.intersection(rect)
            if area.isEmpty { continue }
            var top:CIImage
            switch s.mode {
            case .brush:
                let v = s.color
                let color = CIColor(red:v.r,green:v.g,blue:v.b,alpha:v.a,colorSpace:ColorSpaces.srgb) ?? .white
                top = CIImage(color:color).cropped(to:area)
            case .clone:
                let source:CIImage?
                switch s.sample {
                case .original:source = input
                case .other:source = s.layer.flatMap(reference)
                case .still:source = layer.still.flatMap { PlateImages.image($0,size:size) }
                case .current:
                    result = result.insertingIntermediate(cache:false);source = result
                }
                guard let source else { continue }
                let to = s.origin+delta
                let m = CGAffineTransform(translationX:to.x*size.width,y:(1-to.y)*size.height)
                    .rotated(by:-s.copyAngle*Double.pi/180).scaledBy(x:s.flip ? -s.copyScale:s.copyScale,y:s.copyScale)
                    .translatedBy(x:-s.source.x*size.width,y:-(1-s.source.y)*size.height)
                top = source.transformed(by:m).cropped(to:area)
            case .restore:top = base
            case .hole:top = clear
            case .soften,.sharpen:
                let radius = min(120,max(0.6,min(size.width,size.height)*s.diameter*0.15))
                result = result.insertingIntermediate(cache:false)
                if s.mode == .soften { top = result.clampedToExtent().applyingGaussianBlur(sigma:radius) }
                else { top = result.clampedToExtent().applyingFilter("CIUnsharpMask",parameters:["inputRadius":radius,"inputIntensity":0.85]) }
            }
            if s.mode == .clone || s.mode == .brush {
                let pigment = top.applyingFilter("CISourceInCompositing",parameters:["inputBackgroundImage":mask]).cropped(to:area)
                result = blend(pigment,over:result,mode:s.blend).cropped(to:rect)
            } else {
                result = top.applyingFilter("CIBlendWithAlphaMask",parameters:["inputBackgroundImage":result,"inputMaskImage":mask]).cropped(to:rect)
            }
            // Break large dependency graphs. Half floats preserve values above
            // SDR white and allow a new batch to release its stroke buffers.
            bytes += Int(area.width*area.height)*4;count += 1
            if count >= 40 || bytes >= 96*1024*1024 {
                if let space = CGColorSpace(name:CGColorSpace.extendedSRGB),
                   let cg = context.createCGImage(result,from:rect,format:.RGBAh,colorSpace:space,deferred:false) {
                    result = CIImage(cgImage:cg)
                }
                count = 0;bytes = 0
            }
        }
        return result
    }
}

