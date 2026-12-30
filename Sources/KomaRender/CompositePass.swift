import Foundation
import CoreImage
import KomaCore

extension FrameRenderer {
    /// The render plan compiles only the branch feeding the output. Fan-out
    /// shares lazy CIImages. Masks and strength always mix in premultiplied RGBA.
    func composite(_ image:CIImage,_ graph:CompositeGraph,order:[Int],time:Double,size:CGSize,
                   reference:(UUID)->CIImage?) -> CIImage {
        guard graph.enabled,!order.isEmpty else { return image }
        let rect = CGRect(origin:.zero,size:size),unit = min(size.width,size.height)/1080
        let clear = CIImage(color:.clear).cropped(to:rect),white = CIImage(color:.white).cropped(to:rect)
        let source = image.cropped(to:rect)
        var cache = [UUID:CIImage]()
        func color(_ c:RGBA) -> CIVector { CIVector(x:c.r,y:c.g,z:c.b,w:c.a) }
        func v(_ x:Double = 0,_ y:Double = 0,_ z:Double = 0,_ w:Double = 0) -> CIVector { CIVector(x:x,y:y,z:z,w:w) }
        func pixel(_ name:String,_ args:[Any],_ fallback:CIImage) -> CIImage {
            (Kernels.kernel(name) as? CIColorKernel)?.apply(extent:rect,arguments:args) ?? fallback
        }
        func mask(_ mode:MatteMode) -> Double {
            switch mode { case .alpha:0;case .luma:1;case .inverseAlpha:2;case .inverseLuma:3 }
        }
        func blur(_ input:CIImage,_ radius:Double) -> CIImage {
            if radius < 0.1 { return input }
            return input.clampedToExtent().applyingGaussianBlur(sigma:min(256,radius)).cropped(to:rect)
        }
        for i in order {
            guard graph.nodes.indices.contains(i) else { continue }
            let n = graph.nodes[i]
            let a = n.a.flatMap { cache[$0] } ?? source
            guard n.enabled else { cache[n.id] = a;continue }
            let b = n.b.flatMap { cache[$0] } ?? clear
            func f(_ p:CompositeNode.Parameter) -> Double { n.value(p,time) }
            func combine(_ mode:Double,_ values:CIVector = CIVector(x:0,y:0,z:0,w:0),other:CIImage? = nil,
                         input:CIImage? = nil,fill:RGBA? = nil,mix:Double = 0) -> CIImage {
                pixel("nodeCombine",[input ?? a,other ?? b,v(mode,mix),values,color(fill ?? n.primary),color(n.secondary)],a)
            }
            func warp(_ which:Double,_ parameters:CIVector) -> CIImage {
                let opts = v(which,f(.cx),f(.cy),f(.strength))
                return Kernels.kernel("nodeWarp")?.apply(extent:rect,roiCallback:{ _,_ in rect },
                    arguments:[a,b,opts,parameters,CIVector(x:size.width,y:size.height)]) ?? a
            }
            let output:CIImage
            switch n.kind {
            case .input:output = source
            case .layer:output = n.layer.flatMap(reference) ?? clear
            case .solid,.fill:
                let shade = RGBA(f(.red),f(.green),f(.blue),f(.alpha))
                output = combine(5,input:n.kind == .solid ? white:a,fill:shade)
            case .gradient,.noise:
                let noise = n.kind == .noise
                let opts = noise ? v(1,f(.x),-f(.y),f(.size)*unit):v(0,f(.cx),f(.cy),f(.spread))
                let t = noise ? v(f(.phase)/360+time*f(.speed),f(.level),f(.soft)):v(f(.angle)*Double.pi/180)
                output = pixel("nodePaint",[color(n.primary),color(n.secondary),opts,t,CIVector(x:size.width,y:size.height)],clear)
            case .mask:
                if let path = n.contour,let result = regionMask(path.value(at:time),source,size,feather:f(.feather)*2/1080,
                        expand:f(.expand)/1080,time:time) {
                    output = result.applyingFilter("CIMaskToAlpha")
                } else { output = clear }
            case .merge:output = blend(b,over:a,mode:n.mode)
            case .dissolve:output = combine(14,v(f(.balance)))
            case .channels:
                let m = n.mapping.map { Double(CompositeNode.Channel.allCases.firstIndex(of:$0) ?? 0) }
                output = m.count == 4 ? combine(0,v(m[0],m[1],m[2],m[3])):a
            case .math:output = combine(1,mix:Double(CompositeNode.Operation.allCases.firstIndex(of:n.math) ?? 0))
            case .wrap:
                let radius = unit*f(.size)
                output = pixel("nodeWrap",[a,blur(b,radius),blur(a,radius*0.6),f(.strength),f(.spread)],a)
            case .transform:
                let x = f(.cx)*size.width,y = (1-f(.cy))*size.height
                let matrix = CGAffineTransform(translationX:x+f(.x)*size.width,y:y-f(.y)*size.height)
                    .rotated(by:-f(.angle)*Double.pi/180).scaledBy(x:f(.sx),y:f(.sy)).translatedBy(x:-x,y:-y)
                if abs(f(.sx)*f(.sy)) < 0.00000001 { output = clear }
                else { output = a.transformed(by:matrix,highQualityDownsample:abs(f(.sx)*f(.sy))<0.4) }
            case .mirror:output = warp(0,v(f(.angle)*Double.pi/180))
            case .warp:output = warp(1,v(f(.x),-f(.y)))
            case .radial:output = warp(2,v(f(.spread)))
            case .wave:output = warp(3,v(f(.size)*unit,2*Double.pi*(f(.phase)/360+time*f(.speed))))
            case .tile:output = warp(4,v(f(.sx),f(.sy),-f(.x),f(.y)))
            case .rays:output = warp(5,v(f(.size)/500,f(.level)))
            case .grade:output = combine(2,v(f(.exposure),f(.contrast),f(.saturation),f(.hue)))
            case .tint:output = combine(3,v(f(.balance)))
            case .invert:output = combine(4)
            case .light:
                let light = combine(7,v(f(.level),f(.soft)))
                output = combine(8,v(f(.strength)),other:blur(light,f(.size)*unit))
            case .soft:output = blur(a,f(.size)*unit)
            case .motion:
                output = a.clampedToExtent().applyingFilter("CIMotionBlur",parameters:[
                    "inputRadius":min(256,f(.size)*unit),"inputAngle":-f(.angle)*Double.pi/180])
            case .shadow:
                let colored = combine(5,fill:n.primary.with(alpha:f(.alpha)))
                let shade = blur(colored,f(.size)*unit).transformed(by:CGAffineTransform(translationX:f(.x)*size.width,y:-f(.y)*size.height))
                output = a.composited(over:shade)
            case .edge,.sharpen:output = combine(n.kind == .edge ? 9:10,v(f(.strength)),other:blur(a,f(.size)*unit))
            case .outline,.grow:
                var alpha = combine(6)
                let radius = f(.expand)*unit
                if abs(radius) >= 0.5 {
                    alpha = alpha.clampedToExtent().applyingFilter(radius > 0 ? "CIMorphologyMaximum":"CIMorphologyMinimum",
                        parameters:["inputRadius":min(96,abs(radius))]).cropped(to:rect)
                }
                let feather = n.kind == .outline ? f(.soft)*min(10,abs(radius)):f(.feather)*unit
                alpha = blur(alpha,feather)
                output = combine(n.kind == .grow ? 11:(radius >= 0 ? 12:13),other:alpha)
            case .chroma:
                var spec = n.key ?? ScreenKeyer()
                spec.pull.threshold = f(.level);spec.pull.softness = f(.soft);spec.pull.spill = f(.balance)
                spec.plate = n.b
                output = screenKey(a,spec,time:time,size:size,reference:{ _ in b })
            case .matte:output = pixel("nodeMask",[clear,a,b,mask(n.matteMode),1.0],clear)
            case .alpha:output = combine(6)
            }
            let amount = f(.mix),next = output.cropped(to:rect)
            if let m = n.mask.flatMap({ cache[$0] }) {
                cache[n.id] = pixel("nodeMask",[n.kind.usesA ? a:clear,next,m,mask(n.maskMode),amount],a)
            } else if amount < 0.999999 {
                cache[n.id] = pixel("nodeMask",[n.kind.usesA ? a:clear,next,white,0.0,amount],a)
            } else { cache[n.id] = next }
        }
        return graph.output.flatMap { cache[$0] } ?? source
    }
}
