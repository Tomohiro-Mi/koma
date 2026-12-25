/// 1枚にかける効果。v = (強さ, 時刻（秒）, 速さ, 拍の中の位置 0…1)
extension Kernels {
    static let effectSource: String = {
        func f(_ name: String, _ body: String) -> String {
            "[[stitchable]] float4 fx_\(name)(coreimage::sampler s, float4 v, float2 size, coreimage::destination d) {\n"
                + "  float2 uv = d.coord() / size; float ar = size.x / size.y; float k = v.x; float t = v.y; float sp = v.z; float bt = v.w;\n\(body)\n}\n"
        }
        return [
            f("radialBlur", "  float2 q = uv - 0.5; float4 c = float4(0.0); float j = hash2(d.coord()) / 22.0; for (int i = 0; i < 22; i++) c += getc(s, q * (1.0 - k * 0.35 * (float(i) / 22.0 + j)) + 0.5, size); return c / 22.0;"),
            f("mirror", "  float x = uv.x > 0.5 ? 1.0 - uv.x : uv.x; return mix(getc(s, uv, size), getc(s, float2(x, uv.y), size), step(0.01, k));"),
            f("kaleido", "  float2 q = (uv - 0.5) * float2(ar, 1.0); float n = 3.0 + floor(k * 7.0); float r = length(q); float an = atan2(q.y, q.x) + t * sp * 0.4; float w = 6.2831853 / n; an = abs(fract(an / w) * w - w * 0.5); float2 p = float2(cos(an), sin(an)) * r; return getm(s, p / float2(ar, 1.0) + 0.5, size);"),
            f("fisheye", "  float2 q = (uv - 0.5) * float2(ar, 1.0); float r2 = dot(q, q); float2 p = q * (1.0 - k * 0.9 * (0.55 - r2)); float2 z = p / float2(ar, 1.0) + 0.5; float4 c = getc(s, z, size); return c * (1.0 - smoothstep(0.7, 1.2, sqrt(r2)) * k);"),
            f("wave", "  float a = k * 0.03; float2 o = float2(sin(uv.y * 14.0 + t * (1.0 + sp * 6.0)), cos(uv.x * 11.0 + t * (0.8 + sp * 5.0))) * a; return getm(s, uv + o * float2(1.0 / ar, 1.0), size);"),
            f("tile", "  float n = 1.0 + floor(1.0 + k * 3.99); return getc(s, fract(uv * n), size);"),
            f("shake", "  float q = t * (4.0 + sp * 16.0); float2 o = float2(vnoise(float2(q, 1.7)) - 0.5, vnoise(float2(q, 9.3)) - 0.5) * k * 0.09; float r = (vnoise(float2(q, 4.4)) - 0.5) * k * 0.07; float2 p = rot((uv - 0.5) * float2(ar, 1.0), r) / float2(ar, 1.0) / (1.0 + k * 0.11) + 0.5 + o; return getm(s, p, size);"),
            f("pulse", "  float e = exp(-bt * 5.0) * k * 0.16; return getc(s, (uv - 0.5) / (1.0 + e) + 0.5, size);"),
            f("flashBeat", "  float4 c = getc(s, uv, size); float e = exp(-bt * 7.0) * k * 0.8; return float4(min(c.rgb + e * c.a * 0.8, float3(c.a)), c.a);"),
            f("strobe", "  float4 c = getc(s, uv, size); float on = step(0.5, fract(t * (3.0 + sp * 12.0))); c.rgb *= 1.0 - k * on; return c;"),
            f("swing", "  float a = sin(t * (1.0 + sp * 5.0)) * k * 0.12; float2 p = rot((uv - float2(0.5, 1.0)) * float2(ar, 1.0), a) / float2(ar, 1.0) / (1.0 + k * 0.22) + float2(0.5, 1.0); return getm(s, p, size);"),
            f("glitch", """
              float q = floor(t * (6.0 + sp * 18.0)); float on = step(1.0 - 0.75 * k, hash1(q * 0.713 + 1.0)); float row = floor(uv.y * (5.0 + hash1(q) * 30.0)); float o = (hash2(float2(row, q)) - 0.5) * step(0.65, hash2(float2(row + 2.0, q))) * 0.28 * k * on; float cs = (0.004 + 0.02 * on) * k;
              float2 p = uv + float2(o, 0); float4 c = getc(s, p, size); return float4(min(float3(getc(s, p + float2(cs, 0), size).r, c.g, getc(s, p - float2(cs, 0), size).b), float3(c.a)), c.a);
            """),
            f("rgbShift", "  float cs = k * 0.022 * (0.75 + 0.25 * sin(t * sp * 6.0)); float2 o = float2(cs, cs * 0.3); float4 c = getc(s, uv, size); return float4(min(float3(getc(s, uv + o, size).r, c.g, getc(s, uv - o, size).b), float3(c.a)), c.a);"),
            f("vhs", """
              float row = floor(uv.y * 240.0); float wob = (vnoise(float2(row * 0.09, t * 2.0)) - 0.5) * 0.006 * k + (hash2(float2(row, floor(t * 24.0))) - 0.5) * 0.0022 * k; float tear = smoothstep(0.06, 0.0, abs(uv.y - fract(t * 0.11 + 0.2))) * 0.02 * k * (hash2(float2(row, floor(t * 30.0))) - 0.3);
              float2 p = uv + float2(wob + tear, 0); float4 c = getc(s, p, size); float3 y = float3(0.0); for (int i = 0; i < 6; i++) y += getc(s, p + float2((float(i) - 1.0) * 0.0032 * k, 0), size).rgb; y /= 6.0; float l = luma(c.rgb); float3 q = l + (y - luma(y)) * (1.0 + 0.25 * k); q.r = mix(q.r, getc(s, p + float2(0.004 * k, 0), size).r, 0.35 * k);
              q *= 1.0 - 0.13 * k * step(0.5, fract(uv.y * 240.0)); q += (hash2(floor(d.coord() / max(1.0, size.y / 480.0)) + floor(t * 30.0) * 3.1) - 0.5) * 0.11 * k * c.a; q += smoothstep(0.985, 1.0, hash2(float2(floor(uv.y * 160.0), floor(t * 15.0)))) * step(0.82, vnoise(float2(uv.x * 30.0, t * 9.0))) * 0.5 * k * c.a;
              return float4(clamp(q, 0.0, c.a), c.a);
            """),
            f("scanlines", "  float4 c = getc(s, uv, size); float l = 0.5 + 0.5 * cos(uv.y * 6.2831853 * 270.0); c.rgb *= 1.0 - k * 0.55 * l; c.rgb *= 1.0 + 0.06 * k * sin(uv.y * 9.0 - t * (1.0 + sp * 8.0)); return float4(min(c.rgb * (1.0 + 0.2 * k), float3(c.a)), c.a);"),
            f("mosaic", "  float n = mix(110.0, 9.0, pow(k, 0.55)); float2 g = float2(n * ar, n); return getc(s, (floor(uv * g) + 0.5) / g, size);"),
            f("oldFilm", """
              float q = floor(t * 16.0); float2 o = float2((hash1(q) - 0.5) * 0.004, (hash1(q + 7.0) - 0.5) * 0.007) * k; float4 c = getc(s, uv + o, size); float l = luma(c.rgb); float3 tone = float3(l * 1.06, l * 0.95, l * 0.76); float3 r = mix(c.rgb, tone, min(1.0, k * 1.3)); r *= 0.9 + 0.16 * hash1(q + 3.0) * k;
              float2 e = (uv - 0.5) * 1.15; r *= 1.0 - k * smoothstep(0.25, 0.85, length(e)); float x = hash1(floor(q / 5.0) + 11.0); r += (1.0 - smoothstep(0.0, 0.0012, abs(uv.x - x))) * 0.28 * k * step(0.5, hash1(floor(q / 5.0) + 2.0)) * c.a;
              float2 g = uv * float2(ar, 1.0) * 9.0 + hash1(q) * 40.0; float2 id = floor(g); float sp2 = length(fract(g) - hash22(id + q)); r *= 1.0 - (1.0 - smoothstep(0.015, 0.035, sp2)) * step(0.965, hash2(id + q * 0.37)) * k; r += (hash2(d.coord() + q) - 0.5) * 0.12 * k * c.a; return float4(clamp(r, 0.0, c.a), c.a);
            """),
            f("super8", """
              float q = floor(t * 18.0); float2 o = float2(vnoise(float2(t * 3.0, 1.0)) - 0.5, vnoise(float2(t * 3.7, 5.0)) - 0.5) * 0.012 * k; float2 p = uv + o; float2 e = abs(p - 0.5) * 2.0; float4 c = getc(s, (p - 0.5) * (1.0 + 0.03 * k) + 0.5, size); float3 r = c.rgb; r = mix(r, r * float3(1.12, 1.0, 0.8) + float3(0.045, 0.02, 0.0) * c.a, k); r *= 0.94 + 0.12 * hash1(q) * k;
              float leak = smoothstep(0.55, 1.0, uv.x + 0.25 * vnoise(float2(uv.y * 2.0, t * 0.7))) * vnoise(float2(t * 0.9, 3.0)); r += float3(0.9, 0.32, 0.08) * leak * 0.55 * k * c.a; float corner = sdRound((uv - 0.5) * float2(ar, 1.0), float2(ar * 0.5, 0.5) * (1.0 - 0.035 * k), 0.07); r *= mix(1.0, 1.0 - smoothstep(-0.006, 0.004, corner), k); r += (hash2(floor(d.coord() / max(1.0, size.y / 540.0)) + q) - 0.5) * 0.16 * k * c.a; r *= 1.0 - 0.35 * k * smoothstep(0.5, 1.3, length(e)); return float4(clamp(r, 0.0, c.a), c.a);
            """),
            f("lightLeak", "  float4 c = getc(s, uv, size); float q = t * (0.15 + sp * 0.6); float n = fbm(uv * float2(1.2, 0.8) + float2(q, q * 0.4)); float edge = smoothstep(0.35, 1.0, abs(uv.x - 0.5 + 0.35 * sin(q * 1.3)) * 1.6); float a = smoothstep(0.35, 0.8, n) * edge * k; float3 l = mix(float3(1.0, 0.28, 0.1), float3(1.0, 0.75, 0.3), n) * a * 1.35; return float4((1.0 - (1.0 - clamp(c.rgb, 0.0, 1.0)) * (1.0 - clamp(l, 0.0, 1.0))) * c.a, c.a);"),
            f("duotone", "  float4 c = getc(s, uv, size); float l = smoothstep(0.02, 0.98, luma(c.rgb)); float h = fract(0.72 + sp * 0.9); float3 lo = hsv(h, 0.85, 0.34), hi = hsv(fract(h + 0.42), 0.32, 1.0); return float4(mix(c.rgb, mix(lo, hi, l) * c.a, k), c.a);"),
            f("halftone", "  float n = mix(150.0, 46.0, k); float2 q = rot((uv - 0.5) * float2(ar, 1.0), 0.4) * n; float2 id = floor(q) + 0.5; float2 b = rot(id / n, -0.4) / float2(ar, 1.0) + 0.5; float4 c = getc(s, b, size); float l = luma(c.rgb); float r = sqrt(max(0.0, 1.0 - l)) * 0.72; float w = n / size.y; float m = 1.0 - smoothstep(r - w, r + w, length(fract(q) - 0.5)); float3 paper = float3(0.98, 0.96, 0.9); return float4(mix(paper, c.rgb * 0.62, m) * c.a, c.a);"),
            f("posterize", "  float4 c = getc(s, uv, size); float n = floor(mix(9.0, 2.5, k)); float3 q = floor(c.rgb * n + 0.5) / n; float l = luma(q); q = mix(float3(l), q, 1.0 + 0.35 * k); return float4(clamp(q, 0.0, c.a), c.a);"),
            f("edgeNeon", "  float2 e = float2(1.6) / size * (size.y / 1080.0) * 1.4; float3 gx = getc(s, uv + float2(e.x, 0), size).rgb - getc(s, uv - float2(e.x, 0), size).rgb, gy = getc(s, uv + float2(0, e.y), size).rgb - getc(s, uv - float2(0, e.y), size).rgb; float g = clamp(length(gx) + length(gy), 0.0, 1.0); g = pow(g, 0.8) * 2.2; float4 c = getc(s, uv, size); float3 n = hsv(fract(uv.x * 0.5 + uv.y * 0.3 + t * (0.05 + sp * 0.4)), 0.75, 1.0) * g; return float4(clamp(mix(c.rgb, c.rgb * 0.12 + n * c.a, k), 0.0, c.a), c.a);"),
            f("sketch", "  float2 e = float2(1.3) / size * (size.y / 900.0); float q = floor(t * 8.0); float2 j = (float2(vnoise(uv * 60.0 + q), vnoise(uv * 60.0 + q + 31.0)) - 0.5) * 0.0035; float2 p = uv + j; float a = luma(getc(s, p + float2(e.x, 0), size).rgb) - luma(getc(s, p - float2(e.x, 0), size).rgb), b = luma(getc(s, p + float2(0, e.y), size).rgb) - luma(getc(s, p - float2(0, e.y), size).rgb); float4 c = getc(s, uv, size); float l = luma(c.rgb); float edge = 1.0 - clamp(sqrt(a * a + b * b) * 5.0, 0.0, 1.0); float2 h = rot(d.coord() / size.y * 260.0, 0.75); float hatch = mix(1.0, 0.62 + 0.38 * step(0.35, fract(h.x)), smoothstep(0.55, 0.15, l)); float v2 = edge * hatch * (0.93 + 0.07 * vnoise(uv * 900.0)); return float4(mix(c.rgb, float3(v2 * 0.99, v2 * 0.975, v2 * 0.94) * c.a, k), c.a);"),
            f("thermal", "  float4 c = getc(s, uv, size); float l = luma(c.rgb); float3 h = l < 0.25 ? mix(float3(0.02, 0.0, 0.2), float3(0.45, 0.0, 0.6), l * 4.0) : (l < 0.5 ? mix(float3(0.45, 0.0, 0.6), float3(0.95, 0.2, 0.2), (l - 0.25) * 4.0) : (l < 0.75 ? mix(float3(0.95, 0.2, 0.2), float3(1.0, 0.75, 0.1), (l - 0.5) * 4.0) : mix(float3(1.0, 0.75, 0.1), float3(1.0, 1.0, 0.9), (l - 0.75) * 4.0))); return float4(mix(c.rgb, h * c.a, k), c.a);"),
            f("invert", "  float4 c = getc(s, uv, size); return float4(mix(c.rgb, c.a - c.rgb, k), c.a);"),
        ].joined()
    }()

