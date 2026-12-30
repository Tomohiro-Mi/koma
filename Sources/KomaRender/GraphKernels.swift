import Foundation

extension Kernels {
    static let graphFunctions = """
    static inline float3 koma_hsl(float3 c) {
        float top = max(max(c.r,c.g),c.b), low = min(min(c.r,c.g),c.b), d = top-low;
        float h = 0.0;
        if (d > 0.00001) {
            if (c.r == top) h = (c.g - c.b) / d;
            else if (c.g == top) h = 2.0 + (c.b - c.r) / d;
            else h = 4.0 + (c.r - c.g) / d;
        }
        return float3(fract(h/6.0),d/max(0.00001,top),luma(c));
    }
    static inline float koma_band(float x,float low,float high,float softness) {
        return 1.0 - smoothstep(0.0,max(0.00001,softness),max(x-high,low-x));
    }

    """
    static let graphSource = """
    [[stitchable]] float4 gradeCDL(coreimage::sample_t input, float3 slopes, float3 offsets, float3 powers, float sat) {
        float3 c = input.rgb / max(input.a,0.00001);
        float3 a = pow(clamp(slopes*c+offsets,0.0,1.0),powers);
        return float4(clamp(mix(float3(luma(a)),a,sat),0.0,1.0) * input.a,input.a);
    }
    [[stitchable]] float4 gradeZone(coreimage::sample_t input, float4 range, float4 color) {
        float3 c = tolinear(max(input.rgb/max(input.a,0.00001),0.0));
        float stops = log2(max(0.0000001,luma(c))/0.18);
        float f = koma_band(stops,range.x-range.y,range.x+range.y,range.z);
        float3 shifted = c * exp2((color.rgb + range.w)*f);
        float3 result = mix(float3(luma(shifted)),shifted,1.0+color.w*f);
        return float4(todisplay(max(result,0.0))*input.a,input.a);
    }
    [[stitchable]] float4 gradeHueInputs(coreimage::sample_t input) {
        float3 c = koma_hsl(clamp(input.rgb/max(0.00001,input.a),0.0,1.0));
        return float4(c.x,c.x,c.z,1.0);
    }
    [[stitchable]] float4 gradeHueOutput(coreimage::sample_t input,coreimage::sample_t mapping) {
        float3 v = clamp(input.rgb/max(0.00001,input.a),0.0,1.0);
        float3 c = koma_hsl(v);
        float3 differences = mapping.rgb - float3(c.x,c.x,c.z);
        float shift = c.x + differences.r*c.y;
        float sat = clamp(c.y*(1.0+2.0*(differences.g+differences.b)),0.0,1.0);
        float3 outRGB = hsv(shift,sat,max(max(v.x,v.y),v.z));
        return float4(outRGB*input.a,input.a);
    }
    [[stitchable]] float4 gradeComposite(coreimage::sample_t input,coreimage::sample_t top,coreimage::sample_t mask,
        float4 hueWindow, float4 satWindow, float4 lumaWindow, float4 options) {
        float3 c = input.rgb/max(input.a,0.00001);
        float3 layer = top.rgb/max(top.a,0.00001);
        float area = options.w > 0.5 ? 1.0-mask.r : mask.r;
        if (hueWindow.w > 0.5) {
            float3 value = koma_hsl(clamp(c,0.0,1.0));
            float hueDistance = abs(fract(value.x-hueWindow.x/360.0+0.5)-0.5)*360.0;
            float w = koma_band(hueDistance,0.0,hueWindow.y,hueWindow.z) *
              koma_band(value.y,satWindow.x,satWindow.y,satWindow.z) *
              koma_band(value.z,lumaWindow.x,lumaWindow.y,lumaWindow.z);
            area *= (satWindow.w > 0.5) ? 1.0-w : w;
        }
        float amount = clamp(area*options.x,0.0,1.0);
        if (options.y > 1.5) return input*amount;
        if (options.y > 0.5) return float4(float3(amount*input.a),1.0);
        int op = int(options.z+0.5);
        if (op == 1) layer += c;
        else if (op == 2) layer *= c;
        else if (op == 3) layer = 1.0-(1.0-layer)*(1.0-c);
        else if (op == 4) layer = abs(c-layer);
        else if (op == 5) layer = max(c,layer);
        else if (op == 6) layer = min(c,layer);
        else if (op == 7) layer = c+(luma(layer)-luma(c));
        else if (op == 8) layer = layer+(luma(c)-luma(layer));
        return float4(mix(c,layer,amount)*input.a,input.a);
    }

    """
}
