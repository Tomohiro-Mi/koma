import CoreGraphics
import CoreImage
import Foundation
import KomaCore

/// 枠や計器など、画面に重ねる飾り。粒子や光はシェーダー、線と文字は CGContext で描く。
enum OverlayRenderer {
    private final class Box { let image: CIImage; init(_ i: CIImage) { image = i } }
    private static let still: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 12; return c }()

    static func image(_ o: OverlaySpec, size: CGSize, time: Double, frame: Double, plan: RenderPlan?, clip: Clip?) -> CIImage? {
        let w = size.width, h = size.height, u = min(w, h)
        func cached(_ body: @escaping (CGContext) -> Void) -> CIImage? {
            let key = "\(o.hashValue)|\(Int(w))x\(Int(h))" as NSString
            if let b = still.object(forKey: key) { return b.image }
            guard let i = PixelBuffers.draw(Int(w), Int(h), body) else { return nil }
            still.setObject(Box(i), forKey: key)
            return i
        }
        func draw(_ body: (CGContext) -> Void) -> CIImage? { PixelBuffers.draw(Int(w), Int(h), body) }
        let color = o.color.cgColor
        let full = CGRect(origin: .zero, size: size)

        switch o.type {
        case "letterbox":
            return cached { c in
                // 強さ 0.5 で 2.35:1 になる
                let ratio = 1.95 + o.amount * 0.8
                c.setFillColor(.black)
                if w >= h { let bar = max(0, (h - w / ratio) / 2); c.fill([CGRect(x: 0, y: 0, width: w, height: bar), CGRect(x: 0, y: h - bar, width: w, height: bar)]) }
                else { let bar = h * 0.05 * (0.5 + o.amount * 1.4); c.fill([CGRect(x: 0, y: 0, width: w, height: bar), CGRect(x: 0, y: h - bar, width: w, height: bar)]) }
            }
        case "whiteFrame", "roundFrame":
            return cached { c in
                let b = u * (0.015 + o.amount * 0.06)
                let r = o.type == "roundFrame" ? u * 0.10 : 0
                c.addRect(full); c.addPath(CGPath(roundedRect: full.insetBy(dx: b, dy: b), cornerWidth: r, cornerHeight: r, transform: nil))
                c.setFillColor(color); c.fillPath(using: .evenOdd)
            }
        case "instant":
            return cached { c in
                let b = u * (0.02 + o.amount * 0.05)
                let inner = CGRect(x: b, y: b * 3.6, width: w - b * 2, height: h - b * 4.6)
                c.addRect(full); c.addRect(inner); c.setFillColor(CGColor(srgbRed: 0.975, green: 0.965, blue: 0.94, alpha: 1)); c.fillPath(using: .evenOdd)
                c.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.18)); c.setLineWidth(max(1, u * 0.002)); c.stroke(inner)
                if !o.text.isEmpty { label(c, o.text, "Klee-Demibold", b * 1.5, CGPoint(x: w / 2, y: b * 1.8), CGColor(srgbRed: 0.2, green: 0.18, blue: 0.2, alpha: 1), .center) }
            }
        case "filmStrip":
            return cached { c in
                let band = u * (0.05 + o.amount * 0.07), hole = band * 0.5
                c.setFillColor(CGColor(srgbRed: 0.03, green: 0.028, blue: 0.026, alpha: 1))
                let bars = w >= h ? [CGRect(x: 0, y: 0, width: w, height: band), CGRect(x: 0, y: h - band, width: w, height: band)]
                                  : [CGRect(x: 0, y: 0, width: band, height: h), CGRect(x: w - band, y: 0, width: band, height: h)]
                for b in bars { c.addRect(b) }
                let long = max(w, h), n = Int((long / (hole * 1.9)).rounded()), step = long / Double(n)
                for b in bars { for i in 0..<n {
                    let at = (Double(i) + 0.5) * step
                    let r = w >= h ? CGRect(x: at - hole * 0.62, y: b.midY - hole / 2, width: hole * 1.24, height: hole) : CGRect(x: b.midX - hole / 2, y: at - hole * 0.62, width: hole, height: hole * 1.24)
                    c.addPath(CGPath(roundedRect: r, cornerWidth: hole * 0.2, cornerHeight: hole * 0.2, transform: nil))
                } }
                c.fillPath(using: .evenOdd)
            }
        case "viewfinder":
            return draw { c in
                let m = u * 0.055, a = u * 0.09
                c.setAlpha(o.amount); c.setStrokeColor(color); c.setLineWidth(max(1, u * 0.004))
                let r = full.insetBy(dx: m, dy: m)
                for (x, sx) in [(r.minX, 1.0), (r.maxX, -1.0)] { for (y, sy) in [(r.minY, 1.0), (r.maxY, -1.0)] {
                    c.move(to: CGPoint(x: x, y: y + a * sy)); c.addLine(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x + a * sx, y: y))
                } }
                let q = u * 0.03
                c.move(to: CGPoint(x: w / 2 - q, y: h / 2)); c.addLine(to: CGPoint(x: w / 2 + q, y: h / 2)); c.move(to: CGPoint(x: w / 2, y: h / 2 - q)); c.addLine(to: CGPoint(x: w / 2, y: h / 2 + q))
                c.strokePath()
                if time.truncatingRemainder(dividingBy: 1.2) < 0.75 { c.setFillColor(CGColor(srgbRed: 1, green: 0.2, blue: 0.18, alpha: 1)); c.fillEllipse(in: CGRect(x: r.minX + u * 0.03, y: r.maxY - u * 0.068, width: u * 0.026, height: u * 0.026)) }
                label(c, "REC", "HelveticaNeue-Bold", u * 0.034, CGPoint(x: r.minX + u * 0.07, y: r.maxY - u * 0.055), color, .left)
                label(c, clock(time, fps: plan?.project.fps ?? 30), "Menlo-Bold", u * 0.03, CGPoint(x: w / 2, y: r.minY + u * 0.04), color, .center)
                let bat = CGRect(x: r.maxX - u * 0.1, y: r.maxY - u * 0.07, width: u * 0.06, height: u * 0.03)
                c.stroke(bat); c.setFillColor(color); c.fill(bat.insetBy(dx: u * 0.006, dy: u * 0.006)); c.fill(CGRect(x: bat.maxX + u * 0.003, y: bat.midY - u * 0.006, width: u * 0.005, height: u * 0.012))
            }
        case "vhsHud":
            return draw { c in
                c.setAlpha(o.amount)
                let s = u * 0.058, m = u * 0.075
                c.setShadow(offset: CGSize(width: s * 0.05, height: -s * 0.05), blur: 0, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.7))
                label(c, "PLAY", "Menlo-Bold", s, CGPoint(x: m, y: h - m - s * 0.4), color, .left)
                c.setFillColor(color); let px = m + s * 2.9, py = h - m - s * 0.4
                c.move(to: CGPoint(x: px, y: py - s * 0.36)); c.addLine(to: CGPoint(x: px, y: py + s * 0.36)); c.addLine(to: CGPoint(x: px + s * 0.6, y: py)); c.fillPath()
                label(c, "SP " + clock(frame / Double(plan?.project.fps ?? 30), fps: 0), "Menlo-Bold", s, CGPoint(x: w - m, y: h - m - s * 0.4), color, .right)
                if let d = date(plan, frame) {
                    let k = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: d)
                    label(c, String(format: "%@%d:%02d", k.hour! < 12 ? "AM " : "PM ", k.hour! % 12 == 0 ? 12 : k.hour! % 12, k.minute!), "Menlo-Bold", s, CGPoint(x: m, y: m + s * 1.5), color, .left)
                    label(c, String(format: "%d.%2d.%2d", k.year!, k.month!, k.day!), "Menlo-Bold", s, CGPoint(x: m, y: m + s * 0.3), color, .left)
                }
            }
        case "dateStamp":
            guard let d = date(plan, frame) else { return nil }
            return draw { c in
                let k = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: d), s = u * 0.05
                let orange = o.color == .white ? CGColor(srgbRed: 1, green: 0.58, blue: 0.2, alpha: 1) : color
                c.setAlpha(o.amount); c.setShadow(offset: .zero, blur: s * 0.35, color: CGColor(srgbRed: 1, green: 0.3, blue: 0, alpha: 0.9))
                label(c, String(format: "'%02d %2d %2d", k.year! % 100, k.month!, k.day!), "Menlo-Bold", s, CGPoint(x: w - u * 0.07, y: u * 0.085), orange, .right)
            }
        case "progress":
            let total = Double(max(1, plan?.project.duration ?? 1))
            return draw { c in
                let bar = u * 0.009
                c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.28)); c.fill(CGRect(x: 0, y: 0, width: w, height: bar))
                c.setFillColor(color); c.fill(CGRect(x: 0, y: 0, width: w * (frame / total).clamped(to: 0...1), height: bar))
            }
        case "timecode":
            return draw { c in
                let s = u * 0.04, r = CGRect(x: w / 2 - s * 3.6, y: u * 0.05, width: s * 7.2, height: s * 1.7)
                c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6)); c.fill(r)
                label(c, clock(frame / Double(plan?.project.fps ?? 30), fps: plan?.project.fps ?? 30), "Menlo-Bold", s, CGPoint(x: r.midX, y: r.midY), color, .center)
            }
        default:
            let v = CIVector(x: o.amount, y: time + 3, z: o.speed, w: 1)
            return Kernels.apply("ov_" + o.type, .overlays, extent: full, [v, CIVector(x: o.color.r, y: o.color.g, z: o.color.b, w: 1), CIVector(x: w, y: h)])
        }
    }

    private static func clock(_ t: Double, fps: FrameRate) -> String {
        let s = Int(t)
        let base = String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
        return fps > 0 ? base + String(format: ":%02d", Int((t - Double(s)) * Double(fps) + 0.001)) : base
    }

    /// 再生位置に映っている素材の撮影日時
    private static func date(_ plan: RenderPlan?, _ frame: Double) -> Date? {
        guard let plan else { return nil }
        for row in plan.rows {
            if let c = row.track.clips.last(where: { Double($0.start) <= frame && $0.mediaID.flatMap { plan.media[$0]?.createdAt } != nil }), let id = c.mediaID { return plan.media[id]?.createdAt }
        }
        return nil
    }

    static func label(_ c: CGContext, _ text: String, _ font: String, _ size: CGFloat, _ at: CGPoint, _ color: CGColor, _ align: TitleElement.Align, limit: Double = 1e6) {
        let e = TitleElement.text(text, font: font, size: 0.1) { $0.align = align }
        let l = TitleRenderer.shared.layout(text, e, size: size, limit: limit)
        c.setFillColor(color)
        for g in l.glyphs { if let p = g.path { var m = CGAffineTransform(translationX: at.x + g.origin.x, y: at.y + g.origin.y); if let q = p.copy(using: &m) { c.addPath(q) } } }
        c.fillPath()
    }
}
