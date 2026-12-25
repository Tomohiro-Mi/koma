import CoreGraphics
import Foundation
import KomaCore

/// キャンバスで掴むための枠。画面比（左上原点）で表す。
public struct ClipBox: Equatable, Sendable {
    public var center: CGPoint
    public var size: CGSize
    /// 度（時計回り）
    public var rotation: Double

    public func contains(_ p: CGPoint, canvas: CGSize) -> Bool {
        let dx = (p.x - center.x) * canvas.width, dy = (p.y - center.y) * canvas.height, a = -rotation * .pi / 180
        let x = dx * cos(a) - dy * sin(a), y = dx * sin(a) + dy * cos(a)
        return abs(x) <= size.width * canvas.width / 2 && abs(y) <= size.height * canvas.height / 2
    }
}

public enum Geometry {
    public static func box(_ clip: Clip, _ project: Project, frame: Int) -> ClipBox? {
        let local = Double(frame - clip.start), size = project.settings.size
        let v = { (p: AnimProperty) in clip.value(p, atLocal: local) }
        let scale = max(0.001, v(.scale))
        switch clip.content {
        case .title(let spec):
            let r = TitleRenderer.shared.extent(spec, size: size)
            // 題字は基準点を中心に拡大・回転する
            let ax = spec.anchorX, ay = spec.anchorY, a = v(.rotation) * .pi / 180
            let dx = (r.x + r.w / 2 - ax) * scale * size.width, dy = (r.y + r.h / 2 - ay) * scale * size.height
            return ClipBox(center: CGPoint(x: ax + v(.x) + (dx * cos(a) - dy * sin(a)) / size.width, y: ay + v(.y) + (dx * sin(a) + dy * cos(a)) / size.height),
                           size: CGSize(width: r.w * scale, height: r.h * scale), rotation: v(.rotation))
        case .media, .placeholder:
            var w = clip.cell.w, h = clip.cell.h
            if clip.fit == .fit, let m = project.mediaItem(for: clip), m.width > 0, m.height > 0 {
                let mw = Double(m.width) * max(0.02, 1 - clip.crop.left - clip.crop.right), mh = Double(m.height) * max(0.02, 1 - clip.crop.top - clip.crop.bottom)
                let k = min(w * size.width / mw, h * size.height / mh)
                w = mw * k / size.width; h = mh * k / size.height
            }
            return ClipBox(center: CGPoint(x: clip.cell.x + clip.cell.w / 2 + v(.x), y: clip.cell.y + clip.cell.h / 2 + v(.y)), size: CGSize(width: w * scale, height: h * scale), rotation: v(.rotation))
        case .background, .overlay:
            return ClipBox(center: CGPoint(x: 0.5 + v(.x), y: 0.5 + v(.y)), size: CGSize(width: scale, height: scale), rotation: v(.rotation))
        case .adjustment: return nil
        }
    }
}
