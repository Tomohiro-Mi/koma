import Foundation
import KomaCore
import CoreImage

extension Kernels {
    static let portraitSource = """
    [[stitchable]] float4 eyeShift(coreimage::sampler src, float4 le, float4 re, float4 eyes, float4 pupil, coreimage::destination d) {
        float2 p = d.coord();
        float4 result = src.sample(src.transform(p));
        for (int i=0;i<2;i++) {
            float4 e = i == 0 ? le:re;
            float h = i == 0 ? eyes.z:eyes.w;
            float2 o = i == 0 ? pupil.xy:pupil.zw;
            float2 v = float2(e.w,-e.z);
            float n = max(1.0,dot(e.zw,e.zw));
            float2 q = float2(dot(p-e.xy,e.zw),dot(p-e.xy,v))/n;
            float2 to = o+eyes.xy;
            if (abs(q.x)>0.53 || abs(q.y)>h*0.74) continue;
            // Keep the interior of the iris rigid. Move the sclera out to
            // the corners with a monotone piecewise-linear horizontal map.
            float side = q.x < to.x ? to.x+0.53:0.53-to.x;
            float side0 = q.x < to.x ? o.x+0.53:0.53-o.x;
            float center = min(0.212,0.86*min(side,side0));
            float x = abs(q.x-to.x);
            float w = 1.0-clamp((x-center)/max(0.001,side-center),0.0,1.0);
            float dome = sqrt(max(0.0,1.-q.x*q.x*3.56));
            float hz = h*(q.y<0.0 ? 0.61:0.545);
            float y = abs(q.y)/max(0.015,hz*dome);
            float wx = w;
            float wy = w*(1.0-smoothstep(0.21,1.14,y));
            float2 shift = eyes.x*e.zw*wx+eyes.y*v*wy;
            float4 moved = src.sample(src.transform(p-shift));
            result = mix(result,moved,1.0-smoothstep(0.93,1.19,y));
        }
        return result;
    }
    [[stitchable]] float4 portraitMix(coreimage::sample_t src,coreimage::sample_t replacement,
                       float4 box, float4 flags, coreimage::destination d) {
        float2 q = abs(d.coord()-box.xy)/max(box.zw,float2(0.001));
        float v = flags.y > 0.5 ? max(q.x,q.y):length(q);
        float mask = 1.0-smoothstep(1.0-clamp(flags.x,0.0001,0.95),1.0,v);
        return mix(src,replacement,mask*flags.z);
    }
    """
}

extension FrameRenderer {
    func portraitPass(_ image:CIImage,_ rig:Portrait,time:Double,size:CGSize) -> CIImage {
        let rect = CGRect(origin:.zero,size:size)
        var result = image
        func solid(_ c:RGBA) -> CIImage {
            CIImage(color:CIColor(red:c.r,green:c.g,blue:c.b,alpha:1)).cropped(to:rect)
        }
        let obscured = solid(RGBA(0.06,0.07,0.08))
        var active = [(Portrait.Track,Portrait.Detection)]()
        for track in rig.tracks where track.mode != .idle {
            if let f = track.sample(time) { active.append((track,f)) }
            else if rig.coverGaps && track.mode.hides { return obscured }
        }
        guard !active.isEmpty else { return result }
        let blend = Kernels.kernel("portraitMix") as? CIColorKernel
        // Always do redaction last. A later local retouch cannot reintroduce a
        // part of the image that was already covered by another track.
        for (track,f) in active.filter({ !$0.0.mode.hides })+active.filter({ $0.0.mode.hides }) {
            let box = f.rect.rect(in:size),basis = max(1,max(box.width,box.height))
            let amount = track.amount.sample(time).clamped(to:0...1)
            var area = box.insetBy(dx:-box.width*track.margin,dy:-box.height*track.margin)
            let replacement:CIImage
            switch track.mode {
            case .idle:continue
            case .gaze:
                guard let kernel = Kernels.kernel("eyeShift"),let a = f.left,let b = f.right,
                      let (u,v) = track.correction(f,at:time),abs(u)+abs(v)>0.00001 else { continue }
                func vector(_ e:Portrait.Eye)->CIVector {
                    CIVector(x:e.x*size.width,y:(1-e.y)*size.height,z:e.dx*size.width,w:-e.dy*size.height)
                }
                let params = CIVector(x:u,y:v,z:a.opening,w:b.opening)
                let pupil = CIVector(x:a.u,y:a.v,z:b.u,w:b.v)
                let pad = 2+max(hypot(a.dx*size.width,a.dy*size.height),hypot(b.dx*size.width,b.dy*size.height))*0.25
                result = kernel.apply(extent:rect,roiCallback:{ _,r in r.insetBy(dx:-pad,dy:-pad) },
                                      arguments:[result,vector(a),vector(b),params,pupil]) ?? result
                continue
            case .light:
                var next = result
                if track.smooth > 0 {
                    let amt = track.smooth
                    next = result.clampedToExtent().applyingFilter("CINoiseReduction",parameters:[
                        "inputNoiseLevel":0.01+amt*0.12,"inputSharpness":max(0,0.4-amt*0.3)
                    ]).cropped(to:rect)
                }
                replacement = next.applyingFilter("CIExposureAdjust",parameters:["inputEV":track.lift.sample(time)*2])
            case .blur:
                replacement = result.clampedToExtent().applyingGaussianBlur(sigma:max(3,basis*(0.017+amount*0.13))).cropped(to:rect)
            case .mosaic:
                replacement = result.clampedToExtent().applyingFilter("CIPixellate",parameters:[
                    "inputScale":max(3,basis*(0.025+amount*0.16)),"inputCenter":CIVector(x:box.midX,y:box.midY)
                ]).cropped(to:rect)
            case .cover:replacement = solid(track.color)
            case .bar:
                let y:Double
                if let a = f.left,let b = f.right { y = (1-0.5*(a.y+b.y))*size.height }
                else { y = box.minY+box.height*0.66 }
                let h = box.height*(0.15+amount*0.26)
                area = CGRect(x:area.minX,y:y-h/2,width:area.width,height:h)
                replacement = solid(track.color)
            }
            let boxVector = CIVector(x:area.midX,y:area.midY,z:area.width/2,w:area.height/2)
            let cfg = CIVector(x:track.edge,y:track.mode == .bar ? 1:0,z:track.mode == .light ? amount:1,w:0)
            let previous = result
            result = blend?.apply(extent:rect,arguments:[previous,replacement,boxVector,cfg]) ?? (track.mode.hides ? obscured:previous)
        }
        return result
    }
}