    /// 重ねる飾り。v = (量, 時刻, 速さ, 種)、c = 色
    static let overlaySource: String = {
        func o(_ name: String, _ body: String) -> String {
            "[[stitchable]] float4 ov_\(name)(float4 v, float4 c, float2 size, coreimage::destination d) {\n"
                + "  float2 uv = d.coord() / size; float ar = size.x / size.y; float k = v.x; float t = v.y; float sp = 0.25 + v.z * 1.5;\n\(body)\n}\n"
        }
        // 舞うもの: 奥行きの違う層を重ね、層ごとに格子の中を揺れながら落ちる粒を描く
        func fall(_ name: String, layers: Int, cell: Double, fall: Double, sway: Double, density: String, dot: String) -> String {
            o(name, """
              float4 acc = float4(0.0);
              for (int i = 0; i < \(layers); i++) {
                float fi = float(i); float depth = 1.0 + fi * 0.42; float n = \(cell) * depth;
                float2 q = uv * float2(ar, 1.0) * n; q.y += t * sp * \(fall) * n / depth; q.x += fi * 3.7 + sin(t * sp * 0.6 + fi) * \(sway);
                float lane = floor(q.x); q.y += hash1(lane * 1.31 + fi * 5.0) * 17.0; float2 id = float2(lane, floor(q.y)); float h = hash2(id + fi * 11.3); float h2 = hash2(id * 1.7 + fi * 3.1 + 5.0);
                if (h > \(density)) continue;
                float2 p = fract(q) - 0.5; p.x += sin(t * sp * (1.2 + h2 * 1.6) + h * 40.0) * 0.22; p -= (float2(h2, fract(h2 * 7.7)) - 0.5) * 0.3; float fade = 1.0 / (0.75 + fi * 0.3); float aa = 1.6 * n / size.y;
                \(dot)
              }
              return acc;
            """)
        }
        return [
            o("lightLeak", "  float q = t * sp * 0.35; float n = fbm(uv * float2(1.1, 0.7) + float2(q, -q * 0.3)), m = fbm(uv * float2(0.7, 1.3) - float2(q * 0.6, q)); float e = smoothstep(0.2, 1.0, abs(uv.x - 0.5) * 1.7 + 0.35 * sin(q * 2.1 + uv.y * 2.0)); float a = smoothstep(0.3, 0.75, n * 0.6 + m * 0.5) * e * k; float3 l = mix(float3(1.0, 0.22, 0.12), float3(1.0, 0.72, 0.28), m * 1.3) * c.rgb * a; return float4(l, max(l.r, max(l.g, l.b)) * 0.15);"),
            o("bokeh", """
              float3 acc = float3(0.0);
              for (int i = 0; i < 3; i++) { float fi = float(i); float n = 3.2 + fi * 2.1; float2 q = uv * float2(ar, 1.0) * n + float2(t * sp * 0.05 * (fi + 1.0), t * sp * 0.07 + fi * 7.0);
                for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float2 id = floor(q) + float2(x, y); float2 h = hash22(id + fi * 13.0); if (h.x > 0.25 + k * 0.5) continue; float r = (0.18 + h.y * 0.32); float l = length(q - id - h); float w = 0.03 + 0.05 * fi * 0.5; float disc = 1.0 - smoothstep(r - w, r, l); float ring = smoothstep(r - w * 3.0, r - w, l) * disc; float tw = 0.55 + 0.45 * sin(t * sp * (0.8 + h.y) + h.x * 30.0); acc += mix(c.rgb, hsv(h.y, 0.45, 1.0), 0.22) * (disc * 0.15 + ring * 0.12) * tw / (1.0 + fi * 0.35); } }
              acc *= k * 1.5; return float4(acc, 0.0);
            """),
            o("sparkle", """
              float3 acc = float3(0.0); for (int i = 0; i < 3; i++) { float fi = float(i); float n = 4.5 + fi * 3.0; float2 q = uv * float2(ar, 1.0) * n + fi * 9.1; float2 id = floor(q); float cyc = t * sp * 0.7 + hash2(id + fi) * 9.0; float2 h = hash22(id + floor(cyc) * 3.3 + fi * 5.0); if (h.x > 0.2 + k * 0.5) continue; float2 p = fract(q) - 0.25 - h * 0.5; float life = sin(fract(cyc) * 3.14159); float2 a = abs(p); float s = 0.0016 / (a.x * a.y * 12.0 + 0.0012 + dot(p, p) * 0.35) ; acc += c.rgb * min(s, 2.2) * life * smoothstep(0.42, 0.1, length(p)); } acc *= k; return float4(acc, 0.0);
            """),
            o("sunRays", "  float2 q = (uv - float2(0.12, 1.15)) * float2(ar, 1.0); float a = atan2(q.x, -q.y); float r = length(q); float n = vnoise(float2(a * 9.0, t * sp * 0.25)) * 0.6 + vnoise(float2(a * 23.0, t * sp * 0.4 + 4.0)) * 0.4; float l = smoothstep(0.35, 0.95, n) * exp(-r * 0.75) * k * 1.25; float3 o2 = c.rgb * float3(1.0, 0.93, 0.76) * l; return float4(o2, 0.0);"),
            o("fireworks", """
              float3 acc = float3(0.0);
              for (int i = 0; i < 6; i++) { float fi = float(i); float cyc = t * sp * 0.42 + fi * 0.37; float id = floor(cyc); float life = fract(cyc); float2 h = hash22(float2(id * 1.7 + fi * 3.0, fi * 7.7 + id)); if (hash1(id * 2.3 + fi) > 0.25 + k * 0.75) continue; float2 o2 = float2((0.12 + 0.76 * h.x) * ar, 0.48 + 0.4 * h.y); float2 q = uv * float2(ar, 1.0) - o2; float3 col = hsv(fract(h.x * 3.1 + fi * 0.21), 0.62, 1.0);
                if (life < 0.16) { float r = life / 0.16; float2 s = q - float2(0.0, -(1.0 - r) * 0.7); acc += float3(1.0, 0.85, 0.6) * exp(-length(s * float2(1.0, 0.35)) * 190.0); continue; }
                float e = (life - 0.16) / 0.84; float rad = (0.12 + 0.2 * h.y) * (1.0 - pow(1.0 - e, 3.5)); q.y += e * e * 0.09; float an = atan2(q.y, q.x); float cnt = 30.0; float seg = floor(an / 6.2831853 * cnt + 0.5);
                for (int j = 0; j < 3; j++) { float rr = rad * (1.0 - 0.3 * float(j)) * (0.9 + 0.2 * hash1(seg + fi * 5.0 + float(j) * 9.0)); float aa = (seg + 0.35 * float(j)) / cnt * 6.2831853; float2 pt = float2(cos(aa), sin(aa)) * rr; float dd = length(q - pt); acc += mix(col, float3(1.0), 0.35 * (1.0 - e)) * (0.0000165 / (dd * dd + 0.000006)) * pow(1.0 - e, 1.4) * (0.6 + 0.4 * sin(t * 40.0 + seg * 3.0)); }
                acc += col * exp(-e * 16.0) * exp(-length(q) * 7.0) * 0.7; }
              acc = min(acc * c.rgb, float3(1.0)); return float4(acc, max(acc.r, max(acc.g, acc.b)) * 0.4);
            """),
            fall("confetti", layers: 4, cell: 6.5, fall: 0.2, sway: 0.4, density: "0.12 + k * 0.42",
                 dot: "float an = t * sp * (2.0 + h * 4.0) + h * 6.28; p = rot(p, an * 0.5); float flip = abs(cos(an * 1.7)); float sd = h2 > 0.7 ? length(p / float2(1.0, max(0.15, flip))) - 0.09 : max(abs(p.x) - 0.13, abs(p.y) - 0.075 * max(0.12, flip)); float a = 1.0 - smoothstep(-aa, aa, sd); float3 col = hsv(fract(floor(h * 40.0) / 7.0), 0.72, 0.75 + 0.25 * flip) * c.rgb; acc = over(acc, float4(col * a, a));"),
            fall("sakura", layers: 4, cell: 6.0, fall: 0.11, sway: 1.2, density: "0.1 + k * 0.45",
                 dot: "float an = t * sp * (0.8 + h * 1.4) + h * 6.28; p = rot(p, an); p.x /= 0.45 + 0.55 * abs(cos(an * 1.3)); p /= 0.8 + h2 * 0.5; float2 q2 = p * 7.0; float r = length(q2 * float2(1.35, 1.0)); float notch = smoothstep(0.32, 0.0, abs(q2.x) + (0.98 - q2.y)); float a = (1.0 - smoothstep(1.0 - aa * 7.0, 1.0 + aa * 7.0, r)) * (1.0 - notch); float3 col = mix(float3(1.0, 0.70, 0.81), float3(1.0, 0.92, 0.95), clamp(q2.y * 0.5 + 0.5, 0.0, 1.0)) * c.rgb; a *= fade * 0.95; acc = over(acc, float4(col * a, a));"),
            fall("snow", layers: 6, cell: 7.0, fall: 0.13, sway: 0.7, density: "0.2 + k * 0.6",
                 dot: "float r = 0.05 + h2 * 0.075; float a = (1.0 - smoothstep(r * 0.3, r * 1.3 + aa, length(p))) * (0.55 + 0.45 * h) * fade; acc = over(acc, float4(c.rgb * a, a));"),
            o("rain", "  float a = 0.0; for (int i = 0; i < 4; i++) { float fi = float(i); float n = 26.0 + fi * 16.0; float2 q = rot(uv * float2(ar, 1.0), 0.08) * float2(n, 2.6 + fi * 0.8); q.y += t * (4.0 + sp * 3.0) * (1.0 - fi * 0.12) + hash1(floor(q.x) + fi * 7.0) * 20.0; float h = hash2(floor(q) + fi * 3.0); if (h > 0.15 + k * 0.5) continue; float2 p = fract(q); a += (1.0 - smoothstep(0.02, 0.10, abs(p.x - 0.5))) * smoothstep(0.0, 0.55, p.y) * (1.0 - smoothstep(0.55, 0.9, p.y)) * (0.34 - fi * 0.055); } a = min(a, 1.0) * (0.5 + k * 0.5); return float4(c.rgb * a, a);"),
            fall("leaves", layers: 3, cell: 4.6, fall: 0.12, sway: 1.4, density: "0.1 + k * 0.42",
                 dot: "float an = t * sp * (0.7 + h * 1.3) + h * 6.28; p = rot(p, an); p.y /= 0.4 + 0.6 * abs(cos(an * 1.4)); p /= 0.8 + h2 * 0.5; float q2 = atan2(p.y, p.x); float rr = length(p) * 6.0; float leaf = 0.42 + 0.58 * pow(abs(cos(q2 * 2.5)), 0.7); float a = (1.0 - smoothstep(leaf - aa * 6.0, leaf + aa * 6.0, rr)); float3 col = mix(float3(0.86, 0.22, 0.07), float3(0.98, 0.66, 0.14), h2) * c.rgb * (0.82 + 0.25 * rr); a *= 0.95; acc = over(acc, float4(col * a, a));"),
            fall("hearts", layers: 4, cell: 5.4, fall: -0.12, sway: 0.7, density: "0.1 + k * 0.4",
                 dot: "p = rot(p, sin(t * sp * 1.5 + h * 9.0) * 0.35); float s = 0.16 + h2 * 0.14; float sd = sdHeart(p / s) * s; float a = (1.0 - smoothstep(-aa, aa, sd)) * fade; float3 col = mix(float3(1.0, 0.36, 0.52), float3(1.0, 0.62, 0.74), h) * c.rgb; acc = over(acc, float4(col * a, a));"),
            o("grain", "  float2 g = floor(d.coord() / max(1.0, size.y / 760.0)); float q = floor(t * 24.0); float n = hash2(g + q * 7.13) + hash2(g * 1.37 + q * 3.7) - 1.0; float a = abs(n) * k * 0.24; return n > 0.0 ? float4(float3(a), a) : float4(0.0, 0.0, 0.0, a);"),
            o("dust", """
              float q = floor(t * 12.0); float a = 0.0, b = 0.0; for (int i = 0; i < 2; i++) { float n = 7.0 + float(i) * 11.0; float2 g = uv * float2(ar, 1.0) * n + hash22(float2(q, float(i))) * 50.0; float2 id = floor(g); float2 h = hash22(id + q); if (h.x < 0.02 + k * 0.05) { float2 p = fract(g) - 0.3 - h.yx * 0.4; p = rot(p, h.y * 6.28); float bend = p.y - sin(p.x * 9.0) * 0.05; float hair = h.y > 0.6 ? (1.0 - smoothstep(0.004, 0.014, abs(bend))) * step(abs(p.x), 0.24) : 1.0 - smoothstep(0.012, 0.035, length(p)); if (h.y > 0.35) a += hair; else b += hair; } }
              float x = hash1(floor(q / 4.0) + 3.0); a += (1.0 - smoothstep(0.0, 0.0011, abs(uv.x - x - sin(uv.y * 3.0) * 0.001))) * step(0.62, hash1(floor(q / 4.0))) * 0.45; a = min(a, 1.0) * (0.35 + k * 0.5); b = min(b, 1.0) * (0.35 + k * 0.5); return over(float4(c.rgb * a, a), float4(0.0, 0.0, 0.0, b));
            """),
            o("paper", "  float2 q = d.coord() / size.y; float n = fbm(q * 7.0) * 0.5 + fbm(q * 70.0) * 0.5; float f = vnoise(float2(q.x * 300.0, q.y * 40.0)); float a = clamp((n * 0.75 + f * 0.25 - 0.32) * k * 0.95, 0.0, 0.75); return float4(float3(0.30, 0.25, 0.18) * a * 0.55, a * 0.55);"),
            o("vignette", "  float2 q = (uv - 0.5) * float2(ar, 1.0) / max(1.0, ar * 0.72); float a = smoothstep(0.26, 0.95, length(q) * 1.25) * k; return float4(0.0, 0.0, 0.0, a);"),
        ].joined()
    }()
}
