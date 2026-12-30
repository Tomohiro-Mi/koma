import CoreImage
import KomaCore

extension Kernels {
    static let lensSource = """
    [[stitchable]] float4 lensCorrection(coreimage::sampler source,float2 size,float4 centerScale,
                float4 radial,float4 skew,float4 optics,float2 flags,coreimage::destination dest) {
        float2 uv = dest.coord()/size;
        uv.y = 1.0-uv.y;
        float2 center = centerScale.xy;
        float2 q = (uv-center)*centerScale.zw/optics.x;
        float2 v = q;
        float k1 = radial.x, k2 = radial.y, k3 = radial.z, p1 = skew.x, p2 = skew.y;
        if (flags.x<0.5) {
            float len = length(v);
            if (radial.w>0.5 && len>0.000001) v *= atan(len)/len;
            float d = dot(v,v);
            float r = 1.0+d*(k1+d*(k2+d*k3));
            float2 offset = float2(2.0*p1*v.x*v.y+p2*(d+2.0*v.x*v.x),p1*(d+2.0*v.y*v.y)+2.0*p2*v.x*v.y);
            v = v*r+offset;
        } else {
            for (int k = 0;k<14;++k) {
                float x = v.x, y = v.y, d = dot(v,v);
                float r = 1.0+d*(k1+d*(k2+d*k3)), g = 2.0*(k1+2.0*k2*d+3.0*k3*d*d);
                float a = r + g*x*x + 2.0*p1*y + 6.0*p2*x;
                float b = g*x*y + 2.0*p1*x + 2.0*p2*y;
                float c = r + g*y*y + 6.0*p1*y + 2.0*p2*x;
                float det = a*c-b*b;
                if (det<=0.00000001 || a<=0.0 || c<=0.0) return float4(0);
                float dx = x*r+2.0*p1*x*y+p2*(d+2.0*x*x)-q.x;
                float dy = y*r+p1*(d+2.0*y*y)+2.0*p2*x*y-q.y;
                float2 dv = float2(c*dx-b*dy,a*dy-b*dx)/det;
                v -= dv;
                if (dot(dv,dv)<1e-14) break;
                if (k==13 && dot(dv,dv)>1e-8) return float4(0);
            }
            float len = length(v);
            if (radial.w>0.5 && len>0.000001) {
                if (len>=1.5706963) return float4(0);
                v *= tan(len)/len;
            }
        }
        float2 d = v/centerScale.zw;
        float2 t = center+d, red = center+d*(1.0+optics.y), blue = center+d*(1.0+optics.z);
        t.y = 1.0-t.y;red.y = 1.0-red.y;blue.y = 1.0-blue.y;
        float4 px = flags.y>1.5 ? getm(source,t,size) : (flags.y>0.5 ? getc(source,t,size):get(source,t,size));
        if (optics.y!=0.0) {
            float4 r = flags.y>1.5 ? getm(source,red,size) : (flags.y>0.5 ? getc(source,red,size):get(source,red,size));
            px.r = r.r*px.a/max(0.000001,r.a);
        }
        if (optics.z!=0.0) {
            float4 b = flags.y>1.5 ? getm(source,blue,size) : (flags.y>0.5 ? getc(source,blue,size):get(source,blue,size));
            px.b = b.b*px.a/max(0.000001,b.a);
        }
        px.rgb *= exp2(optics.w*min(1.5,dot(q,q)));
        return px;
    }
    """
}

extension FrameRenderer {
    func lensPass(_ input:CIImage,_ lens:LensProfile,time:Double,size:CGSize) -> CIImage {
        guard lens.enabled else { return input }
        let m = lens.model(at:time,size:size),rect = CGRect(origin:.zero,size:size)
        let edge = lens.edge == .clear ? 0.0:(lens.edge == .extend ? 1.0:2.0)
        let zoom = lens.zoom.sample(time),red = lens.red.sample(time),blue = lens.blue.sample(time),fall = lens.falloff.sample(time)
        if zoom == 1 && red == 0 && blue == 0 && fall == 0 && !m.fish &&
            m.k1 == 0 && m.k2 == 0 && m.k3 == 0 && m.p1 == 0 && m.p2 == 0 { return input }
        let values:[Any] = [
            input,CIVector(x:size.width,y:size.height),
            CIVector(x:m.center.x,y:m.center.y,z:m.ratio.x,w:m.ratio.y),
            CIVector(x:m.k1,y:m.k2,z:m.k3,w:m.fish ? 1:0),
            CIVector(x:m.p1,y:m.p2,z:0,w:0),
            CIVector(x:zoom,y:red,z:blue,w:fall),
            CIVector(x:lens.reversed ? 1:0,y:edge)
        ]
        return Kernels.kernel("lensCorrection")?.apply(extent:rect,roiCallback:{ _,_ in rect },arguments:values) ?? input
    }
}
