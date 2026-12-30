import CoreImage
import Foundation

/// 描画に使う自作カーネル。初回に使うときへ実行時コンパイルを先送りし、種類ごとに分けて待ち時間を短くする。
enum Kernels {
    enum Library: CaseIterable { case base, backgrounds, transitions, effects, overlays }

    // Core Image は、1つのソースに複数のカーネルがあると名前が違っても先頭のものを実行してしまう。
    // 関数ごとに分けると初回に1つ 0.3 秒ほどかかるので、同じ形の関数は番号で分岐する1つのカーネルにまとめる。
    private struct Family { let source: String; let parameters: String; let call: String }
    private static func family(_ l: Library) -> Family? {
        switch l {
        case .base: nil
        case .backgrounds: Family(source: backgroundSource, parameters: "float4 a, float4 b, float4 p, float2 size", call: "a, b, p, size")
        case .transitions: Family(source: transitionSource, parameters: "coreimage::sampler a, coreimage::sampler b, float p, float2 size", call: "a, b, p, size")
        case .effects: Family(source: effectSource, parameters: "coreimage::sampler s, float4 v, float2 size", call: "s, v, size")
        case .overlays: Family(source: overlaySource, parameters: "float4 v, float4 c, float2 size", call: "v, c, size")
        }
    }

    private static let lock = NSLock()
    private static var compiled: [String: CIKernel] = [:]
    private static var failed: Set<String> = []

    /// 種類ごとの関数名と、分岐に使う番号
    private static let tables: [Library: [String: Int]] = {
        var out: [Library: [String: Int]] = [:]
        for l in Library.allCases {
            let text = family(l)?.source ?? baseSource
            let names = text.components(separatedBy: "[[stitchable]]").dropFirst().map { String($0.drop { $0 == " " }.dropFirst("float4 ".count).prefix { $0 != "(" }) }
            out[l] = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
        }
        return out
    }()

    private static func source(_ name: String, _ library: Library) -> String? {
        guard let f = family(library) else {
            return baseSource.components(separatedBy: "[[stitchable]]").first { $0.hasPrefix(" float4 \(name)(") }.map { "[[stitchable]]" + $0 }
        }
        let cases = tables[library]!.sorted { $0.value < $1.value }.map { "  case \($0.value): return \($0.key)(\(f.call), d);\n" }.joined()
        return f.source.replacingOccurrences(of: "[[stitchable]]", with: "static")
            + "[[stitchable]] float4 \(name)(\(f.parameters), float which, coreimage::destination d) {\n  switch (int(which + 0.5)) {\n\(cases)  default: return float4(0.0);\n  }\n}\n"
    }

    private static func compile(_ name: String, _ library: Library) -> CIKernel? {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        if failed.contains(name) { return nil }
        guard let source = source(name, library) else { return nil }
        do {
            let k = try CIKernel.kernels(withMetalString: prelude + graphFunctions + source).first { $0.name == name }
            compiled[name] = k
            return k
        } catch {
            NSLog("Koma: カーネルをコンパイルできません (\(name)): \(error)")
            failed.insert(name)
            return nil
        }
    }

    /// 単独で使うカーネル（色補正やマスク）
    static func kernel(_ name: String) -> CIKernel? { compile(name, .base) }
    static func names(_ library: Library) -> Set<String> { Set(tables[library]!.keys) }
    static func isReady(_ library: Library) -> Bool { library == .base ? names(.base).allSatisfy { compile($0, .base) != nil } : compile("all_\(library)", library) != nil }

    /// 起動直後に裏で済ませておく
    static func warmUp() { for l in Library.allCases { _ = isReady(l) } }

    /// 種類の中から1つを選んで画面全体に実行する
    static func apply(_ name: String, _ library: Library, extent: CGRect, _ arguments: [Any]) -> CIImage? {
        guard let index = tables[library]?[name], let k = compile("all_\(library)", library) else { return nil }
        let all = arguments + [Double(index)]
        if let c = k as? CIColorKernel { return c.apply(extent: extent, arguments: all) }
        return k.apply(extent: extent, roiCallback: { _, _ in extent }, arguments: all)
    }

