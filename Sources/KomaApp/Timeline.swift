import AppKit
import KomaCore
import KomaRender
import SwiftUI

struct TimelineRep: NSViewRepresentable {
    let editor: Editor
    let revision: Int
    let selection: Set<UUID>
    let picked: UUID?
    let cut: Range<Int>?
    let frame: Int
    let isPlaying: Bool
    @Binding var zoom: Double

    func makeNSView(context: Context) -> TimelineNSView { let v = TimelineNSView(editor: editor); v.onZoom = { z in DispatchQueue.main.async { zoom = z } }; return v }
    func updateNSView(_ v: TimelineNSView, context: Context) {
        v.onZoom = { z in DispatchQueue.main.async { zoom = z } }
        if v.cut != cut { v.cut = cut; v.needsDisplay = true }
        v.sync(revision: revision, selection: selection, picked: picked, frame: frame, isPlaying: isPlaying, zoom: zoom)
    }
}

/// 自前で描くタイムライン。映像のクリップは、その名のとおりフィルムのコマとして並ぶ。
final class TimelineNSView: NSView {
    private let editor: Editor
    var onZoom: (Double) -> Void = { _ in }
    private var project: Project { editor.project }

    // 表示位置
    private var zoom = 4.0          // 1 フレームあたりの幅
    private var offset = CGPoint.zero
    private let headerWidth = 116.0, rulerHeight = 24.0

    private struct Row { let track: Int; let y: Double; let height: Double }
    private var rows: [Row] = []
    private var contentHeight = 0.0

    private let head = CALayer(), headCap = CAShapeLayer()
    private var revision = -1
    private var selection: Set<UUID> = []
    private var picked: UUID?
    var cut: Range<Int>?
    private var frameShown = 0
    private var requested: Set<String> = []
    private var windows: [Int: [UUID: (Int, Int)]] = [:]
    private var windowsRevision = -1

    init(editor: Editor) {
        self.editor = editor
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        head.backgroundColor = NSColor(hex: 0xFFB224).cgColor
        headCap.fillColor = NSColor(hex: 0xFFB224).cgColor
        head.addSublayer(headCap)
        registerForDraggedTypes([.string, .fileURL])
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("タイムライン")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: 座標

    private func x(_ f: Double) -> Double { headerWidth + f * zoom - offset.x }
    private func x(_ f: Int) -> Double { x(Double(f)) }
    private func frameAt(_ px: Double) -> Int { max(0, Int(((px - headerWidth + offset.x) / zoom).rounded())) }
    private func row(at y: Double) -> Row? { y < rulerHeight ? nil : rows.first { y + offset.y >= $0.y + rulerHeight && y + offset.y < $0.y + $0.height + rulerHeight } }
    private func rect(_ r: Row) -> CGRect { CGRect(x: 0, y: rulerHeight + r.y - offset.y, width: bounds.width, height: r.height) }
    private func rect(_ c: Clip, _ r: Row) -> CGRect { let b = rect(r); return CGRect(x: x(c.start), y: b.minY + 2, width: max(2, Double(c.duration) * zoom - 1), height: b.height - 4) }
    private var maxOffset: Double { max(0, Double(project.duration) * zoom + bounds.width * 0.5 - (bounds.width - headerWidth)) }

    private func layoutRows() {
        var out: [Row] = [], y = 0.0
        for t in project.tracks.indices.filter({ project.tracks[$0].kind == .video }).reversed() {
            let h = t == project.mainIndex ? 74.0 : 42.0
            out.append(Row(track: t, y: y, height: h)); y += h + 2
        }
        y += 4
        for t in project.tracks.indices.filter({ project.tracks[$0].kind == .audio }) { out.append(Row(track: t, y: y, height: 46)); y += 48 }
        rows = out; contentHeight = y + 8
        clampOffset()
    }
    private func clampOffset() {
        offset.x = min(max(0, offset.x), maxOffset)
        offset.y = min(max(0, offset.y), max(0, contentHeight - (bounds.height - rulerHeight)))
    }

    override func layout() { super.layout(); if head.superlayer == nil { layer?.addSublayer(head) }; layoutRows(); placeHead(); needsDisplay = true }

    func sync(revision: Int, selection: Set<UUID>, picked: UUID?, frame: Int, isPlaying: Bool, zoom: Double) {
        if abs(zoom - self.zoom) > 0.0001 { setZoom(zoom, around: x(frameShown), report: false) }
        if revision != self.revision { self.revision = revision; layoutRows(); needsDisplay = true }
        if selection != self.selection || picked != self.picked { self.selection = selection; self.picked = picked; needsDisplay = true }
        if frame != frameShown {
            frameShown = frame
            if isPlaying, drag == nil {
                // 画面の外へ出たら、1画面分送る
                let px = x(frame)
                if px > bounds.width - 20 { offset.x += px - headerWidth - 60; clampOffset(); needsDisplay = true }
                else if px < headerWidth { offset.x = max(0, Double(frame) * zoom - 60); clampOffset(); needsDisplay = true }
            }
        }
        placeHead()
    }

    private func placeHead() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let px = x(frameShown)
        head.frame = CGRect(x: px - 0.75, y: 6, width: 1.5, height: max(0, bounds.height - 6))
        head.isHidden = px < headerWidth - 1 || px > bounds.width
        let p = CGMutablePath(); p.addLines(between: [CGPoint(x: -5, y: 0), CGPoint(x: 6.5, y: 0), CGPoint(x: 6.5, y: 8), CGPoint(x: 0.75, y: 15), CGPoint(x: -5, y: 8)]); p.closeSubpath()
        headCap.path = p; headCap.frame = .zero
        CATransaction.commit()
    }

    private func setZoom(_ z: Double, around px: Double, report: Bool) {
        let f = (px - headerWidth + offset.x) / zoom
        zoom = min(max(z, minZoom), 40)
        offset.x = f * zoom - (px - headerWidth)
        clampOffset(); placeHead(); needsDisplay = true
        if report { onZoom(zoom) }
    }
    private var minZoom: Double { min(0.5, max(0.02, (bounds.width - headerWidth - 40) / Double(max(1, project.duration)))) }

    // MARK: 描画

