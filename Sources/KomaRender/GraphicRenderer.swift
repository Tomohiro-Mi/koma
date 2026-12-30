import CoreGraphics
import CoreImage
import Foundation
import KomaCore

enum GraphicRenderer {
    private final class Box { let image: CIImage; init(_ i: CIImage) { image = i } }
    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>(); c.totalCostLimit = 72 * 1024 * 1024; return c
    }()

    static func image(_ g: GraphicSpec, size: CGSize, time: Double, progress: Double, pulse: Double) -> CIImage? {
        let u = min(size.width, size.height)
        let p = progress.clamped(to: 0...1), response = g.bpmResponse.clamped(to: 0...1) * pulse
        let key = "\(g.hashValue)/\(size.width)/\(size.height)/\(p)" as NSString
        let cacheable = g.spin == 0 && g.bpmResponse == 0 && (g.art?.march ?? 0) == 0
        if cacheable, let hit = cache.object(forKey: key) { return hit.image }
        if let art = g.art {
            let image = VectorRenderer.render(art,g,size:size,time:time,p:p,response:response)
            if cacheable,let image { cache.setObject(Box(image),forKey:key,cost:Int(size.width*size.height*4)) }
            return image
        }
        let w = g.width.clamped(to: 0.01...3) * u, h = g.height.clamped(to: 0.01...3) * u
        let r = CGRect(x: -w/2, y: -h/2, width: w, height: h)
        let n = g.sides.clamped(to: 3...64), line = max(0.75, u * g.strokeWidth)
        let image = PixelBuffers.draw(Int(size.width), Int(size.height)) { c in
            c.translateBy(x: size.width / 2, y: size.height / 2)
            c.rotate(by: -time * g.spin * .pi / 180)
            c.scaleBy(x: 1 + response * 0.14, y: 1 + response * 0.14)
            c.setLineCap(.round); c.setLineJoin(.round); c.setLineWidth(line)
            c.setStrokeColor(g.stroke.cgColor); c.setFillColor(g.fill.cgColor)
            func point(_ a: Double, _ k: Double = 1) -> CGPoint { CGPoint(x: w * cos(a) * k / 2, y: h * sin(a) * k / 2) }
            func ink(_ path: CGPath, _ from: RGBA, _ to: RGBA, _ box: CGRect) {
                c.saveGState(); c.addPath(path)
                if g.gradient, let gradient = CGGradient(colorsSpace: ColorSpaces.srgb, colors: [from.cgColor, to.cgColor] as CFArray, locations: nil) {
                    c.clip()
                    c.drawLinearGradient(gradient, start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY),
                                         options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                } else { c.setFillColor(from.cgColor); c.fillPath() }
                c.restoreGState()
            }
            func rounded(_ rect: CGRect, radius: Double) -> CGPath {
                let d = max(0, min(radius, rect.width / 2, rect.height / 2))
                return CGPath(roundedRect: rect, cornerWidth: d, cornerHeight: d, transform: nil)
            }
            func smoothStroke(_ pts: [CGPoint], _ fraction: Double) {
                guard let first = pts.first, pts.count > 1, fraction > 0 else { return }
                let lengths = zip(pts, pts.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
                var remaining = lengths.reduce(0,+) * fraction
                c.move(to: first)
                for (i, d) in lengths.enumerated() where remaining > 0 {
                    let a = pts[i], b = pts[i+1], k = min(1, remaining / max(0.00001,d))
                    c.addLine(to: CGPoint(x: a.x + (b.x-a.x)*k, y: a.y + (b.y-a.y)*k))
                    remaining -= d
                }
                c.strokePath()
            }
            switch g.kind {
            case .ring:
                let radius = min(w,h)*0.5
                c.setStrokeColor(g.fill.with(alpha: 0.16).cgColor)
                c.strokeEllipse(in: CGRect(x: -radius, y: -radius, width: 2*radius, height: 2*radius))
                if p > 0 {
                    c.addArc(center: .zero, radius: radius, startAngle: .pi/2, endAngle: .pi/2 - p * 2 * .pi, clockwise: true)
                    c.replacePathWithStrokedPath()
                    if let path = c.path { c.beginPath(); ink(path, g.fill, g.accent, r) }
                }
                OverlayRenderer.label(c, "\(Int((p * 100).rounded()))" + g.primary, "AvenirNext-Heavy", radius * 0.54,
                                      CGPoint(x: 0, y: g.secondary.isEmpty ? 0 : radius * 0.1), g.stroke.cgColor, .center, limit: radius*1.55)
                OverlayRenderer.label(c, g.secondary, "AvenirNext-Medium", radius*0.15, CGPoint(x: 0, y: -radius*0.31),
                                      g.stroke.with(alpha: 0.78).cgColor, .center, limit: radius*1.55)
            case .badge:
                c.saveGState()
                c.clip(to: CGRect(x: r.minX, y: r.minY, width: w*p, height: h))
                c.addPath(rounded(r, radius: g.radius*u)); c.setFillColor(g.fill.cgColor); c.fillPath()
                let x = r.minX + h*0.23
                c.setFillColor(g.accent.cgColor)
                c.fill(CGRect(x: r.minX + h*0.09, y: -h*0.29, width: h*0.034, height: h*0.58))
                let maxW = max(1, w - h*0.35)
                OverlayRenderer.label(c, g.primary, "HiraginoSans-W7", h*0.31, CGPoint(x: x, y: g.secondary.isEmpty ? 0 : h*0.12), g.stroke.cgColor, .left, limit: maxW)
                OverlayRenderer.label(c, g.secondary, "HiraginoSans-W4", h*0.16, CGPoint(x: x, y: -h*0.2), g.accent.cgColor, .left, limit: maxW)
                c.restoreGState()
            case .bars, .line:
                let data = g.values.prefix(64).map { $0.clamped(to: -1e9...1e9) }
                let low = min(data.min() ?? 0, 0), top = max(data.max() ?? 1, 0)
                let scale = h / max(0.000001, top-low)
                let y0 = r.minY - low*scale
                c.setStrokeColor(g.stroke.with(alpha: 0.26).cgColor); c.setLineWidth(max(1,u*0.0015))
                c.move(to: .init(x: r.minX, y: y0)); c.addLine(to: .init(x: r.maxX, y: y0)); c.strokePath()
                let step = w / Double(max(1, data.count))
                if g.kind == .bars {
                    for (i, value) in data.enumerated() {
                        let v = value * scale * ((p - Double(i) / Double(data.count)*0.18)/0.85).clamped(to: 0...1)
                        guard abs(v) > 0.001 else { continue }
                        let bar = CGRect(x: r.minX + step * (Double(i)+0.13), y: min(y0, y0+v), width: step * 0.74, height: abs(v))
                        ink(rounded(bar, radius: g.radius*u), g.fill, g.accent, bar)
                    }
                } else {
                    let pts = data.enumerated().map { i, v in CGPoint(x: r.minX + step * (Double(i)+0.5), y: y0 + v*scale) }
                    c.saveGState()
                    c.clip(to: .init(x: r.minX-line, y: r.minY-2*line, width: (w + 2*line)*p, height: h+4*line))
                    c.setLineWidth(line); c.setStrokeColor(g.fill.cgColor); smoothStroke(pts, 1)
                    for pt in pts { c.setFillColor(g.accent.cgColor); c.fillEllipse(in: CGRect(x: pt.x-line, y: pt.y-line, width: 2*line, height: 2*line)) }
                    c.restoreGState()
                }
            case .arrow:
                let x = r.minX + w*p
                if p > 0 { smoothStroke([CGPoint(x:r.minX,y:0),CGPoint(x:x,y:0)],1) }
                let d = min(w*p*0.5, h*0.5)
                smoothStroke([CGPoint(x:x-d,y:d),CGPoint(x:x,y:0),CGPoint(x:x-d,y:-d)],1)
            case .path:
                var pts = g.points.prefix(128).map { CGPoint(x: ($0.x-0.5)*w, y: (0.5-$0.y)*h) }
                if g.isClosed, let first = pts.first {
                    let path = CGMutablePath(); path.addLines(between: pts); path.closeSubpath()
                    c.saveGState(); c.setAlpha(p); ink(path, g.fill, g.accent, r); c.restoreGState()
                    pts.append(first)
                }
                smoothStroke(pts,p)
            case .orbit, .burst:
                for i in 0..<n {
                    let f = Double(i)/Double(n), a = .pi/2 - 2 * .pi * f
                    if f >= p { break }
                    let color = g.fill.mixed(with: g.accent, f)
                    if g.kind == .orbit {
                        let v = point(a, 0.82), d = min(w,h) * (0.02+0.06*(1-f))
                        c.setFillColor(color.cgColor); c.fillEllipse(in: CGRect(x: v.x-d, y: v.y-d, width: 2*d, height: 2*d))
                    } else {
                        c.setStrokeColor(color.cgColor); c.move(to: point(a, 0.48 - response*0.25)); c.addLine(to: point(a, i % 2 == 0 ? 1 : 0.8)); c.strokePath()
                    }
                }
            case .rectangle, .ellipse, .star, .polygon:
                let path = CGMutablePath()
                if g.kind == .rectangle { path.addPath(rounded(r, radius: g.radius*u)) }
                else if g.kind == .ellipse { path.addEllipse(in: r) }
                else {
                    let count = n * (g.kind == .star ? 2 : 1)
                    path.addLines(between: (0..<count).map { i in point(.pi/2 - 2 * .pi * Double(i) / Double(count), g.kind == .star && i % 2 == 1 ? 0.48 : 1) })
                    path.closeSubpath()
                }
                c.clip(to: CGRect(x: r.minX-line, y: r.minY-line, width: (w + 2*line)*p, height: h+2*line))
                ink(path,g.fill,g.accent,r)
                if g.strokeWidth > 0 { c.addPath(path); c.strokePath() }
            }
        }
        if cacheable, let image { cache.setObject(Box(image), forKey: key, cost: Int(size.width*size.height*4)) }
        return image
    }
}