    static let prelude = """
    #include <metal_stdlib>
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    static inline float hash1(float n) { return fract(sin(n) * 43758.5453123); }
    static inline float hash2(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
    static inline float2 hash22(float2 p) { float n = hash2(p); return float2(n, hash2(p + n + 17.17)); }
    static inline float vnoise(float2 p) {
      float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
      return mix(mix(hash2(i), hash2(i + float2(1,0)), f.x), mix(hash2(i + float2(0,1)), hash2(i + float2(1,1)), f.x), f.y);
    }
    static inline float fbm(float2 p) {
      float v = 0.0, a = 0.5;
      for (int i = 0; i < 5; i++) { v += a * vnoise(p); p = p * 2.03 + float2(17.1, 9.2); a *= 0.5; }
      return v;
    }
    static inline float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
    static inline float3 tolinear(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
    static inline float3 todisplay(float3 c) { return select(1.055 * pow(max(c, 0.0), 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308); }
    // 灰色の軸を中心に色を回す
    static inline float3 turn(float3 c, float a) { float3 k = float3(0.57735); return c * cos(a) + cross(k, c) * sin(a) + k * dot(k, c) * (1.0 - cos(a)); }
    // 色の調整の仕上げ（色相の回転と色あせ）
    static inline float3 ending(float3 c, float hue, float fade) { if (hue != 0.0) c = turn(c, hue * 3.14159265); return c * (1.0 - fade * 0.42) + fade * 0.3; }
    static inline float2 rot(float2 p, float a) { float s = sin(a), c = cos(a); return float2(c * p.x - s * p.y, s * p.x + c * p.y); }
    static inline float ease(float t) { t = clamp(t, 0.0, 1.0); return t < 0.5 ? 4.0*t*t*t : 1.0 - pow(-2.0*t + 2.0, 3.0) / 2.0; }
    static inline float outBack(float t) { t = clamp(t, 0.0, 1.0); float c = 1.70158; return 1.0 + (c + 1.0) * pow(t - 1.0, 3.0) + c * pow(t - 1.0, 2.0); }
    static inline float3 hsv(float h, float s, float v) { float3 k = abs(fract(h + float3(0.0, 2.0/3.0, 1.0/3.0)) * 6.0 - 3.0) - 1.0; return v * mix(float3(1.0), clamp(k, 0.0, 1.0), s); }
    // 画面比の座標で読む。外側は透明。
    static inline float4 get(coreimage::sampler s, float2 uv, float2 size) {
      if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) return float4(0.0);
      return s.sample(s.transform(clamp(uv * size, float2(0.5), size - 0.5)));
    }
    // 外側は端の色を引き延ばす
    static inline float4 getc(coreimage::sampler s, float2 uv, float2 size) { return s.sample(s.transform(clamp(uv * size, float2(0.5), size - 0.5))); }
    static inline float4 getm(coreimage::sampler s, float2 uv, float2 size) { float2 m = abs(fract(uv * 0.5 + 0.5) * 2.0 - 1.0); return s.sample(s.transform(clamp(m * size, float2(0.5), size - 0.5))); }
    static inline float4 over(float4 top, float4 bottom) { return top + bottom * (1.0 - top.a); }
    static inline float sdHeart(float2 p) {
      p.x = abs(p.x); p.y += 0.55;
      if (p.y + p.x > 1.0) return length(p - float2(0.25, 0.75)) - sqrt(2.0) / 4.0;
      float2 a = p - float2(0.0, 1.0); float2 b = p - 0.5 * max(p.x + p.y, 0.0);
      return sqrt(min(dot(a, a), dot(b, b))) * sign(p.x - p.y);
    }
    static inline float sdStar(float2 p, float r, float rf) {
      float2 k1 = float2(0.809016994, -0.587785252), k2 = float2(-k1.x, k1.y);
      p.x = abs(p.x); p -= 2.0 * max(dot(k1, p), 0.0) * k1; p -= 2.0 * max(dot(k2, p), 0.0) * k2;
      p.x = abs(p.x); p.y -= r;
      float2 ba = rf * float2(-k1.y, k1.x) - float2(0, 1);
      float h = clamp(dot(p, ba) / dot(ba, ba), 0.0, r);
      return length(p - ba * h) * sign(p.y * ba.x - p.x * ba.y);
    }
    static inline float sdRound(float2 p, float2 b, float r) { float2 q = abs(p) - b + r; return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r; }

    """

    // MARK: 色・形

