import Foundation

extension Kernels {
    static let compositeSource = """
    [[stitchable]] float4 nodePaint(float4 a, float4 b, float4 setup, float4 t, float2 size, coreimage::destination d) {
        float2 p = d.coord();
        float factor = 0.0;
        if (setup.x < 0.5) {
            float2 v = float2(cos(t.x),-sin(t.x));
            float2 rel = p-float2(setup.y,1-setup.z)*size;
            factor = clamp(0.5+dot(rel,v)/max(1.0,setup.w*dot(abs(v),size)),0.0,1.0);
        } else {
            float2 x = (p-size*setup.yz)/max(1.0,setup.w);
            float n = fbm(x+float2(0.5*t.x,0.17*t.x)+1.9*fbm(x*1.3-0.12*t.x));
            factor = smoothstep(t.y-t.z*0.5,t.y+t.z*0.5+0.0001,n);
        }
        float4 out = mix(a,b,factor);
        return float4(out.rgb*out.a,out.a);
    }
    [[stitchable]] float4 nodeCombine(coreimage::sample_t s,coreimage::sample_t other,
               float4 opt,float4 v,float4 c,float4 t) {
        int mode = int(opt.x+0.5);
        float3 a = s.rgb/max(0.00001,s.a), b = other.rgb/max(0.00001,other.a);
        float3 value = a;
        float opacity = s.a;
        if (mode == 0) {
            float table[12] = {a.r,a.g,a.b,s.a,luma(a),b.r,b.g,b.b,other.a,luma(b),0.0,1.0};
            int4 channel = int4(clamp(v,0.0,11.0)+0.5);
            value = float3(table[channel.x],table[channel.y],table[channel.z]);
            opacity = clamp(table[channel.w],0.0,1.0);
        } else if (mode == 1) {
            int math = int(opt.y+0.5);
            if (math >= 7) {
                if (math == 7) return s*other.a;
                if (math == 8) return s*(1.0-other.a);
                return s*(1.0-other.a)+other*(1.0-s.a);
            }
            float3 m = a+b;
            if (math == 1) m = a-b;
            if (math == 2) m = a*b;
            if (math == 3) m = a/max(b,0.0001);
            if (math == 4) m = min(a,b);
            if (math == 5) m = max(a,b);
            if (math == 6) m = abs(a-b);
            opacity = s.a+other.a-s.a*other.a;
            float3 rgb = m*(s.a*other.a)+s.rgb*(1.0-other.a)+other.rgb*(1.0-s.a);
            return float4(clamp(rgb,0.0,16.0*opacity),opacity);
        } else if (mode == 2) {
            float3 x = a*exp2(v.x);
            x = (x-0.5)*(1.0+v.y)+0.5;
            x = mix(float3(luma(x)),x,1.0+v.z);
            value = turn(x,v.w/360.0);
        } else if (mode == 3) {
            float p = pow(clamp(luma(a),0.0,1.0),exp2((0.5-v.x)*4.0));
            value = mix(c.rgb,t.rgb,p);
            opacity *= mix(c.a,t.a,p);
        } else if (mode == 4) value = 1.0-a;
        else if (mode == 5) { value = c.rgb;opacity *= c.a; }
        else if (mode == 6) { value = float3(s.a);opacity = 1.0; }
        else if (mode == 7) {
            float k = smoothstep(v.x,v.x+max(0.001,v.y),luma(a));
            return s*k;
        } else if (mode == 8) {
            float glow = max(0.0,v.x);
            float alpha = clamp(other.a*glow,0.0,1.0);
            return float4(s.rgb+other.rgb*glow, s.a+alpha*(1.0-s.a));
        } else if (mode == 9) {
            float g = abs(luma(a)-luma(b))+abs(s.a-other.a);
            value = float3(clamp(g*max(0.0,v.x)*7.0,0.0,1.0));opacity = max(s.a,other.a);
        } else if (mode == 10) value = a+v.x*(a-b);
        else if (mode == 11) { opacity = other.r;value = s.a>0.01 ? a:c.rgb; }
        else if (mode == 12) { return over(s,float4(c.rgb,c.a>0.0001 ? 1.0:0.0)*other.r*c.a); }
        else if (mode == 13) { return over(float4(c.rgb,1.0)*max(s.a-other.r,0.0)*c.a,s); }
        else if (mode == 14) { return mix(s,other,v.x); }
        return float4(max(value,0.0)*opacity,opacity);
    }
    [[stitchable]] float4 nodeWrap(coreimage::sample_t src,coreimage::sample_t light,
          coreimage::sample_t inside,float strength,float width) {
        float edge = pow(clamp(1.0-inside.a,0.0,1.0),max(0.2,2.0-1.7*width));
        float3 wrap = light.rgb/max(0.001,light.a);
        return float4(mix(src.rgb,wrap*src.a,clamp(edge*strength*light.a,0.0,1.0)),src.a);
    }
    [[stitchable]] float4 nodeMask(coreimage::sample_t original,coreimage::sample_t result,
          coreimage::sample_t mask,float how,float amount) {
        float a = how < 0.5 ? mask.a:how < 1.5 ? luma(mask.rgb):how < 2.5 ? 1.0-mask.a:1.0-luma(mask.rgb);
        return mix(original,result,clamp(a*amount,0.0,1.0));
    }
    [[stitchable]] float4 nodeWarp(coreimage::sampler src,coreimage::sampler map,
          float4 opt,float4 param,float2 size,coreimage::destination d) {
        float2 p = d.coord(),uv = p/size;
        float unit = min(size.x,size.y);
        float2 center = float2(opt.y,1.0-opt.z)*size;
        float2 rel = p-center;
        int mode = int(opt.x+0.5);
        if (mode == 0) {
            float2 n = float2(sin(param.x),cos(param.x));
            float h = dot(n,rel);
            p -= min(h,0.0)*2.0*n;
        } else if (mode == 1) {
            float4 off = get(map,uv,size);
            float2 dir = 2.0*off.rg-off.a;
            p += dir*param.xy*size*opt.w;
        } else if (mode == 2) {
            float k = length(rel)/max(1.0,unit*param.x);
            float f = 1.0+opt.w*pow(max(0.0,1.0-k*k),2.0);
            p = center+rel*max(f,0.01);
        } else if (mode == 3) {
            float r = length(rel);
            float scale = unit/1080.0;
            float w = sin(r*6.28318530718/max(1.0,param.x)-param.y)*scale*opt.w*6.0;
            p += w*rel/max(0.1,r);
        } else if (mode == 4) {
            p = fract(uv*param.xy+param.zw)*size;
        } else {
            float4 value = get(src,uv,size);
            float3 glow = float3(0.0);
            float alpha = 0.0;
            for (int i=1;i<=24;i++) {
                float v = float(i)/24.0;
                float4 sample = get(src,(p-rel*v*param.x)/size,size);
                float factor = (1.0-v)*smoothstep(param.y,param.y+0.14,luma(sample.rgb));
                glow += sample.rgb*factor;alpha += sample.a*factor;
            }
            float k = max(0.0,opt.w)/11.5;
            return float4(value.rgb+glow*k, value.a+(1.0-value.a)*clamp(alpha*k,0.0,1.0));
        }
        return get(src,p/size,size);
    }

    """
}
