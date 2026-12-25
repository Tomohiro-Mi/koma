/// 切り替え効果。a が前、b が後、p が進み具合（0…1）。
extension Kernels {
    static let transitionSource: String = {
        func t(_ name: String, _ body: String) -> String {
            "[[stitchable]] float4 tr_\(name)(coreimage::sampler a, coreimage::sampler b, float p, float2 size, coreimage::destination d) {\n"
                + "  float2 uv = d.coord() / size; float ar = size.x / size.y;\n\(body)\n}\n"
        }
        // 形で切り抜いて見せる系統
        func shape(_ name: String, _ sd: String) -> String {
            t(name, """
              float2 q = (uv - 0.5) * float2(ar, 1.0); float e = ease(p); float R = length(float2(ar, 1.0)) * 0.5;
              float sd = \(sd); float w = 0.006;
              return mix(get(a, uv, size), get(b, uv, size), 1.0 - smoothstep(-w, w, sd));
            """)
        }
        func push(_ name: String, _ dir: String) -> String {
            t(name, "  float2 dir = \(dir); float2 q = uv + dir * ease(p); return (q.x >= 0.0 && q.x < 1.0 && q.y >= 0.0 && q.y < 1.0) ? get(a, q, size) : get(b, q - dir, size);")
        }
        func whip(_ name: String, _ dir: String) -> String {
            t(name, """
              float2 dir = \(dir); float e = ease(p); float v = sin(p * 3.14159) * 0.22; float4 c = float4(0.0);
              for (int i = 0; i < 24; i++) { float2 q = uv + dir * (e + v * (float(i) / 23.0 - 0.5)); float side = dot(q, dir); c += (dir.x + dir.y > 0.0 ? side < 1.0 : side <= 0.0) ? getc(a, q, size) : getc(b, q - dir, size); }
              return c / 24.0;
            """)
        }
        return [
            t("dissolve", "  return mix(get(a, uv, size), get(b, uv, size), smoothstep(0.0, 1.0, p));"),
            t("dipBlack", "  float4 c = p < 0.5 ? get(a, uv, size) : get(b, uv, size); float k = abs(p * 2.0 - 1.0); c.rgb *= smoothstep(0.0, 1.0, k); return c;"),
            t("dipWhite", "  float4 c = p < 0.5 ? get(a, uv, size) : get(b, uv, size); float k = 1.0 - smoothstep(0.0, 1.0, abs(p * 2.0 - 1.0)); c.rgb = mix(c.rgb, float3(c.a), k); return c;"),
            t("blurDissolve", """
              float r = sin(p * 3.14159) * 0.035; float4 c = float4(0.0);
              for (int i = 0; i < 28; i++) { float an = float(i) * 2.39996; float rad = sqrt((float(i) + 0.5) / 28.0) * r; float2 q = uv + float2(cos(an) / ar, sin(an)) * rad; c += mix(getc(a, q, size), getc(b, q, size), smoothstep(0.2, 0.8, p)); }
              return c / 28.0;
            """),
            t("lumaFade", "  float4 x = get(a, uv, size), y = get(b, uv, size); float l = luma(x.rgb) * 0.7 + 0.15; float m = smoothstep(l - 0.25, l + 0.25, p * 1.5 - 0.25); return mix(x, y, m);"),
            t("wipeLeft", "  float e = ease(p); return mix(get(a, uv, size), get(b, uv, size), smoothstep(-0.004, 0.004, uv.x - (1.0 - e * 1.01)));"),
            t("wipeRight", "  float e = ease(p); return mix(get(a, uv, size), get(b, uv, size), smoothstep(-0.004, 0.004, e * 1.01 - uv.x));"),
            t("wipeUp", "  float e = ease(p); return mix(get(a, uv, size), get(b, uv, size), smoothstep(-0.004, 0.004, e * 1.01 - uv.y));"),
            t("wipeDown", "  float e = ease(p); return mix(get(a, uv, size), get(b, uv, size), smoothstep(-0.004, 0.004, uv.y - (1.0 - e * 1.01)));"),
            t("wipeDiagonal", "  float x = (uv.x + 1.0 - uv.y) * 0.5; return mix(get(a, uv, size), get(b, uv, size), smoothstep(-0.05, 0.05, ease(p) * 1.1 - 0.05 - x));"),
            t("clock", "  float2 q = (uv - 0.5) * float2(ar, 1.0); float an = atan2(q.x, q.y) / 6.2831853; an = an < 0.0 ? an + 1.0 : an; return mix(get(a, uv, size), get(b, uv, size), smoothstep(-0.003, 0.003, p * 1.006 - 0.003 - an));"),
            t("blinds", "  float n = floor(uv.x * 12.0) / 12.0; float l = clamp(p * 1.7 - n * 0.7, 0.0, 1.0); return fract(uv.x * 12.0) < ease(l) ? get(b, uv, size) : get(a, uv, size);"),
            t("doors", "  float e = ease(p) * 0.5; if (abs(uv.x - 0.5) < e) { float4 c = get(b, (uv - 0.5) * (1.12 - 0.12 * ease(p)) + 0.5, size); c.rgb *= mix(0.45, 1.0, ease(p)); return c; } return get(a, uv.x < 0.5 ? uv + float2(e, 0) : uv - float2(e, 0), size);"),
            t("stripes", "  float row = floor(uv.y * 7.0); float l = ease(clamp(p * 1.7 - row * 0.1, 0.0, 1.0)); bool dirL = fmod(row, 2.0) < 1.0; float x = dirL ? uv.x : 1.0 - uv.x; float2 q = dirL ? uv + float2(1.0 - l, 0.0) : uv - float2(1.0 - l, 0.0); return x < l ? get(b, q, size) : get(a, uv, size);"),
            push("pushLeft", "float2(1, 0)"), push("pushRight", "float2(-1, 0)"), push("pushUp", "float2(0, -1)"), push("pushDown", "float2(0, 1)"),
            t("coverLeft", "  float e = ease(p); float edge = 1.0 - e; if (uv.x >= edge) return get(b, uv - float2(edge, 0), size); float4 c = get(a, (uv - 0.5) * (1.0 + 0.12 * e) + 0.5 + float2(e * 0.12, 0), size); c.rgb *= 1.0 - 0.55 * e - 0.4 * exp(-(edge - uv.x) * 18.0) * step(0.001, e); return max(c, float4(0.0)) ;"),
            t("reveal", "  float e = ease(p); float edge = 1.0 - e; if (uv.x < edge) return get(a, uv + float2(e, 0), size); float4 c = get(b, (uv - 0.5) * (1.12 - 0.12 * e) + 0.5, size); c.rgb *= (0.5 + 0.5 * e) * (1.0 - 0.5 * exp(-(uv.x - edge) * 18.0) * (1.0 - e)); return c;"),
            whip("whipLeft", "float2(1, 0)"), whip("whipUp", "float2(0, -1)"),
            t("zoomIn", "  float e = ease(p); float4 x = getc(a, (uv - 0.5) / (1.0 + e * 1.4) + 0.5, size), y = get(b, (uv - 0.5) / (0.55 + 0.45 * e) + 0.5, size); float m = smoothstep(0.3, 0.75, p); return over(y * m, x * (1.0 - m * m));"),
            t("zoomOut", "  float e = ease(p); float4 x = get(a, (uv - 0.5) / max(0.05, 1.0 - e * 0.6) + 0.5, size), y = getc(b, (uv - 0.5) / (1.9 - 0.9 * e) + 0.5, size); float m = smoothstep(0.25, 0.7, p); return over(x * (1.0 - m), y * smoothstep(0.1, 0.6, p));"),
            t("zoomBlur", """
              float s = sin(p * 3.14159) * 0.32; float e = ease(p); float2 q = uv - 0.5; float4 c = float4(0.0); float j = hash2(d.coord()) * 0.04;
              for (int i = 0; i < 24; i++) { float k = 1.0 - s * (float(i) / 24.0 + j); c += mix(getc(a, q * k / (1.0 + e * 0.5) + 0.5, size), getc(b, q * k / (0.7 + e * 0.3 + (1.0 - e) * 0.8) + 0.5, size), smoothstep(0.35, 0.65, p)); }
              return c / 24.0;
            """),
            t("spin", """
              float e = ease(p); float4 c = float4(0.0); float s = sin(p * 3.14159) * 0.35; float2 asp = float2(ar, 1.0); float2 q = (uv - 0.5) * asp;
              for (int i = 0; i < 16; i++) { float o = s * (float(i) / 15.0 - 0.5); float an = 3.14159 * 0.5; c += e < 0.5 ? getm(a, rot(q, e * an + o) / asp + 0.5, size) : getm(b, rot(q, (e - 1.0) * an + o) / asp + 0.5, size); }
              return c / 16.0;
            """),
            t("spinZoom", """
              float e = ease(p); float4 c = float4(0.0); float s = sin(p * 3.14159) * 0.5; float2 asp = float2(ar, 1.0); float2 q = (uv - 0.5) * asp; float z = 1.0 - sin(p * 3.14159) * 0.55;
              for (int i = 0; i < 18; i++) { float o = s * (float(i) / 17.0 - 0.5); float an = 3.14159; c += e < 0.5 ? getm(a, rot(q * z, e * an + o) / asp + 0.5, size) : getm(b, rot(q * z, (e - 1.0) * an + o) / asp + 0.5, size); }
              return c / 18.0;
            """),
            t("bounceIn", "  float s = max(0.001, outBack(p)); float4 x = get(a, uv, size); x.rgb *= 1.0 - 0.6 * smoothstep(0.0, 0.6, p); return over(get(b, (uv - 0.5) / s + 0.5, size), x);"),
            shape("circleOpen", "length(q) - e * (R + 0.02) "),
            shape("circleClose", "((1.0 - e) * (R + 0.02)) - length(q)"),
            shape("heart", "e <= 0.0 ? 1.0 : sdHeart(q / (e * 4.2 * R)) "),
            shape("star", "e <= 0.0 ? 1.0 : sdStar(q, e * 3.0 * R, 0.45)"),
            shape("diamond", "abs(q.x) + abs(q.y) - e * (ar + 1.0) * 0.505"),
            t("hexagon", """
              float2 q = (uv - 0.5) * float2(ar, 1.0) * 9.0; float2 s = float2(1.0, 1.7320508); float4 h = floor(float4(q, q - float2(0.5, 0.8660254)) / s.xyxy) + 0.5; float4 c = float4(q - h.xy * s, q - (h.zw + 0.5) * s);
              float2 id = dot(c.xy, c.xy) < dot(c.zw, c.zw) ? h.xy : h.zw + 9.7; float2 loc = dot(c.xy, c.xy) < dot(c.zw, c.zw) ? c.xy : c.zw; float2 al = abs(loc); float hex = max(dot(al, s * 0.5), al.x);
              float start = length(q) / 14.0 * 0.55 + hash2(id) * 0.15; float l = clamp((p - start) / 0.3, 0.0, 1.0); return hex < l * 0.52 ? get(b, uv, size) : get(a, uv, size);
            """),
            t("checker", "  float2 g = float2(floor(ar * 6.0 + 0.5), 6.0); float2 id = floor(uv * g); float2 f = abs(fract(uv * g) - 0.5) * 2.0; float st = fmod(id.x + id.y, 2.0) * 0.35 + (id.x / g.x) * 0.25; float l = ease(clamp((p - st) / 0.4, 0.0, 1.0)); return max(f.x, f.y) < l + 0.001 * step(0.999, l) ? get(b, uv, size) : get(a, uv, size);"),
            t("mosaic", "  float k = 1.0 - abs(p * 2.0 - 1.0); float n = mix(size.y * 0.5, 12.0, pow(k, 0.35)); float2 g = float2(n * ar, n); float2 q = k < 0.01 ? uv : (floor(uv * g) + 0.5) / g; return mix(getc(a, q, size), getc(b, q, size), smoothstep(0.4, 0.6, p));"),
            t("flash", "  float4 c = p < 0.4 ? get(a, uv, size) : get(b, uv, size); float k = p < 0.4 ? pow(p / 0.4, 3.0) : pow(1.0 - (p - 0.4) / 0.6, 2.0); return float4(min(c.rgb + k * c.a * float3(1.0, 0.98, 0.94), float3(c.a)), c.a);"),
            t("filmBurn", """
              float4 c = mix(get(a, uv, size), get(b, uv, size), smoothstep(0.35, 0.65, p + (fbm(uv * 3.0) - 0.5) * 0.4)); float env = sin(p * 3.14159);
              float n = fbm(uv * float2(1.6, 0.9) + float2(p * 2.2, p * 0.6)); float x = uv.x - (p * 1.8 - 0.4); float band = exp(-x * x * 5.0); float k = env * smoothstep(0.25, 0.85, n * 0.7 + band * 0.75);
              float3 burn = mix(float3(1.0, 0.25, 0.04), float3(1.0, 0.86, 0.5), smoothstep(0.3, 0.95, k)); return float4(min(1.0 - (1.0 - c.rgb) * (1.0 - burn * k * 1.5), float3(1.0)) * c.a, c.a);
            """),
            t("lightSweep", "  float x = uv.x + (uv.y - 0.5) * 0.35; float e = ease(p) * 1.8 - 0.4; float4 c = mix(get(a, uv, size), get(b, uv, size), smoothstep(-0.12, 0.12, e - x)); float k = exp(-pow((x - e) * 7.0, 2.0)); return float4(min(c.rgb + k * float3(1.0, 0.94, 0.8) * c.a, float3(c.a)), c.a);"),
            t("exposure", "  float4 c = p < 0.5 ? get(a, uv, size) : get(b, uv, size); float k = 1.0 - abs(p * 2.0 - 1.0); k = smoothstep(0.0, 1.0, k); float3 q = c.rgb / max(0.02, 1.0 - k * 0.98) + k * k * k * 0.25 * c.a; return float4(min(q, float3(c.a)), c.a);"),
            t("glitch", """
              float k = sin(p * 3.14159); float t = floor(p * 14.0); float row = floor(uv.y * (6.0 + hash1(t) * 22.0)); float s = (hash2(float2(row, t)) - 0.5) * step(0.55, hash2(float2(row + 3.1, t))) * 0.35 * k; float cs = 0.018 * k;
              float2 q = uv + float2(s, 0); bool second = hash2(float2(floor(uv.y * 9.0), t + 5.0)) < p * 1.2 - 0.1; 
              float4 m = second ? getc(b, q, size) : getc(a, q, size); float r = second ? getc(b, q + float2(cs, 0), size).r : getc(a, q + float2(cs, 0), size).r; float bl = second ? getc(b, q - float2(cs, 0), size).b : getc(a, q - float2(cs, 0), size).b; return float4(min(float3(r, m.g, bl), float3(m.a)), m.a);
            """),
            t("rgbSplit", "  float k = sin(p * 3.14159) * 0.09; float m = smoothstep(0.3, 0.7, p); float2 o = float2(k, k * 0.35); float4 c = mix(getc(a, uv, size), getc(b, uv, size), m); float r = mix(getc(a, uv + o, size).r, getc(b, uv + o, size).r, m), bl = mix(getc(a, uv - o, size).b, getc(b, uv - o, size).b, m); return float4(min(float3(r, c.g, bl), float3(c.a)), c.a);"),
            t("noise", "  float n = fbm(uv * float2(ar, 1.0) * 6.0); float e = p * 1.3 - 0.15; float4 c = mix(get(a, uv, size), get(b, uv, size), smoothstep(n - 0.015, n + 0.015, e)); float g = exp(-abs(e - n) * 55.0) * sin(p * 3.14159); return float4(min(c.rgb + g * float3(1.0, 0.75, 0.3) * c.a, float3(c.a)), c.a);"),
            t("scanline", "  float row = floor(uv.y * 90.0); float s = fmod(row, 2.0) < 1.0 ? 1.0 : -1.0; float e = ease(p); float2 q = uv + float2(s * e, 0); return (q.x >= 0.0 && q.x <= 1.0) ? get(a, q, size) : get(b, q - float2(s, 0), size);"),
            t("ripple", "  float2 q = (uv - 0.5) * float2(ar, 1.0); float r = length(q); float k = sin(p * 3.14159); float w = sin(r * 42.0 - p * 22.0) * 0.022 * k; float2 o = r > 0.0 ? q / r * w / float2(ar, 1.0) : float2(0.0); return mix(getc(a, uv + o, size), getc(b, uv + o, size), smoothstep(0.25, 0.75, p)) ;"),
            t("swirl", "  float2 asp = float2(ar, 1.0); float2 q = (uv - 0.5) * asp; float r = length(q); float k = sin(p * 3.14159); float2 s = rot(q, k * 5.0 * exp(-r * 2.6)) / asp + 0.5; return mix(getm(a, s, size), getm(b, s, size), smoothstep(0.35, 0.65, p));"),
            t("cube", """
              float e = ease(p); float edge = 1.0 - e; float dip = 0.16;
              if (uv.x < edge) { float x = uv.x / max(edge, 0.001); float s = 1.0 - dip * e * (1.0 - x) * 2.0; float y = (uv.y - 0.5) / max(0.2, s) + 0.5; float4 c = get(a, float2(x, y), size); c.rgb *= 1.0 - 0.6 * e; return c; }
              float x = (uv.x - edge) / max(e, 0.001); float s = 1.0 - dip * edge * x * 2.0; float y = (uv.y - 0.5) / max(0.2, s) + 0.5; float4 c = get(b, float2(x, y), size); c.rgb *= 1.0 - 0.6 * edge; return c;
            """),
            t("flip", "  float e = ease(p); float an = e * 3.14159; float c = abs(cos(an)); float x = (uv.x - 0.5) / max(c, 0.001); float persp = 1.0 + x * sin(an) * 0.5; float2 q = float2(x / max(0.3, persp) + 0.5, (uv.y - 0.5) / max(0.3, persp) + 0.5); float4 o = e < 0.5 ? get(a, q, size) : get(b, q, size); o.rgb *= 0.55 + 0.45 * c; return o;"),
            t("film", """
              float e = ease(p) * 4.0; float v = sin(p * 3.14159) * 0.10; float4 c = float4(0.0);
              for (int i = 0; i < 14; i++) { float y = uv.y - e + v * (float(i) / 13.0 - 0.5); float k = floor(y); float2 q = float2(uv.x, y - k); if (q.y < 0.03 && e > 0.001 && e < 3.999) { c += float4(0, 0, 0, 1); continue; } bool first = k > -0.5 || (k < -1.5 && k > -2.5); c += first ? getc(a, q, size) : getc(b, q, size); }
              return c / 14.0;
            """),
            t("ink", """
              float2 q = (uv - 0.5) * float2(ar, 1.0); float n = fbm(q * 3.2 + 4.0) + 0.45 * fbm(q * 11.0); float r = length(q) * 0.62 + (n - 0.72) * 0.75; float e = p * 1.75 - 0.42; float m = smoothstep(r - 0.03, r + 0.03, e);
              float4 c = mix(get(a, uv, size), get(b, uv, size), m); float edge = exp(-abs(e - r) * 26.0) * sin(min(1.0, p * 1.1) * 3.14159); c.rgb *= 1.0 - edge * 0.55; return c;
            """),
        ].joined()
    }()
}