    static let baseSource = lensSource + portraitSource + compositeSource + screenSource + graphSource + """
    [[stitchable]] float4 matteCurve(coreimage::sample_t m, float amount) {
      float v = smoothstep(0.46*amount, 1.0-0.46*amount, m.r);
      return float4(float3(v),1.0);
    }
    [[stitchable]] float4 plateBlend(coreimage::sample_t plate,coreimage::sample_t mask, float offset) {
      float k = saturate(1.0-mask.r);
      return float4(max(float3(0.0),plate.rgb+float3(offset)*plate.a)*k,plate.a*k);
    }
    [[stitchable]] float4 layerMatte(coreimage::sample_t src, coreimage::sample_t matte, float luminance, float inverted) {
      float a = saturate(mix(matte.a,luma(matte.rgb),luminance));
      return src * mix(a,1.0-a,inverted);
    }
    [[stitchable]] float4 motionAverage(coreimage::sample_t a, coreimage::sample_t b, coreimage::sample_t c, coreimage::sample_t d, coreimage::sample_t e) {
      return (a + b + c + d + e) * 0.2;
    }
    [[stitchable]] float4 surroundFill(coreimage::sample_t a, coreimage::sample_t b, coreimage::sample_t c, coreimage::sample_t source) {
      float3 broad = c.a > 0.0001 ? c.rgb / c.a : source.rgb;
      float3 mid = mix(broad,b.rgb/max(0.0001,b.a),smoothstep(0.01,0.16,b.a));
      float3 fine = mix(mid,a.rgb/max(0.0001,a.a),smoothstep(0.01,0.16,a.a));
      return float4(fine * source.a,source.a);
    }
    [[stitchable]] float4 grade(coreimage::sample_t s, float4 p0, float4 p1, float4 p2, float3 lift, float3 gam, float3 gain) {
      if (s.a <= 0.0) return s;
      float3 c = max(s.rgb / s.a, 0.0);
      c *= exp2(p0.x * 1.6);
      // 色温度と色かぶり
      c *= float3(1.0 + p1.x * 0.22, 1.0 + p1.x * 0.015 - p1.y * 0.10, 1.0 - p1.x * 0.24);
      c *= float3(1.0 + p1.y * 0.06, 1.0, 1.0 + p1.y * 0.06);
      float l = luma(c);
      // 明部と暗部を別々に持ち上げる
      float hi = smoothstep(0.45, 1.0, l), lo = 1.0 - smoothstep(0.0, 0.5, l);
      c += c * hi * p1.z * 0.45;
      c += (c * 0.9 + 0.045) * lo * p1.w * 0.85;
      // S 字のコントラスト
      float k = p0.y;
      if (k >= 0.0) { float3 x = clamp(c, 0.0, 1.0); float3 sc = x * x * (3.0 - 2.0 * x); c = mix(c, sc, min(k * 1.6, 1.0)); c = (c - 0.5) * (1.0 + k * 0.28) + 0.5; }
      else { c = (c - 0.5) * (1.0 + k * 0.75) + 0.5; }
      c = max(c, 0.0);
      l = luma(c);
      float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
      float sat = mx > 0.0 ? (mx - mn) / mx : 0.0;
      // 肌色まわりは自然な彩度を控えめに効かせる
      float skin = smoothstep(0.0, 0.25, c.r - c.b) * smoothstep(0.0, 0.12, c.r - c.g);
      c = mix(float3(l), c, 1.0 + p0.z + p0.w * (1.0 - sat) * (1.0 - 0.5 * skin));
      // 影・中間・光の色（彩度のあとに乗せ、モノクロにも色味を付けられるようにする）
      c = c * (1.0 + gain * 0.8) + lift * 0.6 * (1.0 - clamp(c, 0.0, 1.0));
      c = pow(max(c, 0.0), 1.0 / max(float3(0.2), 1.0 + gam * 0.8));
      return float4(clamp(ending(c, p2.y, p2.x), 0.0, 1.0) * s.a, s.a);
    }
    // 特定の色だけの調整。トーンカーブのあとにかけ、色相の回転と色あせもここで済ませる。
    [[stitchable]] float4 bands(coreimage::sample_t s, float4 h0, float4 h1, float4 s0, float4 s1, float4 l0, float4 l1, float hue, float fade) {
      if (s.a <= 0.0) return s;
      float3 c = clamp(s.rgb / s.a, 0.0, 1.0);
      const float at[9] = { 0.0, 28.0, 55.0, 110.0, 180.0, 220.0, 270.0, 322.0, 360.0 };
      const float hs[8] = { h0.x, h0.y, h0.z, h0.w, h1.x, h1.y, h1.z, h1.w };
      const float ss[8] = { s0.x, s0.y, s0.z, s0.w, s1.x, s1.y, s1.z, s1.w };
      const float ls[8] = { l0.x, l0.y, l0.z, l0.w, l1.x, l1.y, l1.z, l1.w };
      float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b)), d = mx - mn, h = 0.0;
      if (d >= 1e-5) {
        h = mx == c.r ? (c.g - c.b) / d : (mx == c.g ? (c.b - c.r) / d + 2.0 : (c.r - c.g) / d + 4.0);
        h = h < 0.0 ? h * 60.0 + 360.0 : h * 60.0;
      }
      int i = 0;
      while (i < 7 && h >= at[i + 1]) i++;
      int j = (i + 1) % 8;
      float t = smoothstep(at[i], at[i + 1], h);
      float turned = mix(hs[i], hs[j], t), sat = mix(ss[i], ss[j], t), light = mix(ls[i], ls[j], t);
      float l = luma(c), vivid = mx > 0.0 ? d / mx : 0.0;
      if (turned != 0.0) { c = turn(c, turned * 30.0 * 0.01745329252); c += l - luma(c); }
      c = l + (c - l) * (1.0 + sat * (sat > 0.0 ? 1.2 : 1.0));
      c *= 1.0 + light * (light > 0.0 ? 0.8 : 0.7) * smoothstep(0.04, 0.3, vivid);
      // あふれた色は、明るさを保ったまま彩度を下げて収める
      float m = clamp(luma(c), 0.0, 1.0), hi = max(c.r, max(c.g, c.b)), lo = min(c.r, min(c.g, c.b));
      if (hi > 1.0) c = m + (c - m) * ((1.0 - m) / max(1e-5, hi - m));
      if (lo < 0.0) c = m + (c - m) * (m / max(1e-5, m - lo));
      return float4(clamp(ending(c, hue, fade), 0.0, 1.0) * s.a, s.a);
    }
    [[stitchable]] float4 finish(coreimage::sample_t s, float vignette, float grain, float time, float2 size, coreimage::destination d) {
      float2 uv = d.coord() / size;
      float2 q = (uv - 0.5) * float2(size.x / size.y, 1.0) / max(1.0, size.x / size.y * 0.72);
      float3 c = s.rgb;
      c *= 1.0 - vignette * smoothstep(0.28, 0.98, length(q) * 1.25);
      if (vignette < 0.0) c = min(c, float3(s.a));
      if (grain > 0.0) {
        float scale = size.y / 900.0; float2 g = floor(d.coord() / max(1.0, scale));
        float n = hash2(g + floor(time * 24.0) * 7.13) + hash2(g * 1.37 + floor(time * 24.0) * 3.7) - 1.0;
        float l = luma(c);
        c += n * grain * 0.2 * s.a * (0.35 + 0.65 * (1.0 - abs(l * 2.0 - 1.0)));
      }
      return float4(clamp(c, 0.0, s.a), s.a);
    }
    // フィルムの、光のにじみと粒子。にじみは光の量（線形）で足す。
    [[stitchable]] float4 filmGlow(coreimage::sample_t s) {
      if (s.a <= 0.0) return float4(0.0);
      float3 c = tolinear(clamp(s.rgb / s.a, 0.0, 1.0)); float l = max(luma(c), max(c.r, max(c.g, c.b)) * 0.6);
      return float4(c * smoothstep(0.30, 0.95, l) * s.a, s.a);
    }
    [[stitchable]] float4 filmExpose(coreimage::sample_t s, coreimage::sample_t near, coreimage::sample_t wide, float halo, float light) {
      if (s.a <= 0.0) return s;
      float3 c = tolinear(clamp(s.rgb / s.a, 0.0, 1.0)) * light;
      // 光はフィルムの底で跳ね返り、いちばん奥の赤の層に強く、次に緑の層に戻る
      float e = max(near.r, max(near.g, near.b)) * 0.75, f = max(wide.r, max(wide.g, wide.b)) * 0.5;
      c += (float3(1.0, 0.20, 0.03) * e + float3(1.0, 0.32, 0.08) * f) * halo * (1.0 - smoothstep(0.35, 1.0, luma(c)));
      return float4(todisplay(min(c, 1.0)) * s.a, s.a);
    }
    [[stitchable]] float4 filmGrain(coreimage::sample_t s, float amount, float cell, float mono, float step, coreimage::destination d) {
      if (s.a <= 0.0) return s;
      float3 c = clamp(s.rgb / s.a, 0.0, 1.0);
      // 毎コマ違う所を読む。向きの違う2枚を重ねて、格子の並びを見えなくする。
      float2 p = d.coord() / max(1.0, cell), o = float2(hash1(step * 1.37 + 0.5), hash1(step * 2.11 + 4.2)) * 211.0;
      float2 a = rot(p, 0.46) + o, b = rot(p, 1.17) * 1.31 + o.yx + 57.0;
      float g = vnoise(a) + vnoise(b) - 1.0; float3 n = float3(g);
      if (mono < 0.5) n = g * 0.72 + 0.62 * (float3(vnoise(a + 31.7), vnoise(a + 73.1), vnoise(a + 119.3)) - 0.5);
      // 粒は中間からやや暗い所で目立ち、真っ白と真っ黒では消える
      float3 w = pow(c, 0.85) * (1.0 - c) * 3.2;
      c += n * w * amount * 0.34 * min(1.0, 0.35 + 0.65 * cell);
      return float4(clamp(c, 0.0, 1.0) * s.a, s.a);
    }
    [[stitchable]] float4 chroma(coreimage::sample_t s, float3 key, float tolerance, float softness, float spill) {
      if (s.a <= 0.0) return s;
      float3 c = s.rgb / s.a;
      float2 kc = float2(dot(key, float3(-0.169, -0.331, 0.5)), dot(key, float3(0.5, -0.419, -0.081)));
      float2 cc = float2(dot(c, float3(-0.169, -0.331, 0.5)), dot(c, float3(0.5, -0.419, -0.081)));
      float a = smoothstep(tolerance * 0.55, tolerance * 0.55 + softness * 0.4 + 0.001, distance(cc, kc));
      float over = key.g >= key.b ? c.g - max(c.r, c.b) : c.b - max(c.r, c.g);
      if (over > 0.0) { if (key.g >= key.b) c.g -= over * spill; else c.b -= over * spill; }
      return float4(c * s.a * a, s.a * a);
    }
    [[stitchable]] float4 roundRect(coreimage::sample_t s, float4 r, float radius, float border, float4 color, coreimage::destination d) {
      float2 h = r.zw * 0.5; float2 p = d.coord() - (r.xy + h);
      float outer = clamp(0.5 - sdRound(p, h, radius), 0.0, 1.0);
      if (border <= 0.0) return s * outer;
      float inner = clamp(0.5 - sdRound(p, h - border, max(0.0, radius - border)), 0.0, 1.0);
      float4 b = float4(color.rgb * color.a, color.a);
      return mix(b, over(s, b), inner) * outer;
    }
    [[stitchable]] float4 shapeMask(coreimage::sample_t s, float shape, float4 geo, float feather, float invert, float2 size, coreimage::destination d) {
      float2 p = (d.coord() - geo.xy) / size.y; p = rot(p, geo.w); float k = max(0.001, geo.z * 0.5), sd;
      if (shape < 1.5) sd = length(p) - k;
      else if (shape < 2.5) sd = sdRound(p, float2(k * size.x / size.y, k), 0.02);
      else if (shape < 3.5) sd = sdHeart(p / (k * 1.7)) * k * 1.7;
      else if (shape < 4.5) sd = sdStar(p, k, 0.45);
      else if (shape < 5.5) sd = p.y;
      else if (shape < 6.5) sd = (abs(p.x) + abs(p.y)) - k;
      else sd = abs(p.y) - k;
      float w = max(feather * 0.5, 0.0012);
      float a = 1.0 - smoothstep(-w, w, sd);
      return s * mix(a, 1.0 - a, invert);
    }
    [[stitchable]] float4 wipeReveal(coreimage::sample_t s, float4 r, float p, coreimage::destination d) {
      float x = (d.coord().x - r.x) / max(1.0, r.z); return s * (1.0 - smoothstep(p - 0.02, p + 0.02, x * 1.04 - 0.02));
    }
    """

