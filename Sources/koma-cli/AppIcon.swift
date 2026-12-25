import CoreGraphics
import Foundation

/// アプリのアイコン。送り穴のあるフィルムの一コマに再生の三角。
enum AppIcon {
    static func draw(_ px: Int) -> CGImage {
        let s = Double(px)
        let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func color(_ h: Int, _ a: Double = 1) -> CGColor { CGColor(srgbRed: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, alpha: a) }
        // macOS の標準的な余白（1024 のうち 100）
        let body = CGRect(x: s * 0.098, y: s * 0.098, width: s * 0.804, height: s * 0.804)
        let shape = CGPath(roundedRect: body, cornerWidth: s * 0.18, cornerHeight: s * 0.18, transform: nil)
        c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.02, color: color(0, 0.35)); c.addPath(shape); c.setFillColor(color(0x26272A)); c.fillPath(); c.restoreGState()
        c.saveGState(); c.addPath(shape); c.clip()
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [color(0x3A3C42), color(0x1E1F22)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
        // 左右の端が枠の外へ続くフィルム
        let film = CGRect(x: body.minX - s * 0.1, y: s * 0.27, width: body.width + s * 0.2, height: s * 0.46)
        c.setFillColor(color(0xFFB224)); c.fill(film)
        let hole = CGSize(width: s * 0.062, height: s * 0.056), n = 7, step = body.width / Double(n)
        c.setFillColor(color(0x26272A))
        for i in 0..<n { for y in [film.minY + s * 0.03, film.maxY - s * 0.03 - hole.height] {
            c.addPath(CGPath(roundedRect: CGRect(x: body.minX + step * (Double(i) + 0.5) - hole.width / 2, y: y, width: hole.width, height: hole.height), cornerWidth: s * 0.012, cornerHeight: s * 0.012, transform: nil))
        } }
        c.fillPath()
        let frame = CGRect(x: s * 0.27, y: film.minY + s * 0.115, width: s * 0.46, height: film.height - s * 0.23)
        c.setFillColor(color(0x201703)); c.addPath(CGPath(roundedRect: frame, cornerWidth: s * 0.02, cornerHeight: s * 0.02, transform: nil)); c.fillPath()
        c.setFillColor(color(0xFFF3D6)); c.move(to: CGPoint(x: s * 0.455, y: frame.midY + s * 0.075)); c.addLine(to: CGPoint(x: s * 0.575, y: frame.midY)); c.addLine(to: CGPoint(x: s * 0.455, y: frame.midY - s * 0.075)); c.closePath(); c.fillPath()
        c.restoreGState()
        return c.makeImage()!
    }
}
