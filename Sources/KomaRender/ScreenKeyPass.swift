import CoreImage
import KomaCore

extension Kernels {
    static let screenSource = """
    [[stitchable]] float4 screenPull(coreimage::sample_t src,coreimage::sample_t plate,
      float4 opts,float4 sampleInfo,float3 v0,float3 v1,float3 v2,float3 v3,float3 v4,float3 v5,float3 v6,float3 v7) {
        float3 c = max(src.rgb / max(0.00001,src.a),0.0);
        float3 clean = plate.rgb/max(0.00001,plate.a);
        float3 screen = plate.a > 0.001 ? clean:v0;
        float a = 1.0;
        float threshold = opts.y, width = max(opts.z,0.00001);
        int mode = int(opts.x+0.5);
        if (mode == 0) {
            float3 target[8] = {screen,v1,v2,v3,v4,v5,v6,v7};
            float y = luma(c);
            for (int i=0;i<8;i++) {
                if (float(i) >= sampleInfo.x) break;
                float3 s = target[i];
                float k = luma(s);
                float attenuation = mix(1.0,clamp(y/max(0.02,k),0.2,1.2),opts.w);
                float3 d = (c-y) - (s-k)*attenuation;
                float err = length(d)*0.74;
                float saturation = length(s-k);
                // A dark navy subject can be close to a dark green patch in
                // absolute chroma. Do not key across opposing hue directions.
                float aligned = dot(c-y,s-k)/max(0.00001,length(c-y)*saturation);
                float protect = smoothstep(0.08,0.20,saturation)*(1.0-smoothstep(0.20,0.80,aligned));
                err = max(err,protect*0.64);
                if (saturation<0.12) err = max(err,abs(y-k));
                a = min(a,smoothstep(threshold,threshold+width,err));
            }
        } else if (mode == 1) {
            // Estimate the uncovered area from the screen-dominant component.
            // Use the stronger opposite channel for saturated foregrounds.
            float3 s = screen, v = c;
            if (s.r >= s.g && s.r >= s.b) { s = screen.grb;v = c.grb; }
            else if (s.b >= s.g && s.b >= s.r) { s = screen.rbg;v = c.rbg; }
            float h = sampleInfo.y;
            float del = s.g-mix(s.r,s.b,h);
            float excess = max(0.0,v.g-mix(v.r,v.b,h));
            float shadow = mix(1.0,clamp(luma(v)/max(luma(s),0.02),0.18,1.0),opts.w);
            float coverage = 1.0-clamp(excess/max(0.01,del*shadow),0.0,1.0);
            float3 bound = max((c-screen)/max(1.0-screen,0.001),(screen-c)/max(screen,0.001));
            float minimum = clamp(max(max(bound.x,bound.y),bound.z),0.0,1.0);
            // A tinted foreground can contain a more dominant opposite channel.
            // This lower bound keeps full-intensity reds and blues opaque.
            coverage = max(coverage,minimum*(1.0-opts.w));
            a = del > 0.01 ? clamp((coverage-threshold)/width,0.0,1.0) : 1.0;
        } else if (mode == 2) {
            a = smoothstep(threshold,threshold+width,luma(c));
        } else {
            float3 d = abs(c-clean);
            float err = max(max(d.x,d.y),d.z);
            a = plate.a > 0.001 ? smoothstep(threshold,threshold+width,err) : 1.0;
        }
        if (sampleInfo.z>0.5) a = 1.0-a;
        return float4(float3(a),1.0);
    }

    [[stitchable]] float4 screenFinish(coreimage::sample_t src,coreimage::sample_t matte,
      coreimage::sample_t plate,coreimage::sample_t inside,coreimage::sample_t outside,
      float4 levels,float4 edge,float4 screen,float4 tint,float4 flags,coreimage::destination d) {
        float3 c = src.rgb/max(0.00001,src.a);
        float3 s = plate.a > 0.001 ? plate.rgb/max(0.00001,plate.a):screen.rgb;
        float q = clamp((matte.r-levels.x)/max(0.00001,levels.y-levels.x),0.0,1.0);
        float a = pow(q,1.0/max(0.001,levels.z));
        if (flags.x>0.5) {
            float k = (flags.x>1.5 && flags.x<2.5) || flags.x>3.5 ? luma(inside.rgb):inside.a;
            a = max(a,flags.x>2.5 ? 1.0-k:k);
        }
        if (flags.y>0.5) {
            float k = (flags.y>1.5 && flags.y<2.5) || flags.y>3.5 ? luma(outside.rgb):outside.a;
            a = min(a,flags.y>2.5 ? k:1.0-k);
        }
        a = clamp(a,0.0,1.0);
        float alpha = src.a*a;
        int mode = int(flags.z+0.5);
        if (mode == 1) return float4(float3(alpha),1.0);
        if (mode == 2) return float4(float3(4.0*alpha*(1.0-alpha)),1.0);
        float3 raw = max((c-s*(1.0-a))/max(0.0001,a),0.0);
        float3 color = mix(c, min(raw,max(1.0,c)),edge.y);
        float3 channel = s-float3(min(s.r,min(s.g,s.b)));
        float spread = max(channel.r,max(channel.g,channel.b));
        float3 axis = channel/max(spread,0.0001);
        float dominant = dot(color,axis)/max(0.001,axis.r+axis.g+axis.b);
        float3 other = 1.0-axis;
        float average = dot(color,other)/max(0.001,other.r+other.g+other.b);
        float cutoff = max(average,max(color.r*other.r,max(color.g*other.g,color.b*other.b)));
        float overflow = max(0.0,dominant-mix(average,cutoff,edge.w));
        float weight = edge.x*(1.0-smoothstep(edge.z,edge.z+0.15,a))*smoothstep(0.02,0.18,spread);
        float3 removed = overflow*axis*weight;
        float3 cleaned = color-removed+luma(removed)*levels.w+2.0*(tint.rgb-0.5)*overflow*weight;
        if (mode == 3) return float4(abs(c-cleaned)*src.a,1.0);
        if (mode == 4) {
            float2 grid = floor(d.coord()/max(2.0,flags.w));
            float bg = 0.28 + 0.27*step(0.5,fract((grid.x+grid.y)*0.5));
            return float4(max(0.0,cleaned)*alpha + bg*(1.0-alpha),1.0);
        }
        return float4(max(0.0,cleaned)*alpha,alpha);
    }

    """
}

