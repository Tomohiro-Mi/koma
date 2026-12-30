import AppKit
import AVFoundation
import CoreImage
import KomaCore
import KomaRender
import SwiftUI

struct CanvasRep: NSViewRepresentable {
    let editor: Editor
    let revision: Int
    let selection: Set<UUID>
    let frame: Int
    let isPlaying: Bool
    let guides: Bool
    let isPicking: Bool
    func makeNSView(context: Context) -> CanvasNSView { CanvasNSView(editor: editor) }
    func updateNSView(_ v: CanvasNSView, context: Context) {
        v.aspect = editor.project.settings.aspect
        v.overlay.reference = editor.showsScopes && editor.tab == .filters ? editor.scopeReference : nil
        v.overlay.split = editor.scopeSplit
        v.overlay.isBusy = isPlaying; v.overlay.guides = guides; v.overlay.isPicking = isPicking
        v.needsLayout = true; v.overlay.needsDisplay = true
    }
}

final class CanvasNSView: NSView {
    private let screen = AVPlayerLayer()
    let overlay: CanvasOverlay
    var aspect = 16.0 / 9
    init(editor: Editor) {
        overlay = CanvasOverlay(editor: editor)
        super.init(frame: .zero)
        wantsLayer = true; layer?.backgroundColor = NSColor(hex: 0x1B1C1E).cgColor
        screen.player = editor.playback.player; screen.videoGravity = .resize
        screen.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(screen); addSubview(overlay)
    }
    required init?(coder: NSCoder) { fatalError() }

    #if DEBUG
    /// cacheDisplay は AVPlayerLayer を記録しない。実際のプレイヤー出力をキャプチャ時だけ同じ枠に描く。
    func testFrame() -> (NSImageView?, String) {
        guard let item = screen.player?.currentItem, let tap = item.outputs.first(where: { $0 is AVPlayerItemVideoOutput }) as? AVPlayerItemVideoOutput else {
            return (nil, "no item")
        }
        var time = CMTime.invalid
        guard let buffer = tap.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &time) else {
            return (nil, "ready \(screen.isReadyForDisplay) no frame \(item.status.rawValue) \(item.error?.localizedDescription ?? "")")
        }
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let cg = FrameRenderer.shared.cgImage(ci, size: ci.extent.size) else { return (nil, "no pixels") }
        let view = NSImageView(frame: screen.frame)
        view.imageScaling = .scaleAxesIndependently
        view.image = NSImage(cgImage: cg, size: screen.frame.size)
        addSubview(view, positioned: .below, relativeTo: overlay)
        return (view, "ready \(screen.isReadyForDisplay) frame \(time.seconds) size \(cg.width) \(cg.height)")
    }
    #endif
    override func layout() {
        super.layout()
        let pad = 14.0, area = bounds.insetBy(dx: pad, dy: pad)
        guard area.width > 10, area.height > 10 else { return }
        let w = min(area.width, area.height * aspect), h = w / aspect
        let stage = CGRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w.rounded(), height: h.rounded())
        CATransaction.begin(); CATransaction.setDisableActions(true); screen.frame = stage; CATransaction.commit()
        overlay.frame = bounds; overlay.stage = CGRect(x: stage.minX, y: bounds.height - stage.maxY, width: stage.width, height: stage.height)
    }
}

/// 画面の上で直接つかんで、動かす・大きさを変える・回す
final class CanvasOverlay: NSView {
    private let editor: Editor
    /// 上が原点の座標での画面の位置
    var stage = CGRect.zero
    var isBusy = false
    var reference: NSImage?
    var split = 0.5
    var guides = false
    /// 画面から色を選んでいるところか
    var isPicking = false { didSet { if isPicking != oldValue { window?.invalidateCursorRects(for: self) } } }
    override func resetCursorRects() { if isPicking { addCursorRect(stage, cursor: .crosshair) } }
    private var lines: [(CGPoint, CGPoint)] = []