    private static let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor(hex: 0xFFFFFF, alpha: 0.94)]
    private static let dim: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular), .foregroundColor: NSColor(hex: 0x8B8D94)]
    private static let headText: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor(hex: 0xC9CACE)]

    static func color(_ c: Clip, _ kind: TrackKind) -> NSColor {
        if kind == .audio { return switch c.audio.role { case .music: NSColor(hex: 0x3F7A4E); case .effect: NSColor(hex: 0x5C7A3A); case .voice: NSColor(hex: 0x2F7A6E); case .original: NSColor(hex: 0x3E6B58) } }
        return switch c.content {
        case .media: NSColor(hex: 0x3B6570)
        case .sequence: NSColor(hex: 0x3B7463)
        case .placeholder: NSColor(hex: 0x4A4C53)
        case .title: NSColor(hex: 0x6D559B)
        case .overlay: NSColor(hex: 0x9A4D69)
        case .graphic: NSColor(hex: 0x395D97)
        case .scene: NSColor(hex: 0x785099)
        case .background: NSColor(hex: 0x6B6046)
        case .adjustment: NSColor(hex: 0x8A5A2B)
        }
    }

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSColor(hex: 0x1B1C1E).setFill(); bounds.fill()
        for r in rows {
            let b = rect(r); guard b.maxY > rulerHeight, b.minY < bounds.height else { continue }
            NSColor(hex: r.track == project.mainIndex ? 0x26272A : 0x212225).setFill(); b.fill()
        }
        ctx.saveGState()
        ctx.clip(to: CGRect(x: headerWidth, y: rulerHeight, width: bounds.width - headerWidth, height: bounds.height - rulerHeight))
        let left = Double(frameAt(headerWidth)) - 1, right = Double(frameAt(bounds.width)) + 1
        for r in rows {
            let b = rect(r); guard b.maxY > rulerHeight, b.minY < bounds.height else { continue }
            let t = project.tracks[r.track]
            for c in t.clips where Double(c.end) >= left && Double(c.start) <= right { draw(c, r, t, ctx) }
            if t.isLocked { NSColor(hex: 0x000000, alpha: 0.28).setFill(); b.fill(using: .sourceOver) }
            for c in t.clips where c.transition != nil && Double(c.end) >= left && Double(c.start) <= right { drawTransition(c, r, t) }
        }
        if project.tracks.allSatisfy({ $0.clips.isEmpty }), let m = rows.first(where: { $0.track == project.mainIndex }) {
            let b = rect(m)
            ("ここに写真や動画を落とすと、順番に並びます" as NSString).draw(at: CGPoint(x: headerWidth + 16, y: b.midY - 8), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(hex: 0x8B8D94)])
        }
        drawDrag(ctx)
        ctx.restoreGState()
        drawRuler(ctx)
        drawHeaders()
        drawScroller()
    }

    private func draw(_ c: Clip, _ r: Row, _ t: Track, _ ctx: CGContext) {
        let b = rect(c, r), isOn = selection.contains(c.id), base = Self.color(c, t.kind)
        ctx.saveGState()
        if !c.isEnabled || t.isHidden || t.isMuted { ctx.setAlpha(0.42) }
        let path = CGPath(roundedRect: b, cornerWidth: min(4, b.width / 2), cornerHeight: min(4, b.height / 2), transform: nil)
        ctx.addPath(path); ctx.clip()
        base.setFill(); b.fill()
        let item = project.mediaItem(for: c)
        if t.kind == .video {
            if let item, item.kind != .audio, b.width > 6 { drawFilm(c, item, b, ctx, tall: r.height > 60) }
            if let item, item.kind == .video, item.hasAudio, !c.audio.isMuted, r.height > 60 { drawWave(c, item, CGRect(x: b.minX, y: b.maxY - 18, width: b.width, height: 12), NSColor(hex: 0x9BE3B0, alpha: 0.75), ctx, mirrored: false) }
        } else if let item {
            drawWave(c, item, b.insetBy(dx: 0, dy: 5), base.blended(withFraction: 0.62, of: .white) ?? .white, ctx, mirrored: true)
            drawVolume(c, b, ctx)
        }
        if let anchor = c.connectionOffset {
            let x = self.x(c.start+anchor)
            NSColor(hex:0xFFE089).setFill()
            CGRect(x:x-0.5,y:b.minY,width:1,height:b.height).fill()
            CGRect(x:x-3,y:b.minY,width:6,height:5).fill()
        }
        // 名前
        if b.width > 26 {
            let left = max(b.minX, headerWidth) + 6
            var name = c.name
            if let s = c.title { name = s.texts.first { !$0.isEmpty }?.replacingOccurrences(of: "\n", with: " ") ?? c.name }
            if case .placeholder(let s) = c.content { name = "空き枠 " + s }
            var notes: [String] = []
            if c.timeMap != nil { notes.append(c.changesDirection ? "時間カーブ ↶":"時間カーブ") }
            else if abs(c.speed - 1) > 0.005 { notes.append(String(format: "%g倍", (c.speed * 100).rounded() / 100)) }
            if c.isFrozen { notes.append("静止") }
            if c.isReversed { notes.append("逆再生") }
            if c.isSmooth { notes.append("なめらか") }
            if c.stabilization != nil, r.height > 60 { notes.append("手ぶれ補正") }
            if let f = Filters.preset(c.filterID), r.height > 60 { notes.append(f.label) }
            if let f = Films.stock(c.film?.stock), r.height > 60 { notes.append(f.label) }
            let label = NSMutableAttributedString(string: name, attributes: Self.small)
            if !notes.isEmpty { label.append(NSAttributedString(string: "  " + notes.joined(separator: " "), attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor(hex: 0xFFD98A)])) }
            let w = min(label.size().width + 8, b.maxX - left)
            if w > 14 {
                let y = t.kind == .video && r.height > 60 ? b.minY + 9 : (t.kind == .audio ? b.minY + 3 : b.midY - 7)
                if item != nil, t.kind == .video { NSColor(hex: 0x000000, alpha: 0.5).setFill(); NSBezierPath(roundedRect: CGRect(x: left - 3, y: y - 1, width: w, height: 15), xRadius: 3, yRadius: 3).fill() }
                label.draw(with: CGRect(x: left, y: y, width: w - 4, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
        if isOn {
            for times in c.keyTimes {
                let k = x(c.start + times), d = 3.5
                let p = NSBezierPath(); p.move(to: CGPoint(x: k, y: b.maxY - 11 - d)); p.line(to: CGPoint(x: k + d, y: b.maxY - 11)); p.line(to: CGPoint(x: k, y: b.maxY - 11 + d)); p.line(to: CGPoint(x: k - d, y: b.maxY - 11)); p.close()
                NSColor(hex: 0xFFB224).setFill(); p.fill()
            }
        }
        ctx.restoreGState()
        if isOn {
            ctx.addPath(CGPath(roundedRect: b.insetBy(dx: 1, dy: 1), cornerWidth: min(3, b.width / 3), cornerHeight: min(3, b.height / 3), transform: nil))
            ctx.setStrokeColor(NSColor(hex: 0xFFB224).cgColor); ctx.setLineWidth(2); ctx.strokePath()
        }
    }

    /// フィルムの送り穴とコマの絵
    private func drawFilm(_ c: Clip, _ m: MediaItem, _ b: CGRect, _ ctx: CGContext, tall: Bool) {
        let edge = tall ? 6.0 : 0, h = b.height - edge * 2, w = max(24, min(h * min(max(m.aspect, 0.5), 2), 130))
        let area = CGRect(x: b.minX, y: b.minY + edge, width: b.width, height: h)
        let first = max(0, Int((headerWidth - b.minX) / w)), last = Int((min(b.maxX, bounds.width) - b.minX) / w)
        if first <= last {
            for i in first...last {
                let cell = CGRect(x: b.minX + Double(i) * w, y: area.minY, width: w, height: h)
                let local = Double(i) * w / zoom
                // 素材の時刻は 1 秒単位にそろえ、拡大縮小のたびに読み直さないようにする
                let time = m.kind == .photo ? 0 : max(0, (c.sourceTime(atLocal: min(local, Double(c.duration)), fps: project.fps)).rounded())
                guard let image = Thumbnails.shared.cached(m, at: time, pixels: 160) else { request(m, time); continue }
                let iw = Double(image.width), ih = Double(image.height), k = max(cell.width / iw, cell.height / ih)
                ctx.saveGState(); ctx.clip(to: cell.intersection(area))
                ctx.translateBy(x: cell.midX, y: cell.midY); ctx.scaleBy(x: 1, y: -1); ctx.interpolationQuality = .low
                ctx.draw(image, in: CGRect(x: -iw * k / 2, y: -ih * k / 2, width: iw * k, height: ih * k)); ctx.restoreGState()
                NSColor(hex: 0x000000, alpha: 0.45).setFill(); CGRect(x: cell.maxX - 0.5, y: cell.minY, width: 1, height: h).fill(using: .sourceOver)
            }
        }
        guard tall else { return }
        NSColor(hex: 0x141517).setFill()
        CGRect(x: b.minX, y: b.minY, width: b.width, height: edge).fill(); CGRect(x: b.minX, y: b.maxY - edge, width: b.width, height: edge).fill()
        NSColor(hex: 0x53565E).setFill()
        var k = b.minX + 4 + max(0, ((headerWidth - b.minX) / 9).rounded(.down)) * 9
        while k < min(b.maxX - 3, bounds.width) { CGRect(x: k, y: b.minY + 1.5, width: 4, height: 3).fill(); CGRect(x: k, y: b.maxY - 4.5, width: 4, height: 3).fill(); k += 9 }
    }

    private func request(_ m: MediaItem, _ time: Double) {
        let k = "\(m.path)#\(time)"
        guard !requested.contains(k) else { return }
        requested.insert(k)
        Task { @MainActor [weak self] in
            let found = await Thumbnails.shared.image(m, at: time, pixels: 160)
            // 読めなかったものを何度も頼み直さない
            if found != nil { self?.requested.remove(k) }
            self?.needsDisplay = true
        }
    }

    private func drawWave(_ c: Clip, _ m: MediaItem, _ b: CGRect, _ color: NSColor, _ ctx: CGContext, mirrored: Bool) {
        let patch = c.audio.patch
        guard let w = Waveforms.shared.cached(m.path,patch:patch) else {
            let k = "wave#\(patch.stream)#\(patch.routing.rawValue)#" + m.path
            if !requested.contains(k) { requested.insert(k); Task { @MainActor [weak self] in await Waveforms.shared.load(m,patch:patch); self?.needsDisplay = true } }
            return
        }
        let lo = max(b.minX, headerWidth), hi = min(b.maxX, bounds.width)
        guard hi > lo, !w.isEmpty else { return }
        let path = CGMutablePath(), step = 1.5, gain = min(1.6, c.audio.volume * (c.audio.level ?? 1))
        var px = lo
        let slip = patch.seconds*Double(project.fps)
        while px < hi {
            let l0 = (px - b.minX) / zoom - slip, l1 = (px + step - b.minX) / zoom - slip
            let s = [c.sourceTime(atLocal: l0, fps: project.fps), c.sourceTime(atLocal: l1, fps: project.fps)].sorted()
            let i0 = Int(s[0] * Waveforms.rate), i1 = max(i0 + 1, Int(s[1] * Waveforms.rate))
            if i0 >= 0, i0 < w.count {
                let v = min(1, Double(w[i0..<min(w.count, i1)].max() ?? 0).squareRoot() * gain), h = max(1, v * b.height)
                path.addRect(CGRect(x: px, y: mirrored ? b.midY - h / 2 : b.maxY - h, width: step - 0.4, height: h))
            }
            px += step
        }
        ctx.addPath(path); ctx.setFillColor(color.cgColor); ctx.fillPath()
    }

    private func drawVolume(_ c: Clip, _ b: CGRect, _ ctx: CGContext) {
        let i = Double(c.audio.fadeIn) * zoom, o = Double(c.audio.fadeOut) * zoom
        ctx.setFillColor(NSColor(hex: 0x000000, alpha: 0.38).cgColor)
        if i > 1 { ctx.addLines(between: [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.minX + i, y: b.minY), CGPoint(x: b.minX, y: b.maxY)]); ctx.fillPath() }
        if o > 1 { ctx.addLines(between: [CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX - o, y: b.minY), CGPoint(x: b.maxX, y: b.maxY)]); ctx.fillPath() }
        if selection.contains(c.id), b.width > 30 {
            for px in [b.minX + i, b.maxX - o] { let r = CGRect(x: min(max(px, b.minX + 5), b.maxX - 5) - 4, y: b.minY + 1, width: 8, height: 8); ctx.setFillColor(NSColor.white.cgColor); ctx.fillEllipse(in: r) }
        }
    }

    private func transitionRect(_ c: Clip, _ r: Row, _ t: Track) -> CGRect? {
        // 切り替えの範囲は、編集があるまで覚えておく
        if windowsRevision != editor.revision { windows = [:]; windowsRevision = editor.revision }
        if windows[r.track] == nil { windows[r.track] = Dictionary(RenderPlan.windows(t).map { ($0.to.id, ($0.start, $0.end)) }, uniquingKeysWith: { a, _ in a }) }
        guard let w = windows[r.track]?[c.id] else { return nil }
        let b = rect(r), a = x(w.0), z = x(w.1)
        // 縮小していて並びきらないときは、細い目印だけにする
        if isTight(c), picked != c.id { return CGRect(x: (a + z) / 2 - 1.5, y: b.midY - 5, width: 3, height: 10) }
        let width = max(16, z - a), h = min(22, b.height - 14)
        return CGRect(x: (a + z) / 2 - width / 2, y: b.midY - h / 2, width: width, height: h)
    }
    private func isTight(_ c: Clip) -> Bool { Double(c.duration) * zoom < 22 }
    private func drawTransition(_ c: Clip, _ r: Row, _ t: Track) {
        guard let b = transitionRect(c, r, t) else { return }
        let isOn = picked == c.id
        if isTight(c), !isOn { NSColor(hex: 0xE8E8EA, alpha: 0.85).setFill(); NSBezierPath(roundedRect: b, xRadius: 1.5, yRadius: 1.5).fill(); return }
        let p = NSBezierPath(roundedRect: b, xRadius: 4, yRadius: 4)
        NSColor(hex: isOn ? 0xFFB224 : 0xE8E8EA, alpha: isOn ? 1 : 0.92).setFill(); p.fill()
        // 前の画と後の画が入れ替わる形
        let ink = NSColor(hex: 0x201F1C), m = b.midX, y = b.midY, d = 4.0
        let l = NSBezierPath(); l.move(to: CGPoint(x: m - d - 1.5, y: y - d)); l.line(to: CGPoint(x: m - 0.5, y: y)); l.line(to: CGPoint(x: m - d - 1.5, y: y + d)); l.close()
        l.move(to: CGPoint(x: m + d + 1.5, y: y - d)); l.line(to: CGPoint(x: m + 0.5, y: y)); l.line(to: CGPoint(x: m + d + 1.5, y: y + d)); l.close()
        ink.setFill(); l.fill()
    }

    private func drawRuler(_ ctx: CGContext) {
        NSColor(hex: 0x26272A).setFill(); CGRect(x: 0, y: 0, width: bounds.width, height: rulerHeight).fill()
        ctx.saveGState(); ctx.clip(to: CGRect(x: headerWidth, y: 0, width: bounds.width - headerWidth, height: rulerHeight))
        if let cut {
            let a = x(cut.lowerBound), b = x(cut.upperBound)
            ctx.setFillColor(NSColor(hex: 0x67D2D5, alpha: 0.19).cgColor)
            ctx.fill(CGRect(x: a, y: 0, width: max(1, b - a), height: rulerHeight))
            ctx.setFillColor(NSColor(hex: 0x67D2D5).cgColor)
            ctx.fill(CGRect(x: a, y: 0, width: max(1, b - a), height: 2))
            for v in [a, b] { ctx.fill(CGRect(x: v - 1, y: 0, width: 2, height: rulerHeight)) }
        }
        let fps = Double(project.fps)
        let steps: [Double] = [1 / fps, 2 / fps, 5 / fps, 10 / fps, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let major = steps.first { $0 * fps * zoom >= 74 } ?? 600
        let minor = steps.last { $0 < major && $0 * fps * zoom >= 9 && (major / $0).rounded() == major / $0 } ?? major
        var i = (Double(frameAt(headerWidth)) / fps / minor).rounded(.down)
        while true {
            let s = i * minor, px = x(s * fps); if px > bounds.width { break }
            let isMajor = abs((s / major).rounded() - s / major) < 0.0001
            NSColor(hex: 0x5A5C63).setFill(); CGRect(x: px, y: isMajor ? 13 : 18, width: 1, height: isMajor ? 11 : 6).fill()
            if isMajor {
                let t = major < 1 ? Timecode.string(frame: Int((s * fps).rounded()), fps: project.fps) : Timecode.short(seconds: s)
                (t as NSString).draw(at: CGPoint(x: px + 4, y: 3), withAttributes: Self.dim)
            }
            i += 1
        }
        for m in project.markers {
            let px = x(m.frame); guard px >= headerWidth - 6, px <= bounds.width + 6 else { continue }
            if m.kind == .beat { NSColor(hex: 0x7CC08A, alpha: 0.9).setFill(); CGRect(x: px - 0.75, y: rulerHeight - 5, width: 1.5, height: 5).fill() }
            else {
                let p = NSBezierPath(); p.move(to: CGPoint(x: px - 4.5, y: 9)); p.line(to: CGPoint(x: px + 4.5, y: 9)); p.line(to: CGPoint(x: px + 4.5, y: 17)); p.line(to: CGPoint(x: px, y: 22)); p.line(to: CGPoint(x: px - 4.5, y: 17)); p.close()
                NSColor(hex: m.kind == .chapter ? 0x9C84D8 : 0x5FC1E8).setFill(); p.fill()
            }
        }
        ctx.restoreGState()
        NSColor(hex: 0x1B1C1E).setFill(); CGRect(x: 0, y: rulerHeight - 1, width: bounds.width, height: 1).fill()
    }

    // 左の見出し
    private enum HeadButton: Int, CaseIterable { case eye, mute, lock }
    private func buttons(_ t: Track) -> [HeadButton] { t.kind == .video ? [.eye, .mute, .lock] : [.mute, .lock] }
    private func buttonRect(_ r: Row, _ i: Int, _ n: Int) -> CGRect { let b = rect(r); return CGRect(x: headerWidth - 6 - Double(n - i) * 20, y: b.midY - 9, width: 20, height: 18) }

    private func drawHeaders() {
        NSColor(hex: 0x26272A).setFill(); CGRect(x: 0, y: rulerHeight, width: headerWidth, height: bounds.height - rulerHeight).fill()
        NSGraphicsContext.current?.saveGraphicsState()
        CGRect(x: 0, y: rulerHeight, width: headerWidth, height: bounds.height - rulerHeight).clip()
        for r in rows {
            let t = project.tracks[r.track], b = rect(r)
            (t.name as NSString).draw(with: CGRect(x: 10, y: b.midY - 7, width: 46, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: r.track == project.mainIndex ? [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor(hex: 0xECECED)] : Self.headText)
            if t.sync != .auto {
                let label = t.sync == .fixed ? "固定":"同期"
                (label as NSString).draw(at:CGPoint(x:10,y:b.midY+5),withAttributes:[.font:NSFont.systemFont(ofSize:9),.foregroundColor:NSColor(hex:0xF4BB5E)])
            }
            let list = buttons(t)
            for (i, k) in list.enumerated() {
                let on = switch k { case .eye: !t.isHidden; case .mute: !t.isMuted; case .lock: t.isLocked }
                let symbol = switch k { case .eye: on ? "eye" : "eye.slash"; case .mute: on ? "speaker.wave.2" : "speaker.slash"; case .lock: on ? "lock.fill" : "lock.open" }
                let isOff = k == .lock ? on : !on
                let tint = isOff ? NSColor(hex: 0xFFB224) : NSColor(hex: 0x7D7F86)
                if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 10, weight: .medium).applying(.init(paletteColors: [tint]))) {
                    let q = buttonRect(r, i, list.count), s = image.size
                    image.draw(in: CGRect(x: q.midX - s.width / 2, y: q.midY - s.height / 2, width: s.width, height: s.height))
                }
            }
            NSColor(hex: 0x1B1C1E).setFill(); CGRect(x: 0, y: b.maxY, width: headerWidth, height: 2).fill()
        }
        NSGraphicsContext.current?.restoreGraphicsState()
        NSColor(hex: 0x1B1C1E).setFill(); CGRect(x: headerWidth - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    private var scrollerRect: CGRect? {
        let total = maxOffset + bounds.width - headerWidth, view = bounds.width - headerWidth
        guard maxOffset > 1, view > 0 else { return nil }
        let w = max(36, view * view / total)
        return CGRect(x: headerWidth + (view - w) * offset.x / maxOffset, y: bounds.height - 8, width: w, height: 5)
    }
    private func drawScroller() { if let r = scrollerRect { NSColor(hex: 0x6A6C73, alpha: 0.85).setFill(); NSBezierPath(roundedRect: r, xRadius: 2.5, yRadius: 2.5).fill() } }

    // MARK: 操作

    private enum Hit { case ruler, scroller, headButton(Int, HeadButton), header(Int), edge(UUID, TrimEdge), fade(UUID, TrimEdge), transition(UUID), clip(UUID), empty(Int?) }
    private func hit(_ p: CGPoint) -> Hit {
        if let s = scrollerRect, s.insetBy(dx: 0, dy: -4).contains(p) { return .scroller }
        if p.y < rulerHeight { return .ruler }
        guard let r = row(at: p.y) else { return .empty(nil) }
        let t = project.tracks[r.track]
        if p.x < headerWidth {
            let list = buttons(t)
            for (i, k) in list.enumerated() where buttonRect(r, i, list.count).contains(p) { return .headButton(r.track, k) }
            return .header(r.track)
        }
        for c in t.clips where c.transition != nil && !isTight(c) { if let q = transitionRect(c, r, t), q.contains(p) { return .transition(c.id) } }
        // 隣り合う端では、選んでいるほうを優先して掴む
        let near = t.clips.filter { rect($0, r).insetBy(dx: -5, dy: 0).contains(p) }
        for c in near.sorted(by: { selection.contains($0.id) && !selection.contains($1.id) }) {
            let b = rect(c, r), grip = min(7, b.width / 3)
            if t.kind == .audio, selection.contains(c.id), b.width > 30, p.y < b.minY + 11 {
                let i = min(max(b.minX + Double(c.audio.fadeIn) * zoom, b.minX + 5), b.maxX - 5), o = min(max(b.maxX - Double(c.audio.fadeOut) * zoom, b.minX + 5), b.maxX - 5)
                if abs(p.x - i) < 6 { return .fade(c.id, .leading) }; if abs(p.x - o) < 6 { return .fade(c.id, .trailing) }
            }
            if !t.isLocked { if abs(p.x - b.minX) < grip { return .edge(c.id, .leading) }; if abs(p.x - b.maxX) < grip { return .edge(c.id, .trailing) } }
        }
        if let c = t.clips.first(where: { rect($0, r).contains(p) }) { return .clip(c.id) }
        return .empty(r.track)
    }

    private enum Drag {
        case scrub, scroll(Double, Double)
        case move(start: CGPoint, ids: Set<UUID>, delta: Int, track: Int, moved: Bool)
        case trim(id: UUID, edge: TrimEdge, original: Project, grab: Double)
        case fade(id: UUID, edge: TrimEdge)
        case transition(id: UUID, moved: Bool)
        case band(CGPoint, CGPoint, Set<UUID>)
    }
    private var drag: Drag?
    private var snapLine: Int?
    private var clickedForSingle: UUID?

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil), flags = e.modifierFlags
        clickedForSingle = nil;linkedTrim = nil; dragOffset = offset.x
        switch hit(p) {
        case .ruler: drag = .scrub; scrub(p)
        case .scroller: drag = .scroll(p.x, offset.x)
        case .headButton(let t, let k):
            let id = project.tracks[t].id
            editor.edit(k == .eye ? "表示の切り替え" : (k == .mute ? "消音の切り替え" : "ロックの切り替え")) { p in
                guard let i = p.trackIndex(id) else { return }
                switch k { case .eye: p.tracks[i].isHidden.toggle(); case .mute: p.tracks[i].isMuted.toggle(); case .lock: p.tracks[i].isLocked.toggle() }
            }
        case .header(let t): editor.selection = Set(project.tracks[t].clips.map(\.id))
        case .transition(let id): editor.selection = []; editor.pickedTransition = id; drag = .transition(id: id, moved: false)
        case .edge(let id, let edge):
            if !selection.contains(id) { editor.selection = [id] }
            guard let c = project.clip(id) else { return }
            if flags.contains(.option) {
                let right = Set(editor.selection.compactMap { selected -> UUID? in
                    guard let l = project.locate(selected) else { return nil }
                    let lane = project.tracks[l.track].clips
                    let index = l.clip+(edge == .leading ? 0:1)
                    guard index > 0,index < lane.count,lane[index-1].end == lane[index].start else { return nil }
                    return lane[index].id
                })
                linkedTrim = (right,.roll)
            } else if flags.contains(.command) {
                linkedTrim = (editor.selection,edge == .leading ? .rippleStart:.rippleEnd)
            }
            drag = .trim(id: id, edge: edge, original: project, grab: p.x - x(edge == .leading ? c.start : c.end))
        case .fade(let id, let edge): drag = .fade(id: id, edge: edge)
        case .clip(let id):
            let ids = project.expandingGroups([id])
            if flags.contains(.command) || flags.contains(.shift) { if selection.contains(id) { editor.selection.subtract(ids) } else { editor.selection.formUnion(ids) } }
            else if !selection.contains(id) { editor.selection = ids } else { clickedForSingle = id }
            if e.clickCount == 2 { doubleClick(id, p); return }
            if let t = project.locate(id)?.track, !project.tracks[t].isLocked { drag = .move(start: p, ids: editor.selection, delta: 0, track: 0, moved: false) }
        case .empty: drag = .band(p, p, flags.contains(.command) || flags.contains(.shift) ? selection : [])
        }
    }

    private func doubleClick(_ id: UUID, _ p: CGPoint) {
        editor.playback.seek(min(max(frameAt(p.x), project.clip(id)?.start ?? 0), (project.clip(id)?.end ?? 1) - 1))
        if project.clip(id)?.isPlaceholder == true { editor.pickFiles { urls in self.editor.importMedia(urls) { self.editor.fill(from: id, with: $0) } } }
    }

    private func scrub(_ p: CGPoint) { editor.playback.pause(); editor.playback.seek(min(frameAt(p.x), max(0, project.duration))) }
    private var snapDistance: Int { editor.isSnapping && !NSEvent.modifierFlags.contains(.control) ? Int((8 / zoom).rounded()) : 0 }
    private func snapped(_ f: Int, excluding ids: Set<UUID>) -> Int {
        guard snapDistance > 0, let s = Snapping.offset([f], to: project.snapPoints(excluding: ids, playhead: frameShown), within: snapDistance) else { snapLine = nil; return f }
        snapLine = s.point; return f + s.delta
    }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        autoscroll(p)
        switch drag {
        case .scrub: scrub(p)
        case .scroll(let x0, let o0):
            let view = bounds.width - headerWidth, w = scrollerRect?.width ?? 1
            offset.x = o0 + (p.x - x0) * maxOffset / max(1, view - w); clampOffset(); placeHead(); needsDisplay = true
        case .move(let start, let ids, _, _, let moved):
            guard moved || hypot(p.x - start.x, p.y - start.y) > 4 else { return }
            var delta = Int(((p.x - start.x + (offset.x - dragOffset)) / zoom).rounded())
            let clips = ids.compactMap { project.clip($0) }
            if let first = clips.map(\.start).min() { delta = max(delta, -first) }
            snapLine = nil
            if snapDistance > 0, let s = Snapping.offset(clips.flatMap { [$0.start + delta, $0.end + delta] }, to: project.snapPoints(excluding: ids, playhead: frameShown), within: snapDistance) { delta += s.delta; snapLine = s.point }
            var track = 0
            if let a = row(at: min(max(start.y, rulerHeight), bounds.height)), let b = row(at: p.y), project.tracks[a.track].kind == project.tracks[b.track].kind {
                track = project.tracks[a.track].kind == .video ? b.track - a.track : a.track - b.track
            } else if p.y < rulerHeight, let a = row(at: start.y), project.tracks[a.track].kind == .video { track = (rows.first?.track ?? 0) - a.track }
            drag = .move(start: start, ids: ids, delta: delta, track: track, moved: true); needsDisplay = true
        case .trim(let id, let edge, let original, let grab):
            guard let c = original.clip(id) else { return }
            var to = Int(((p.x - grab - headerWidth + offset.x) / zoom).rounded())
            to = snapped(to, excluding: [id])
            if let linkedTrim {
                let n = to-(edge == .leading ? c.start:c.end)
                let picked = TrimBatch(linkedTrim.ids,method:linkedTrim.method,frames:n).clamped(to:original)
                preview = picked.project
                trimNote = (picked.amount,picked.project.clip(id)?.duration ?? 1)
                needsDisplay = true;return
            }
            // 磁石が効くメインでは左端を動かすと全体が詰まるので、見た目の位置ではなく長さで決める
            let limits = original.trimLimits(id, edge: edge); to = min(max(to, limits.lowerBound), limits.upperBound)
            var next = original; next.trim(id, edge: edge, to: to)
            preview = next; trimNote = (edge == .leading ? c.start - to : to - c.end, next.clip(id)?.duration ?? 1)
            needsDisplay = true
        case .fade(let id, let edge):
            guard let c = project.clip(id) else { return }
            let f = edge == .leading ? frameAt(p.x) - c.start : c.end - frameAt(p.x)
            editor.edit("フェード", merging: true) { $0.update(id) { if edge == .leading { $0.audio.fadeIn = min(max(0, f), $0.duration - $0.audio.fadeOut) } else { $0.audio.fadeOut = min(max(0, f), $0.duration - $0.audio.fadeIn) } } }
        case .transition(let id, _):
            guard let c = project.clip(id) else { return }
            let d = max(2, min(Int((abs(p.x - x(c.start)) * 2 / zoom).rounded()), project.fps * 5))
            if abs(p.x - x(c.start)) > 6 || { if case .transition(_, true) = drag { true } else { false } }() { drag = .transition(id: id, moved: true); editor.edit("切り替えの長さ", merging: true) { $0.update(id) { $0.transition?.duration = d } } }
        case .band(let a, _, let base):
            drag = .band(a, p, base)
            let area = CGRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(a.x - p.x), height: abs(a.y - p.y))
            var found = base
            if area.width > 3 || area.height > 3 { for r in rows where !project.tracks[r.track].isLocked { for c in project.tracks[r.track].clips where rect(c, r).intersects(area) { found.insert(c.id) } } }
            editor.selection = found; needsDisplay = true
        case nil: break
        }
    }

    private var preview: Project?
    private var linkedTrim:(ids:Set<UUID>,method:TrimMethod)?
    private var trimNote: (Int, Int)?
    private var dragOffset: Double = 0
    private func autoscroll(_ p: CGPoint) {
        guard drag != nil else { return }
        if case .scroll = drag { return }
        let before = offset.x
        if p.x > bounds.width - 24 { offset.x += 14 } else if p.x < headerWidth + 16, p.x > headerWidth - 40 { offset.x -= 14 }
        clampOffset(); if offset.x != before { placeHead(); needsDisplay = true }
    }

    override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let done = drag; drag = nil; snapLine = nil
        switch done {
        case .move(_, let ids, let delta, let track, let moved):
            if moved, delta != 0 || track != 0 {
                if e.modifierFlags.contains(.option) {
                    var made: Set<UUID> = []
                    editor.edit("複製して配置") { p in
                        let items = ids.compactMap { id in p.locate(id).map { ClipboardItem(clip: p.tracks[$0.track].clips[$0.clip], track: $0.track) } }
                        guard let from = items.map(\.clip.start).min() else { return }
                        made = p.paste(items, at: from + delta, origin: from)
                    }
                    editor.selection = made
                } else { editor.edit("移動") { $0.move(ids, by: delta, trackDelta: track) } }
            } else if !moved, let id = clickedForSingle { editor.selection = project.expandingGroups([id]) }
        case .trim: if let next = preview { preview = nil; editor.edit(linkedTrim?.method.rawValue ?? "長さの変更") { $0 = next } }
        case .band(let a, _, let base): if hypot(p.x - a.x, p.y - a.y) < 3 { if base.isEmpty { editor.selection = []; editor.pickedTransition = nil }; if p.x > headerWidth { editor.playback.seek(min(frameAt(p.x), project.duration)) } }
        default: break
        }
        preview = nil; trimNote = nil; needsDisplay = true
    }

    private func drawDrag(_ ctx: CGContext) {
        let mark = NSColor(hex: 0xFFB224)
        switch drag {
        case .move(_, let ids, let delta, let track, true):
            // メインの中の移動は並べ替えになるので、差し込む位置を線で示す
            var next = project
            let copy = NSEvent.modifierFlags.contains(.option)
            if !copy { next.move(ids, by: delta, trackDelta: track) }
            for id in ids {
                guard let from = project.clip(id), let l = (copy ? project : next).locate(id), let r = rows.first(where: { row in l.track < next.tracks.count && project.tracks[row.track].id == next.tracks[l.track].id }) ?? rows.first else { continue }
                var c = (copy ? project : next).tracks[l.track].clips[l.clip]; if copy { c.start = from.start + delta }
                let b = rect(c, r)
                mark.withAlphaComponent(0.28).setFill(); NSBezierPath(roundedRect: b, xRadius: 4, yRadius: 4).fill()
                mark.setStroke(); let q = NSBezierPath(roundedRect: b.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4); q.lineWidth = 1.5; q.stroke()
            }
        case .trim(let id, _, _, _):
            guard let next = preview, let l = next.locate(id), let r = rows.first(where: { $0.track == l.track }) else { break }
            let c = next.tracks[l.track].clips[l.clip], b = rect(c, r)
            mark.withAlphaComponent(0.22).setFill(); b.fill(using: .sourceOver)
            mark.setStroke(); let q = NSBezierPath(roundedRect: b.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4); q.lineWidth = 2; q.stroke()
            if let n = trimNote {
                let s = String(format: "%.2f秒（%@%.2f）", project.seconds(n.1), n.0 >= 0 ? "+" : "−", abs(project.seconds(n.0))) as NSString
                let size = s.size(withAttributes: Self.small), at = CGPoint(x: min(max(b.midX - size.width / 2, headerWidth + 8), bounds.width - size.width - 12), y: max(rulerHeight + 4, b.minY - 18))
                NSColor(hex: 0x000000, alpha: 0.8).setFill(); NSBezierPath(roundedRect: CGRect(x: at.x - 6, y: at.y - 2, width: size.width + 12, height: 18), xRadius: 4, yRadius: 4).fill(); s.draw(at: at, withAttributes: Self.small)
            }
        case .band(let a, let b, _):
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            NSColor(hex: 0xFFFFFF, alpha: 0.10).setFill(); r.fill(using: .sourceOver); NSColor(hex: 0xFFFFFF, alpha: 0.5).setStroke(); NSBezierPath(rect: r).stroke()
        default: break
        }
        if let s = snapLine { NSColor(hex: 0x5FC1E8).setFill(); CGRect(x: x(s) - 0.5, y: rulerHeight, width: 1, height: bounds.height).fill() }
        if let d = dropSpot {
            if let id = d.onto, let l = project.locate(id), let r = rows.first(where: { $0.track == l.track }) {
                mark.withAlphaComponent(0.35).setFill(); rect(project.tracks[l.track].clips[l.clip], r).fill(using: .sourceOver)
            } else {
                let r = d.track.flatMap { t in rows.first { $0.track == t } }
                mark.setFill(); CGRect(x: x(d.frame) - 1, y: r.map { rect($0).minY } ?? rulerHeight, width: 2.5, height: r.map(\.height) ?? bounds.height).fill()
            }
        }
    }

    // MARK: 拡大縮小・スクロール

    override func scrollWheel(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.option) { setZoom(zoom * exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.008 : 0.12)), around: max(headerWidth, p.x), report: true); return }
        var dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        if !e.hasPreciseScrollingDeltas { dx *= 12; dy *= 12 }
        // 縦に収まっているときは、普通のホイールでも横へ動く
        if e.modifierFlags.contains(.shift) || (contentHeight <= bounds.height - rulerHeight && abs(dx) < abs(dy)) { dx = abs(dx) > abs(dy) ? dx : dy; dy = 0 }
        offset.x -= dx; offset.y -= dy
        clampOffset(); placeHead(); needsDisplay = true
    }
    override func magnify(with e: NSEvent) { setZoom(zoom * (1 + e.magnification), around: max(headerWidth, convert(e.locationInWindow, from: nil).x), report: true) }
    /// 全体が収まる拡大率
    static func fit(_ duration: Int, width: Double) -> Double { max(0.02, (width - 116 - 60) / Double(max(30, duration))) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        switch hit(p) { case .edge, .transition: NSCursor.resizeLeftRight.set(); case .fade: NSCursor.pointingHand.set(); default: NSCursor.arrow.set() }
        toolTip = { if case .transition(let id) = hit(p) { return project.clip(id)?.transition.flatMap { Catalog.transition($0.type)?.label } }; return nil }()
    }

    // MARK: 右クリック

    override func menu(for e: NSEvent) -> NSMenu? {
        let p = convert(e.locationInWindow, from: nil), menu = NSMenu()
        func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) { let i = ActionItem(title, action); i.isEnabled = enabled; menu.addItem(i) }
        menu.autoenablesItems = false
        switch hit(p) {
        case .transition(let id):
            editor.selection = []; editor.pickedTransition = id
            add("すべての切れ目に同じものを入れる") { [editor] in if let t = editor.project.clip(id)?.transition { editor.edit("切り替えをまとめて") { $0.applyTransitions([t.type], seconds: $0.seconds(t.duration)) } } }
            add("切り替えを消す") { [editor] in editor.deleteSelection() }
        case .clip(let id), .edge(let id, _), .fade(let id, _):
            if !selection.contains(id) { editor.selection = project.expandingGroups([id]) }
            let c = project.clip(id), m = c.flatMap { project.mediaItem(for: $0) }
            add("再生位置で分割") { [editor] in editor.split() }
            if m?.kind == .video, c?.isFrozen == false { add("再生位置のコマで止める") { [editor] in editor.freeze() } }
            add("複製") { [editor] in editor.duplicate() }
            add("コピー") { [editor] in editor.copy() }
            add("複数点トリム…") { [editor] in editor.tools(.trim) }
            add("属性を選んで貼り付け…") { [editor] in editor.tools(.attributes) }
            if let l = project.locate(id),l.track != project.mainIndex,!project.tracks[l.track].isLocked,let c {
                let frame = frameAt(p.x).clamped(to:c.start...(c.end-1))
                add("この位置を主映像に接続",enabled:project.mainTrack?.clip(at:frame) != nil && project.tracks[l.track].sync != .fixed) { [editor] in
                    do { try editor.apply("主映像との接続") { try $0.connect(id,at:frame) } }
                    catch { editor.toast = error.localizedDescription }
                }
                add(c.attachment == .fixed ? "時刻固定を解除":"このクリップの時刻を固定") { [editor] in
                    editor.edit("クリップの追従") { $0.update(id) { $0.attachment = c.attachment == .fixed ? nil:.fixed } }
                }
                if c.connectionOffset != nil {
                    add("接続位置を自動に戻す") { [editor] in editor.edit("接続を自動に戻す") { $0.update(id) { $0.attachment = nil } } }
                }
            }
            add("見た目を貼り付け", enabled: editor.canPasteStyle) { [editor] in editor.pasteStyle() }
            menu.addItem(.separator())
            if c?.mediaID != nil || c?.isPlaceholder == true { add("素材を差し替える…") { [editor] in editor.pickFiles { urls in editor.importMedia(urls) { editor.fill(from: id, with: $0) } } } }
            if m != nil, m?.kind != .audio {
                let others = selection.subtracting([id])
                add(others.isEmpty ? "メイン全体をこの色に寄せる" : "選んだほかのクリップをこの色に合わせる") { [editor] in editor.matchColors(others, to: id) }
            }
            if m?.kind == .video, m?.hasAudio == true {
                add("音を切り離す") { [editor] in editor.detachAudio() }
            }
            if m?.hasAudio == true {
                add("無音を詰める") { [editor] in editor.cutSilence() }
                add("話し声を字幕にする") { [editor] in editor.transcribe() }
                add("拍をマーカーにする", enabled: m?.beatMap != nil) { [editor] in editor.edit("拍のマーカー") { $0.setBeatMarkers(from: id) } }
            }
            menu.addItem(.separator())
            if selection.count > 1 { add("グループにする") { [editor] in editor.group(true) } }
            if c?.groupID != nil { add("グループを解く") { [editor] in editor.group(false) } }
            add(c?.isEnabled == false ? "使う" : "一時的に使わない") { [editor] in let v = c?.isEnabled == false; editor.change("有効の切り替え", merging: false) { $0.isEnabled = v } }
            menu.addItem(.separator())
            add("削除") { [editor] in editor.deleteSelection() }
            add("削除して後ろを詰める") { [editor] in editor.deleteSelection(ripple: true) }
        case .empty(let t):
            let f = frameAt(p.x)
            add("ここに貼り付け", enabled: editor.canPaste) { [editor] in editor.playback.seek(f); editor.paste() }
            if let t { add("すき間を詰める") { [editor] in editor.edit("すき間を詰める") { $0.closeGap(track: t, at: f) } } }
            menu.addItem(.separator())
            add("映像トラックを増やす") { [editor] in editor.edit("トラックの追加") { $0.addTrack(.video) } }
            add("音声トラックを増やす") { [editor] in editor.edit("トラックの追加") { $0.addTrack(.audio) } }
        case .header(let t), .headButton(let t, _):
            let id = project.tracks[t].id
            add("映像トラックを増やす") { [editor] in editor.edit("トラックの追加") { $0.addTrack(.video) } }
            add("音声トラックを増やす") { [editor] in editor.edit("トラックの追加") { $0.addTrack(.audio) } }
            if t != project.mainIndex {
                for behavior in TrackSync.allCases {
                    let checked = project.tracks[t].sync == behavior ? "✓ ":""
                    add(checked+"同期設定・"+behavior.rawValue) { [editor] in
                        editor.edit("トラックの同期") { p in if let i = p.trackIndex(id) { p.tracks[i].sync = behavior } }
                    }
                }
            }
            add("このトラックを消す", enabled: t != project.mainIndex) { [editor] in editor.edit("トラックの削除") { $0.removeTrack(id) } }
        case .ruler:
            add("ここにマーカー") { [editor] in editor.playback.seek(self.frameAt(p.x)); editor.toggleMarker() }
            add("マーカーをすべて消す", enabled: !project.markers.isEmpty) { [editor] in editor.edit("マーカーの削除") { $0.markers = [] } }
        case .scroller: return nil
        }
        return menu
    }
    private final class ActionItem: NSMenuItem {
        private let run: () -> Void
        init(_ title: String, _ run: @escaping () -> Void) { self.run = run; super.init(title: title, action: #selector(fire), keyEquivalent: ""); target = self }
        required init(coder: NSCoder) { fatalError() }
        @objc private func fire() { run() }
    }

    // MARK: 棚や Finder からのドロップ

    private struct Spot { var frame: Int; var track: Int?; var onto: UUID? }
    private var dropSpot: Spot?
    private func part(_ s: NSDraggingInfo) -> Part? { s.draggingPasteboard.string(forType: .string).flatMap(Part.init(token:)) }
    private func urls(_ s: NSDraggingInfo) -> [URL] { (s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? [] }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        let p = convert(s.draggingLocation, from: nil), part = part(s)
        guard part != nil || !urls(s).isEmpty else { return [] }
        var spot = Spot(frame: snapped(frameAt(p.x), excluding: []), track: row(at: p.y)?.track)
        snapLine = nil
        let under = spot.track.flatMap { project.tracks[$0].clip(at: frameAt(p.x)) }
        switch part {
        case .filter, .effect: spot.onto = under?.id
        case .transition:
            let t = spot.track.flatMap { project.tracks[$0].kind == .video ? $0 : nil } ?? project.mainIndex ?? 0
            spot.track = t
            if let c = project.tracks[t].clips.dropFirst().min(by: { abs(x($0.start) - p.x) < abs(x($1.start) - p.x) }) { spot.frame = c.start }
        case .media, nil:
            if under?.isPlaceholder == true { spot.onto = under?.id }
            else if let t = spot.track, t == project.mainIndex, project.isMagnetic {
                // メインでは、いちばん近い切れ目に差し込まれる
                let cuts = [0] + project.tracks[t].clips.map(\.end); spot.frame = cuts.min { abs(x($0) - p.x) < abs(x($1) - p.x) } ?? 0
            }
        default: break
        }
        dropSpot = spot; needsDisplay = true
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropSpot = nil; needsDisplay = true }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard let spot = dropSpot else { return false }
        let part = part(s), files = urls(s); dropSpot = nil; needsDisplay = true
        if let part {
            if let id = spot.onto, case .media(let ids) = part { editor.fill(from: id, with: ids.compactMap { project.media($0) }) } else { editor.add(part, at: spot.frame, track: spot.track) }
        } else if !files.isEmpty {
            editor.importMedia(files) { [editor] items in if let id = spot.onto { editor.fill(from: id, with: items) } else { editor.addToTimeline(items, at: spot.frame, track: spot.track) } }
        }
        window?.makeFirstResponder(self)
        return true
    }
}

extension Editor {
    /// 枠に素材を入れる。複数あるときは、続く空き枠へ順番に流し込む。
    func fill(from id: UUID, with items: [MediaItem]) {
        let visual = items.filter { $0.kind != .audio }
        guard let first = project.clip(id), !visual.isEmpty else { return }
        let slots = [first] + project.tracks.filter { $0.kind == .video }.flatMap(\.clips).filter { $0.id != id && $0.isPlaceholder && $0.start >= first.start }.sorted { $0.start < $1.start }
        edit("素材を入れる") { p in for (c, m) in zip(slots, visual) { p.replaceMedia(c.id, with: m) } }
        selection = [id]
    }
}