extension FrameRenderer {
    func screenKey(_ input:CIImage,_ spec:ScreenKeyer,time:Double,size:CGSize,
                   reference:(UUID)->CIImage?) -> CIImage {
        guard spec.enabled else { return input }
        let rect = CGRect(origin:.zero,size:size),unit = min(size.width,size.height)/1080
        let clear = CIImage(color:.clear).cropped(to:rect)
        let s = spec.sample(time)
        if spec.view == .source { return input.composited(over:CIImage(color:.black)).cropped(to:rect) }
        let plate = spec.mode == .luma ? nil:(spec.plate.flatMap(reference) ?? spec.still.flatMap { PlateImages.image($0,size:size) })
        guard (spec.mode != .difference || plate != nil),
              let pull = Kernels.kernel("screenPull") as? CIColorKernel,
              let finish = Kernels.kernel("screenFinish") as? CIColorKernel else { return input }
        func rgb(_ v:RGBA) -> CIVector { CIVector(x:v.r,y:v.g,z:v.b) }
        func rgba(_ v:RGBA) -> CIVector { CIVector(x:v.r,y:v.g,z:v.b,w:1) }
        func prefilter(_ image:CIImage) -> CIImage {
            let strength = spec.denoise*unit
            return strength < 0.1 ? image:image.clampedToExtent().applyingGaussianBlur(sigma:strength).cropped(to:rect)
        }
        let mode:CGFloat = switch spec.mode { case .hue:0;case .screen:1;case .luma:2;case .difference:3 }
        var args:[Any] = [prefilter(input),plate.map(prefilter) ?? clear,
            CIVector(x:mode,y:s.threshold,z:s.softness,w:spec.shadows),
            CIVector(x:Double(spec.samples.count+1),y:spec.balance,z:spec.invert ? 1:0,w:0),rgb(s.color)]
        for i in 0..<7 { args.append(rgb(i < spec.samples.count ? spec.samples[i]:s.color)) }
        guard var matte = pull.apply(extent:rect,arguments:args) else { return input }
        if spec.view == .before { return matte }
        if spec.median { matte = matte.clampedToExtent().applyingFilter("CIMedianFilter").cropped(to:rect) }
        if abs(s.shrink*unit) >= 0.5 {
            matte = matte.clampedToExtent().applyingFilter(s.shrink > 0 ? "CIMorphologyMinimum":"CIMorphologyMaximum",
                                                            parameters:["inputRadius":min(100,abs(s.shrink*unit))]).cropped(to:rect)
        }
        if s.blur*unit > 0.1 { matte = matte.clampedToExtent().applyingGaussianBlur(sigma:s.blur*unit).cropped(to:rect) }
        func mask(_ link:LayerMatte?) -> (CIImage,Double) {
            guard let link,let image = reference(link.source) else { return (clear,0) }
            let flag:Double = switch link.mode { case .alpha:1;case .luma:2;case .inverseAlpha:3;case .inverseLuma:4 }
            return (image,flag)
        }
        let inside = mask(spec.keep),outside = mask(spec.remove)
        let view:Double = switch spec.view { case .alpha:1;case .fringe:2;case .spill:3;case .check:4;default:0 }
        let levels = CIVector(x:s.floor,y:s.ceiling,z:s.gamma,w:spec.protectLights)
        let edge = CIVector(x:s.spill,y:s.rebuild,z:spec.spillRange,w:spec.balance)
        let flags = CIVector(x:inside.1,y:outside.1,z:view,w:unit*48)
        return finish.apply(extent:rect,arguments:[input,matte,plate ?? clear,inside.0,outside.0,levels,edge,
                                                  rgba(s.color),rgba(spec.tint),flags]) ?? input
    }
}