    init(editor: Editor) { self.editor = editor; super.init(frame: .zero); wantsLayer = true; clipsToBounds = true; registerForDraggedTypes([.string, .fileURL]) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var clip: Clip? { editor.single.flatMap { c in c.start <= editor.playhead && editor.playhead < c.end ? c : nil } }
    private func box(_ c: Clip) -> ClipBox? {
        guard let l = editor.project.locate(c.id), editor.project.tracks[l.track].kind == .video else { return nil }
        return Geometry.box(c, editor.project, frame: editor.playhead)
    }
    private func at(_ u: CGPoint) -> CGPoint { CGPoint(x: stage.minX + u.x * stage.width, y: stage.minY + u.y * stage.height) }
    private func unit(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - stage.minX) / max(1, stage.width), y: (p.y - stage.minY) / max(1, stage.height)) }
    private func corners(_ b: ClipBox) -> [CGPoint] {
        let c = at(b.center), w = b.size.width * stage.width / 2, h = b.size.height * stage.height / 2, a = b.rotation * .pi / 180
        return [(-w, -h), (w, -h), (w, h), (-w, h)].map { x, y in CGPoint(x: c.x + x * cos(a) - y * sin(a), y: c.y + x * sin(a) + y * cos(a)) }
    }
    private func knob(_ b: ClipBox) -> CGPoint {
        let c = at(b.center), h = b.size.height * stage.height / 2 + 24, a = b.rotation * .pi / 180
        let p = CGPoint(x: c.x + h * sin(a), y: c.y - h * cos(a))
        // 画面の外に出るときは内側に置く
        return p.y < 8 ? CGPoint(x: c.x + max(20, h - 48) * sin(a), y: c.y - max(20, h - 48) * cos(a)) : p
    }

    override func draw(_ dirty: NSRect) {
        guard stage.width > 0 else { return }
        if let reference, !isPicking {
            NSGraphicsContext.saveGraphicsState()
            let left = CGRect(x: stage.minX, y: stage.minY, width: stage.width*split, height: stage.height)
            NSBezierPath(rect: left).addClip()
            reference.draw(in: stage, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(rect: CGRect(x: left.maxX-0.6, y: stage.minY, width: 1.2, height: stage.height)).fill()
        }
        if guides {
            NSColor(white: 1, alpha: 0.35).setStroke()
            let p = NSBezierPath(); p.lineWidth = 0.5
            for k in [1.0 / 3, 2.0 / 3] { p.move(to: at(CGPoint(x: k, y: 0))); p.line(to: at(CGPoint(x: k, y: 1))); p.move(to: at(CGPoint(x: 0, y: k))); p.line(to: at(CGPoint(x: 1, y: k))) }
            p.stroke()
            let safe = NSBezierPath(rect: stage.insetBy(dx: stage.width * 0.05, dy: stage.height * 0.05)); safe.setLineDash([4, 4], count: 2, phase: 0); safe.lineWidth = 0.75; safe.stroke()
            // 上映の画面比に切ったときの枠
            let ratio = UserDefaults.standard.double(forKey: "frameGuide")
            if ratio > 0.2 {
                let own = stage.width / stage.height, w = ratio < own ? stage.height * ratio : stage.width, h = ratio < own ? stage.height : stage.width / ratio
                let r = CGRect(x: stage.midX - w / 2, y: stage.midY - h / 2, width: w, height: h)
                let shade = NSBezierPath(rect: stage); shade.append(NSBezierPath(rect: r)); shade.windingRule = .evenOdd
                NSColor.black.withAlphaComponent(0.55).setFill(); shade.fill()
                NSColor(hex: 0xFFB224).setStroke(); let edge = NSBezierPath(rect: r); edge.lineWidth = 1; edge.stroke()
            }
        }
        guard !isBusy, !isPicking, let c = clip, let b = box(c) else { return }
        let mark = NSColor(hex: 0xFFB224), k = corners(b)
        let p = NSBezierPath(); p.move(to: k[0]); k.dropFirst().forEach { p.line(to: $0) }; p.close(); p.lineWidth = 1.5
        mark.setStroke(); p.stroke()
        let n = knob(b), stem = NSBezierPath(); stem.move(to: CGPoint(x: (k[0].x + k[1].x) / 2, y: (k[0].y + k[1].y) / 2)); stem.line(to: n); stem.lineWidth = 1; stem.stroke()
        for q in k + [n] { let r = CGRect(x: q.x - 4.5, y: q.y - 4.5, width: 9, height: 9); NSColor(hex: 0x1B1C1E).setStroke(); mark.setFill(); let o = NSBezierPath(ovalIn: r); o.fill(); o.lineWidth = 1; o.stroke() }
        NSColor(hex: 0x5FC1E8).setStroke()
        for l in lines { let g = NSBezierPath(); g.move(to: l.0); g.line(to: l.1); g.lineWidth = 1; g.stroke() }
    }

    private enum Drag { case move(CGPoint, Double, Double), scale(Double, Double), rotate(Double, Double) }
    private var drag: Drag?
    private func local(_ c: Clip) -> Int { min(max(0, editor.playhead - c.start), c.duration) }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil)
        if editor.isPickingColor { editor.pickBand(at: unit(p)); return }
        if let c = clip, let b = box(c) {
            let o = at(b.center), l = Double(local(c))
            if hypot(p.x - knob(b).x, p.y - knob(b).y) < 11 { drag = .rotate(atan2(p.y - o.y, p.x - o.x), c.value(.rotation, atLocal: l)); return }
            if corners(b).contains(where: { hypot(p.x - $0.x, p.y - $0.y) < 11 }) { drag = .scale(max(4, hypot(p.x - o.x, p.y - o.y)), c.value(.scale, atLocal: l)); return }
        }
        let u = unit(p)
        let found = editor.project.tracks.filter { $0.kind == .video && !$0.isHidden && !$0.isLocked }.reversed().compactMap { t -> Clip? in
            guard let c = t.clip(at: editor.playhead), c.isEnabled, let b = box(c), b.contains(u, canvas: stage.size) else { return nil }
            // 画面全体を覆う飾りは素通しして、下の絵や題字を選べるようにする
            if case .overlay = c.content { return nil }
            return c
        }.first
        // すでに選んでいるものの上なら、そのまま動かす
        let hit = clip.flatMap { c in box(c)?.contains(u, canvas: stage.size) == true && (c.isTitle || found?.isTitle != true) ? c : nil } ?? found
        guard let c = hit else { editor.selection = []; return }
        if editor.selection != [c.id] { editor.selection = [c.id] }
        if e.clickCount == 2, c.isTitle { editor.editText(); return }
        let l = Double(local(c)); drag = .move(p, c.value(.x, atLocal: l), c.value(.y, atLocal: l))
    }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let c = clip, let b = box(c), let drag else { return }
        let l = local(c), o = at(b.center)
        lines = []
        switch drag {
        case .move(let from, let x0, let y0):
            guard hypot(p.x - from.x, p.y - from.y) > 2 else { return }
            var x = x0 + (p.x - from.x) / stage.width, y = y0 + (p.y - from.y) / stage.height
            // 中央と端に吸い付く
            let cx = b.center.x - c.value(.x, atLocal: Double(l)), cy = b.center.y - c.value(.y, atLocal: Double(l)), near = 7.0
            if !e.modifierFlags.contains(.control) {
                for (edge, at0) in [(0.0, 0.5), (-b.size.width / 2, 0.0), (b.size.width / 2, 1.0)] where abs(cx + x + edge - at0) * stage.width < near { x = at0 - edge - cx; lines.append((at(CGPoint(x: at0, y: 0)), at(CGPoint(x: at0, y: 1)))); break }
                for (edge, at0) in [(0.0, 0.5), (-b.size.height / 2, 0.0), (b.size.height / 2, 1.0)] where abs(cy + y + edge - at0) * stage.height < near { y = at0 - edge - cy; lines.append((at(CGPoint(x: 0, y: at0)), at(CGPoint(x: 1, y: at0)))); break }
            }
            editor.change("画面上で移動") { $0.set(.x, x, atLocal: l); $0.set(.y, y, atLocal: l) }
        case .scale(let d0, let s0):
            var s = s0 * hypot(p.x - o.x, p.y - o.y) / d0; if abs(s - 1) < 0.025 { s = 1 }
            editor.change("画面上で拡大縮小") { $0.set(.scale, min(max(s, 0.05), 10), atLocal: l) }
        case .rotate(let a0, let r0):
            var r = r0 + (atan2(p.y - o.y, p.x - o.x) - a0) * 180 / .pi
            r = (r + 540).truncatingRemainder(dividingBy: 360) - 180
            if let q = [-180.0, -90, 0, 90, 180].first(where: { abs($0 - r) < 3 }) { r = q }
            editor.change("画面上で回転") { $0.set(.rotation, r, atLocal: l) }
        }
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) { drag = nil; lines = []; needsDisplay = true }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        if let part = s.draggingPasteboard.string(forType: .string).flatMap(Part.init(token:)) { editor.add(part, at: { if case .media = part { editor.playhead } else { nil } }()); return true }
        let files = (s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty { editor.importMedia(files) { [editor] in editor.addToTimeline($0, at: editor.playhead) } }
        return !files.isEmpty
    }
}
