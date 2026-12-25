import CoreGraphics
import CoreImage
import Foundation
import KomaCore

/// 素材がなくても仕上がりを想像できるよう、12か月の情景を描いて見本にする。
public enum SampleScenes {
    private final class Box { let image: CIImage; init(_ i: CIImage) { image = i } }
    private static let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 40; return c }()

    public static func image(_ index: Int, size: CGSize) -> CIImage {
        let i = ((index % 12) + 12) % 12
        let key = "\(i)-\(Int(size.width))x\(Int(size.height))" as NSString
        if let b = cache.object(forKey: key) { return b.image }
        let img = PixelBuffers.draw(Int(size.width), Int(size.height)) { c in var p = Painter(c, size, UInt64(i + 11)); p.paint(i) } ?? CIImage(color: .gray).cropped(to: CGRect(origin: .zero, size: size))
        cache.setObject(Box(img), forKey: key)
        return img
    }

    private struct Painter {
        let c: CGContext, w: Double, h: Double, u: Double
        var rng: SeededRandom
        init(_ c: CGContext, _ s: CGSize, _ seed: UInt64) { self.c = c; w = s.width; h = s.height; u = min(s.width, s.height); rng = SeededRandom(seed) }

        func col(_ hex: String, _ a: Double = 1) -> CGColor { RGBA(hex: hex, alpha: a).cgColor }
        func sky(_ stops: [String]) {
            let g = CGGradient(colorsSpace: ColorSpaces.srgb, colors: stops.map { col($0) } as CFArray, locations: nil)!
            c.drawLinearGradient(g, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h * 0.18), options: [.drawsAfterEndLocation])
        }
        func disc(_ x: Double, _ y: Double, _ r: Double, _ color: CGColor, glow: Double = 0) {
            if glow > 0 {
                let g = CGGradient(colorsSpace: ColorSpaces.srgb, colors: [color.copy(alpha: 0.55)!, color.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
                c.drawRadialGradient(g, startCenter: CGPoint(x: x * w, y: y * h), startRadius: r * u * 0.6, endCenter: CGPoint(x: x * w, y: y * h), endRadius: glow * u, options: [])
            }
            c.setFillColor(color); c.fillEllipse(in: CGRect(x: x * w - r * u, y: y * h - r * u, width: r * u * 2, height: r * u * 2))
        }
        mutating func hills(_ base: Double, _ amp: Double, _ color: String, rough: Double = 1, a: Double = 1) {
            let p1 = rng.range(0, 6), p2 = rng.range(0, 6), f = rng.range(1.2, 2.2) * rough
            c.move(to: .zero)
            for i in 0...160 { let x = Double(i) / 160; c.addLine(to: CGPoint(x: x * w, y: (base + amp * (sin(x * f * 3 + p1) * 0.6 + sin(x * f * 7.3 + p2) * 0.28 + sin(x * f * 17 + p1) * 0.08)) * h)) }
            c.addLine(to: CGPoint(x: w, y: 0)); c.closePath(); c.setFillColor(col(color, a)); c.fillPath()
        }
        func peak(_ x: Double, _ base: Double, _ height: Double, _ half: Double, _ color: String, snow: String? = nil) {
            let top = CGPoint(x: x * w, y: (base + height) * h)
            c.move(to: CGPoint(x: (x - half) * w, y: base * h)); c.addQuadCurve(to: CGPoint(x: top.x - u * 0.03, y: top.y), control: CGPoint(x: (x - half * 0.32) * w, y: (base + height * 0.42) * h))
            c.addLine(to: CGPoint(x: top.x + u * 0.03, y: top.y)); c.addQuadCurve(to: CGPoint(x: (x + half) * w, y: base * h), control: CGPoint(x: (x + half * 0.32) * w, y: (base + height * 0.42) * h))
            c.closePath(); c.setFillColor(col(color)); let path = c.path!; c.fillPath()
            if let snow {
                c.saveGState(); c.addPath(path); c.clip(); c.setFillColor(col(snow))
                c.move(to: CGPoint(x: 0, y: h)); let n = 14
                for i in 0...n { c.addLine(to: CGPoint(x: (x - half + Double(i) / Double(n) * half * 2) * w, y: (base + height * (i % 2 == 0 ? 0.74 : 0.60)) * h)) }
                c.addLine(to: CGPoint(x: w, y: h)); c.closePath(); c.fillPath(); c.restoreGState()
            }
        }
        mutating func stars(_ n: Int, above: Double) { for _ in 0..<n { disc(rng.unit(), rng.range(above, 1), rng.range(0.0008, 0.0026), col("#FFFFFF", rng.range(0.4, 1))) } }
        mutating func cloud(_ x: Double, _ y: Double, _ s: Double, _ a: Double = 0.95) {
            for (dx, dy, r) in [(-0.16, 0.0, 0.07), (-0.07, 0.035, 0.1), (0.05, 0.05, 0.12), (0.15, 0.01, 0.08), (0.0, -0.01, 0.09)] {
                c.setFillColor(col("#FFFFFF", a)); let r2 = r * s * u; c.fillEllipse(in: CGRect(x: x * w + dx * s * u - r2, y: y * h + dy * s * u - r2, width: r2 * 2, height: r2 * 2))
            }
        }
        mutating func blossom(_ x: Double, _ y: Double, _ r: Double, _ colors: [String], _ n: Int = 90) {
            for _ in 0..<n { let a = rng.range(0, 6.283), d = sqrt(rng.unit()) * r; let k = colors[Int(rng.unit() * Double(colors.count)) % colors.count]; disc(x + cos(a) * d * u / w, y + sin(a) * d * 0.8 * u / h, r * rng.range(0.1, 0.24), col(k, 0.92)) }
        }
        func trunk(_ x: Double, _ base: Double, _ height: Double, _ color: String) {
            let t = u * 0.016
            c.setFillColor(col(color)); c.move(to: CGPoint(x: x * w - t, y: base * h)); c.addLine(to: CGPoint(x: x * w - t * 0.4, y: (base + height) * h)); c.addLine(to: CGPoint(x: x * w + t * 0.4, y: (base + height) * h)); c.addLine(to: CGPoint(x: x * w + t, y: base * h)); c.fillPath()
        }
        mutating func city(_ base: Double, _ maxH: Double, _ body: String, _ light: String, lit: Double) {
            var x = -0.02
            while x < 1.02 {
                let bw = rng.range(0.035, 0.085), bh = rng.range(0.35, 1) * maxH
                c.setFillColor(col(body)); let r = CGRect(x: x * w, y: 0, width: bw * w + 1, height: (base + bh) * h); c.fill(r)
                let s = u * 0.011
                var wy = r.maxY - s * 2.4
                while wy > base * h * 0.55 { var wx = r.minX + s * 1.1; while wx < r.maxX - s * 1.6 { if rng.unit() < lit { c.setFillColor(col(light, rng.range(0.55, 1))); c.fill(CGRect(x: wx, y: wy, width: s * 0.9, height: s * 1.2)) }; wx += s * 2 }; wy -= s * 2.6 }
                x += bw
            }
        }
        func burst(_ x: Double, _ y: Double, _ r: Double, _ color: String) {
            c.setLineWidth(max(1, u * 0.0028)); c.setLineCap(.round)
            for ring in 1...3 { for i in 0..<28 {
                let a = Double(i) / 28 * 6.283 + Double(ring) * 0.1, r2 = r * u * Double(ring) / 3
                c.setStrokeColor(col(color, 1 - Double(ring) * 0.16)); c.move(to: CGPoint(x: x * w + cos(a) * r2 * 0.74, y: y * h + sin(a) * r2 * 0.74)); c.addLine(to: CGPoint(x: x * w + cos(a) * r2, y: y * h + sin(a) * r2 - r2 * 0.03)); c.strokePath()
            } }
            disc(x, y, r * 0.05, col("#FFFFFF"), glow: r * 0.9)
        }
        func sea(_ level: Double, _ top: String, _ bottom: String) {
            c.saveGState(); c.clip(to: CGRect(x: 0, y: 0, width: w, height: level * h))
            let g = CGGradient(colorsSpace: ColorSpaces.srgb, colors: [col(top), col(bottom)] as CFArray, locations: nil)!
            c.drawLinearGradient(g, start: CGPoint(x: 0, y: level * h), end: .zero, options: []); c.restoreGState()
        }
        mutating func glints(_ level: Double, _ x: Double, _ spread: Double, _ color: String) {
            for _ in 0..<70 { let y = rng.unit() * level, s = 1 - y / level; let gw = rng.range(0.01, 0.05) * (0.4 + s) * u; c.setFillColor(col(color, 0.5)); c.fillEllipse(in: CGRect(x: (x + (rng.unit() - 0.5) * spread * (0.3 + s)) * w - gw / 2, y: y * h, width: gw, height: u * 0.0045)) }
        }

        mutating func paint(_ month: Int) {
            switch month {
            case 0: // 初日の出と富士
                sky(["#27407A", "#E0708A", "#FFC98B"]); disc(0.5, 0.52, 0.085, col("#FFF3D0"), glow: 0.6); peak(0.5, 0.24, 0.4, 0.52, "#4A5C9C", snow: "#FDFBFF"); hills(0.25, 0.03, "#2F3B70"); sea(0.2, "#C8708F", "#33407A"); glints(0.2, 0.5, 0.5, "#FFE2B0")
            case 1: // 雪の森
                sky(["#8FB4D8", "#DCE9F4", "#F6FAFD"]); hills(0.42, 0.06, "#C5D8E8"); hills(0.32, 0.05, "#E8F1F8")
                for i in 0..<9 { let x = 0.05 + Double(i) * 0.115 + rng.range(-0.02, 0.02), s = rng.range(0.7, 1.25); for k in 0..<4 { let y = 0.24 + Double(k) * 0.085 * s, half = (0.1 - Double(k) * 0.02) * s * u; c.setFillColor(col(k % 2 == 0 ? "#3E6472" : "#4C7685")); c.move(to: CGPoint(x: x * w - half, y: y * h)); c.addLine(to: CGPoint(x: x * w, y: y * h + 0.17 * s * h)); c.addLine(to: CGPoint(x: x * w + half, y: y * h)); c.fillPath(); c.setFillColor(col("#FFFFFF", 0.9)); c.move(to: CGPoint(x: x * w - half * 0.45, y: y * h + 0.095 * s * h)); c.addLine(to: CGPoint(x: x * w, y: y * h + 0.17 * s * h)); c.addLine(to: CGPoint(x: x * w + half * 0.45, y: y * h + 0.095 * s * h)); c.fillPath() } }
                hills(0.17, 0.03, "#FFFFFF"); for _ in 0..<160 { disc(rng.unit(), rng.unit(), rng.range(0.002, 0.007), col("#FFFFFF", 0.9)) }
            case 2: // 菜の花と電車
                sky(["#86C5EE", "#DDF1FB"]); cloud(0.25, 0.8, 1); cloud(0.76, 0.72, 0.8); hills(0.46, 0.05, "#8FB98A"); c.setFillColor(col("#6A7480")); c.fill(CGRect(x: 0, y: 0.355 * h, width: w, height: 0.012 * h))
                for i in 0..<3 { let r = CGRect(x: (0.2 + Double(i) * 0.24) * w, y: 0.37 * h, width: 0.23 * w, height: 0.105 * h); c.setFillColor(col("#F3F0E6")); c.addPath(CGPath(roundedRect: r, cornerWidth: r.height * 0.14, cornerHeight: r.height * 0.14, transform: nil)); c.fillPath(); c.setFillColor(col("#E1632E")); c.fill(CGRect(x: r.minX, y: r.minY + r.height * 0.14, width: r.width, height: r.height * 0.2)); c.setFillColor(col("#3E5668")); for k in 0..<5 { c.fill(CGRect(x: r.minX + r.width * (0.07 + Double(k) * 0.18), y: r.minY + r.height * 0.48, width: r.width * 0.13, height: r.height * 0.34)) } }
                hills(0.31, 0.02, "#7FA83F"); for _ in 0..<900 { let y = rng.unit() * 0.31; disc(rng.unit(), y, 0.004 + (0.31 - y) * 0.03, col(rng.unit() < 0.7 ? "#FFD93B" : "#F7BE1E")) }
            case 3: // 桜の川べり
                sky(["#9FD3F2", "#FCE9EF"]); hills(0.44, 0.04, "#B9D3A4"); sea(0.34, "#A8D6EA", "#5FA6C9"); glints(0.34, 0.5, 1, "#FFFFFF")
                for (x, s) in [(0.08, 1.2), (0.27, 0.85), (0.94, 1.3), (0.75, 0.8)] { trunk(x, 0.24, 0.36 * s, "#5B4440"); blossom(x, 0.33 + 0.36 * s, 0.24 * s, ["#FFC3D6", "#FFDCE7", "#FFAFC8", "#FFF0F4"], 130) }
                c.setFillColor(col("#8CB26A")); c.fill(CGRect(x: 0, y: 0, width: w, height: 0.1 * h)); for _ in 0..<120 { disc(rng.unit(), rng.range(0, 0.5), 0.0055, col("#FFD3E1", 0.95)) }
            case 4: // 新緑とこいのぼり
                sky(["#5FB3EA", "#D8F1FF"]); cloud(0.7, 0.82, 1.1); hills(0.4, 0.08, "#8CCB6B"); hills(0.28, 0.06, "#5FAF52"); hills(0.14, 0.04, "#3E8F43"); trunk(0.22, 0.12, 0.74, "#8A7A62")
                for (i, k) in ["#2B3A55", "#E4483D", "#2F86C8"].enumerated() { let y = 0.76 - Double(i) * 0.13, L = (0.42 - Double(i) * 0.06) * u; let x0 = 0.235 * w, y0 = y * h, t = 0.045 * u; c.move(to: CGPoint(x: x0, y: y0 + t)); c.addCurve(to: CGPoint(x: x0 + L, y: y0 + t * 0.6), control1: CGPoint(x: x0 + L * 0.35, y: y0 + t * 1.9), control2: CGPoint(x: x0 + L * 0.7, y: y0)); c.addLine(to: CGPoint(x: x0 + L * 0.9, y: y0 - t * 0.2)); c.addLine(to: CGPoint(x: x0 + L, y: y0 - t)); c.addCurve(to: CGPoint(x: x0, y: y0 - t), control1: CGPoint(x: x0 + L * 0.7, y: y0 - t * 1.6), control2: CGPoint(x: x0 + L * 0.35, y: y0 + t * 0.1)); c.setFillColor(col(k)); c.fillPath(); disc((x0 + t * 0.9) / w, (y0 + t * 0.35) / h, 0.017, col("#FFFFFF")); disc((x0 + t * 0.9) / w, (y0 + t * 0.35) / h, 0.008, col("#14181F")) }
            case 5: // 紫陽花と雨
                sky(["#6E8798", "#B7C7CF"]); hills(0.5, 0.05, "#7C9A8C"); for (x, y, r, k) in [(0.14, 0.24, 0.21, 0), (0.42, 0.17, 0.25, 1), (0.74, 0.25, 0.23, 2), (0.96, 0.13, 0.2, 1), (0.28, 0.02, 0.2, 2), (0.6, 0.0, 0.2, 0)] {
                    disc(x, y - 0.03, r * 0.98, col("#3C6B4C")); blossom(x, y, r * 0.86, [["#7F8BE0", "#A6B0F2", "#6873CF"], ["#B98BE0", "#D3B0F0", "#9C6CCB"], ["#6FB6E8", "#9ED2F5", "#4E99D3"]][k], 150) }
                c.setLineWidth(u * 0.0016); for _ in 0..<130 { let x = rng.unit() * w, y = rng.unit() * h; c.setStrokeColor(col("#FFFFFF", 0.4)); c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x - u * 0.008, y: y - u * 0.055)); c.strokePath() }
            case 6: // 夏の海
                sky(["#1E86D6", "#8FD6F7"]); cloud(0.72, 0.6, 1.9); cloud(0.5, 0.55, 1.3); cloud(0.16, 0.8, 0.7, 0.8); sea(0.46, "#1593C7", "#5FD6D0"); glints(0.4, 0.6, 1.2, "#FFFFFF")
                c.move(to: CGPoint(x: 0, y: 0)); c.addLine(to: CGPoint(x: 0, y: 0.17 * h)); c.addCurve(to: CGPoint(x: w, y: 0.08 * h), control1: CGPoint(x: w * 0.35, y: 0.24 * h), control2: CGPoint(x: w * 0.6, y: 0.04 * h)); c.addLine(to: CGPoint(x: w, y: 0)); c.setFillColor(col("#F7E3B5")); c.fillPath()
                let px = 0.2 * w, py = 0.12 * h; c.setStrokeColor(col("#FFFFFF")); c.setLineWidth(u * 0.012); c.move(to: CGPoint(x: px, y: py)); c.addLine(to: CGPoint(x: px + u * 0.05, y: py + u * 0.34)); c.strokePath(); for k in 0..<6 { c.move(to: CGPoint(x: px + u * 0.05, y: py + u * 0.36)); c.addArc(center: CGPoint(x: px + u * 0.05, y: py + u * 0.27), radius: u * 0.21, startAngle: .pi * (0.02 + Double(k) * 0.16), endAngle: .pi * (0.02 + Double(k + 1) * 0.16), clockwise: false); c.setFillColor(col(k % 2 == 0 ? "#F0523D" : "#FFF6E8")); c.fillPath() }
            case 7: // 花火
                sky(["#070B26", "#16204F", "#3B2F66"]); stars(90, above: 0.45); burst(0.32, 0.68, 0.27, "#FFC04D"); burst(0.68, 0.76, 0.21, "#FF6B8E"); burst(0.56, 0.5, 0.15, "#7FE0FF"); city(0.1, 0.13, "#0B0F24", "#FFD98A", lit: 0.35); sea(0.12, "#1C2350", "#0A0E26"); glints(0.12, 0.35, 0.5, "#FFC04D"); glints(0.12, 0.7, 0.4, "#FF6B8E")
            case 8: // 月とすすき
                sky(["#141B3C", "#38406E", "#8A6F8E"]); stars(60, above: 0.5); disc(0.68, 0.68, 0.15, col("#FFF1C2"), glow: 0.5); hills(0.26, 0.05, "#262B4C"); hills(0.14, 0.04, "#161A33")
                c.setLineCap(.round); for _ in 0..<46 { let x = rng.unit(), top = rng.range(0.3, 0.6), lean = rng.range(0.02, 0.09); c.setStrokeColor(col("#C9A96A", 0.9)); c.setLineWidth(u * 0.0028); c.move(to: CGPoint(x: x * w, y: 0)); let tip = CGPoint(x: (x + lean) * w, y: top * h); c.addQuadCurve(to: tip, control: CGPoint(x: x * w, y: top * h * 0.8)); c.strokePath(); c.setStrokeColor(col("#F2DFB0", 0.85)); c.setLineWidth(u * 0.009); c.move(to: tip); c.addQuadCurve(to: CGPoint(x: tip.x + u * 0.05, y: tip.y - u * 0.045), control: CGPoint(x: tip.x + u * 0.035, y: tip.y + u * 0.01)); c.strokePath() }
            case 9: // 紅葉の山
                sky(["#79B8E4", "#F3E6CF"]); peak(0.62, 0.35, 0.42, 0.55, "#7C8CA8", snow: "#F4F6FA"); hills(0.42, 0.06, "#C56A2E"); for _ in 0..<130 { let x = rng.unit(); disc(x, rng.range(0.24, 0.46), rng.range(0.02, 0.045), col(["#D9432B", "#E98A24", "#F4B73B", "#B83A24", "#8C9A3A"][Int(rng.unit() * 5)])) }; sea(0.24, "#7FB0CC", "#2F5E7E"); glints(0.24, 0.55, 1, "#FFE3B8")
            case 10: // 夕暮れの街
                sky(["#3C3A78", "#C5627C", "#FFB36B"]); disc(0.28, 0.4, 0.075, col("#FFE7B0"), glow: 0.5); city(0.22, 0.26, "#5A4672", "#FFD48A", lit: 0.12); city(0.12, 0.27, "#2E2747", "#FFCB73", lit: 0.42); c.setFillColor(col("#17142A")); c.fill(CGRect(x: 0, y: 0, width: w, height: 0.09 * h)); for i in 0..<16 { disc(Double(i) / 15, 0.05, 0.008, col(i % 2 == 0 ? "#FFF2C8" : "#FF6A55"), glow: 0.035) }
            default: // 冬の灯り
                sky(["#0A1230", "#1F2C5C", "#4A4274"]); stars(50, above: 0.5); city(0.2, 0.22, "#141A38", "#FFDF9A", lit: 0.5)
                for k in 0..<6 { let y = 0.16 + Double(k) * 0.105, half = (0.25 - Double(k) * 0.037) * u; c.setFillColor(col(k % 2 == 0 ? "#1F5B45" : "#27705A")); c.move(to: CGPoint(x: 0.5 * w - half, y: y * h)); c.addLine(to: CGPoint(x: 0.5 * w, y: (y + 0.2) * h)); c.addLine(to: CGPoint(x: 0.5 * w + half, y: y * h)); c.fillPath() }
                for _ in 0..<85 { let y = rng.range(0.17, 0.84), half = 0.25 * (1 - (y - 0.16) / 0.72); disc(0.5 + rng.range(-half, half) * u / w * 0.9, y, 0.0075, col(["#FFD45A", "#FF6A6A", "#8FE3FF", "#FFFFFF"][Int(rng.unit() * 4)]), glow: 0.03) }
                disc(0.5, 0.885, 0.024, col("#FFE680"), glow: 0.12); hills(0.13, 0.015, "#E9F0FA"); for _ in 0..<130 { disc(rng.unit(), rng.unit(), rng.range(0.0015, 0.0055), col("#FFFFFF", 0.85)) }
            }
        }
    }
}
