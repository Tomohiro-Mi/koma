import CoreImage
import KomaCore

/// A registration image with top-down bitmap rows. Negative
/// values denote holes (the object or a transparent part of the shot). No pixels
/// inside the object participate in either the alignment or the exposure match.
struct PlateMotion {
    let width:Int, height:Int
    let y:[Int16]
    init(_ image:CIImage,size:CGSize,limit:Int = 192) {
        let k = min(1,Double(limit)/max(size.width,size.height))
        let w = max(2,Int((size.width*k).rounded())), h = max(2,Int((size.height*k).rounded()))
        width = w; height = h
        var rgb = [UInt8](repeating:0,count:w*h*4)
        let small = image.transformed(by:CGAffineTransform(scaleX:CGFloat(w)/size.width,y:CGFloat(h)/size.height),highQualityDownsample:true)
        FrameRenderer.shared.context.render(small,toBitmap:&rgb,rowBytes:w*4,bounds:CGRect(x:0,y:0,width:w,height:h),
                                             format:.RGBA8,colorSpace:ColorSpaces.srgb)
        var pixels = [Int16](repeating:-1,count:w*h)
        for i in pixels.indices where rgb[i*4+3] > 250 {
            pixels[i] = Int16((54*Int(rgb[4*i])+183*Int(rgb[4*i+1])+19*Int(rgb[4*i+2]))>>8)
        }
        y = pixels
    }

    struct Match {
        let dx,dy: Double
        let error,bias:Double
        let count:Int
    }

    /// Evaluate a robust, illumination-compensated translation. Reject unrelated
    /// shots. The displacement is the offset to apply to the source, in pixels.
    func align(_ source:PlateMotion,moving:Bool) -> Match? {
        guard width == source.width, height == source.height else { return nil }
        func score(_ x:Int,_ v:Int,_ step:Int) -> Match {
            let w = width, h = height, start = max(0,v), stop = min(h,h+v)
            let left = max(0,x), right = min(w,w+x)
            var sum = 0, square = 0, n = 0
            if start < stop,left < right {
                for row in stride(from:start,to:stop,by:step) {
                    let a = row*w,b = (row-v)*w-x
                    for col in stride(from:left,to:right,by:step) {
                        let u = Int(y[a+col]),t = Int(source.y[b+col])
                        if u < 0 || t < 0 { continue }
                        let d = min(62,max(-62,u-t))
                        sum += d; square += d*d; n += 1
                    }
                }
            }
            let samples = Double(max(1,n))
            let mean = Double(sum)/samples
            let variance = max(0,Double(square)/samples-mean*mean*0.88)
            let score = sqrt(variance) + hypot(Double(x),Double(v))*0.045
            return Match(dx:Double(x),dy:Double(v),error:n < max(6,w*h/(step*step*14)) ? 999 : score,
                         bias:mean/255,count:n)
        }
        let hop = max(1,min(width,height)/19)
        var best = score(0,0,hop)
        if moving, best.error > 0.75 {
            for stride in [4,2,1] {
                let centerX = Int(best.dx), centerY = Int(best.dy)
                let radius = stride == 4 ? 4 : 2
                for j in -radius...radius { for i in -radius...radius where i != 0 || j != 0 {
                    let candidate = score(centerX+i*stride,centerY+j*stride,hop)
                    if candidate.error < best.error { best = candidate }
                } }
            }
        }
        let sx = Int(best.dx),sy = Int(best.dy),step = max(1,hop/2)
        let full = score(sx,sy,step)
        guard full.error < 24, abs(full.bias) < 0.205 else { return nil }
        func sub(_ a:Double,_ b:Double) -> Double {
            let d = a+b-2*full.error
            return d > 0.4 ? ((a-b)/d*0.5).clamped(to:-0.5...0.5) : 0
        }
        if moving && full.error > 1 {
            let dx = sub(score(sx-1,sy,step).error,score(sx+1,sy,step).error)
            let dy = sub(score(sx,sy-1,step).error,score(sx,sy+1,step).error)
            return Match(dx:full.dx+dx,dy: -(full.dy+dy),error:full.error,bias:full.bias,count:full.count)
        }
        return Match(dx:full.dx,dy: -full.dy,error:full.error,bias:full.bias,count:full.count)
    }
}