    // MARK: 背景

    static let backgroundSource = """
    [[stitchable]] float4 bg_solid(float4 a, float4 b, float4 p, float2 size, coreimage::destination d) { return a; }
    [[stitchable]] float4 bg_linear(float4 a, float4 b, float4 p, float2 size, coreimage::destination d) {
      float2 uv = d.coord() / size - 0.5; float t = dot(uv, float2(cos(p.x), sin(p.x))) + 0.5; return mix(b, a, clamp(t, 0.0, 1.0)) + (hash2(d.coord()) - 0.5) / 255.0;
    }
    [[stitchable]] float4 bg_radial(float4 a, float4 b, float4 p, float2 size, coreimage::destination d) {
      float2 uv = (d.coord() - size * 0.5) / max(size.x, size.y); return mix(a, b, smoothstep(0.0, 0.62, length(uv))) + (hash2(d.coord()) - 0.5) / 255.0;
    }
    [[stitchable]] float4 bg_mesh(float4 a, float4 b, float4 p, float2 size, coreimage::destination d) {
      float2 uv = d.coord() / size.y; float t = p.y * 0.18;
      float n = fbm(uv * 1.3 + float2(t, -t * 0.7) + fbm(uv * 1.1 - t) * 1.4);
      float4 c = mix(a, b, smoothstep(0.25, 0.75, n)); c.rgb += 0.12 * smoothstep(0.55, 0.85, n); return clamp(c + (hash2(d.coord()) - 0.5) / 255.0, 0.0, 1.0);
    }
    [[stitchable]] float4 bg_stripes(float4 a, float4 b, float4 p, float2 size, coreimage::destination d) {
      float2 uv = rot(d.coord() / size.y, p.x * 0.5); float x = fract(uv.x * 7.0 + p.y * 0.15); float w = 7.0 * 1.4 / size.y; return mix(a, b, smoothstep(0.5 - w, 0.5 + w, x) - smoothstep(1.0 - w, 1.0, x));
    }
    [[stitchable]] float4 bg_dots(float4 a, float4 b, float4 p, float2 size, coreimage::destination d) {
      float2 uv = d.coord() / size.y * 11.0 + p.y * float2(0.12, 0.08); float2 c = uv; float row = floor(c.y); c.x += fmod(abs(row), 2.0) * 0.5; float r = length(fract(c) - 0.5); float w = 11.0 / size.y; return mix(b, a, smoothstep(0.2 - w, 0.2 + w, r));
    }
    [[stitchable]] float4 bg_paper(float4 a, float4 b, float4 p, float2 size, coreimage::destination d) {
      float2 uv = d.coord() / size.y; float n = fbm(uv * 5.0) * 0.6 + fbm(uv * 60.0) * 0.4; float fibre = vnoise(float2(uv.x * 260.0, uv.y * 34.0)) * 0.05 + vnoise(uv * 420.0) * 0.05; float4 c = mix(b, a, clamp(n * 1.1, 0.0, 1.0)); c.rgb += fibre - 0.05; return c;
    }
    [[stitchable]] float4 bg_grid(float4 a, float4 b, float4 p, float2 size, coreimage::destination d) {
      float2 uv = d.coord() / size.y * 14.0; float2 g = abs(fract(uv) - 0.5); float w = 14.0 * 1.2 / size.y; float l = smoothstep(0.5 - w * 1.5, 0.5 - w * 0.5, max(g.x, g.y)); return mix(a, b, l);
    }
    [[stitchable]] float4 bg_rays(float4 a, float4 b, float4 p, float2 size, coreimage::destination d) {
      float2 q = (d.coord() - size * 0.5) / size.y; float ang = atan2(q.y, q.x) / 6.2831853 + p.y * 0.01; float s = sin(ang * 6.2831853 * 12.0); float w = 0.02 / max(0.05, length(q)); return mix(a, b, smoothstep(-w, w, s));
    }
    [[stitchable]] float4 bg_noise(float4 a, float4 b, float4 p, float2 size, coreimage::destination d) {
      return mix(a, b, hash2(floor(d.coord() / max(1.0, size.y / 700.0)) + floor(p.y * 12.0)));
    }
    """
}
