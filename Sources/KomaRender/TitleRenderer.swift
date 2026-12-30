import CoreGraphics
import CoreImage
import CoreText
import Foundation
import KomaCore

/// 題字を描く。文字を輪郭（パス）にして、1文字ずつ動かせるようにしている。
final class TitleRenderer: @unchecked Sendable {
    static let shared = TitleRenderer()

    // MARK: 文字組み

    struct Glyph {
        var path: CGPath?
        /// 絵文字など、輪郭を持たない文字
        var emoji: (font: CTFont, glyph: CGGlyph)?
        var origin: CGPoint
        var center: CGPoint
        var angle: CGFloat = 0
        var index: Int
        var line: Int
        var source:SourceGlyph?
    }

    final class Layout {
        var glyphs: [Glyph] = []
        var bounds = CGRect.zero
        var lineRects: [CGRect] = []
        var size: CGFloat = 0
        var count = 1
        var spelling:Spelling?
    }

    private struct LayoutKey: Hashable { let text: String, font: String, size: Double, tracking: Double, spacing: Double, limit: Double, vertical: Bool, align: TitleElement.Align, rich:Bool, spans:[TypeSpan]? }
    private let lock = NSLock()
    private var layouts: [LayoutKey: Layout] = [:]
    private var fonts: [String: CTFont] = [:]
    private final class Box { let image: CIImage; init(_ i: CIImage) { image = i } }
    private let still = NSCache<NSString, Box>()

    init() { still.totalCostLimit = 260_000_000 }

    private func font(_ name: String, _ size: CGFloat) -> CTFont {
        let key = "\(name)@\(size)"
        if let f = fonts[key] { return f }
        // 欧文書体に無い文字は、似た雰囲気の和文書体で補う
        let fallback = CTFontDescriptorCreateWithNameAndSize(FontCatalog.companion(name) as CFString, size)
        let d = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: name, kCTFontCascadeListAttribute: [fallback]] as CFDictionary)
        let f = CTFontCreateWithFontDescriptor(d, size, nil)
        if fonts.count > 400 { fonts.removeAll() }
        fonts[key] = f
        return f
    }

    func layout(_ text: String, _ e: TitleElement, size: Double, limit: Double, extraTracking: Double = 0) -> Layout {
        lock.lock(); defer { lock.unlock() }
        let key = LayoutKey(text: text, font: e.font, size: size, tracking: e.tracking + extraTracking, spacing: e.lineSpacing, limit: limit, vertical: e.isVertical, align: e.align,rich:e.letterEffects != nil,spans:e.typography)
        if let l = layouts[key] { return l }
        var body = text, scale = 1.0
        var result = compose(body, e, size, key.tracking)
        for _ in 0..<3 {
            let extent = e.isVertical ? result.bounds.height : result.bounds.width
            guard extent > limit, extent > 0 else { break }
            let ratio = limit / extent
            // 少しのはみ出しは縮め、大きくはみ出すときは改行する
            let longest = body.split(separator: "\n").map(\.count).max() ?? 0
            if ratio < 0.72, longest > 6, !e.isVertical, !body.contains("\n") || longest > 14 {
                body = body.split(separator: "\n", omittingEmptySubsequences: false).map { $0.count > 6 ? SubRip.wrap(String($0), limit: 6) : String($0) }.joined(separator: "\n")
            } else { scale *= ratio * 0.995 }
            result = compose(body, e, size * scale, key.tracking)
        }
        if layouts.count > 600 { layouts.removeAll() }
        layouts[key] = result
        return result
    }

    private func compose(_ text: String, _ e: TitleElement, _ size: Double, _ tracking: Double) -> Layout {
        let out = Layout()
        out.size = size
        let f = font(e.font, size)
        let lines = text.components(separatedBy: "\n")
        let pitch = size * (1 + e.lineSpacing)
        var index = 0
        if e.letterEffects != nil || e.typography != nil { out.spelling = Spelling(lines:lines,spans:e.typeSpans) }
        if e.isVertical { verticalLines(lines, f, e, size, tracking, pitch, into: out); return out }

        var widths: [CGFloat] = []
        var rows: [[Glyph]] = []
        for (row, line) in lines.enumerated() {
            let attributed = NSMutableAttributedString(string: line, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): f,
                NSAttributedString.Key(kCTKernAttributeName as String): tracking * size,
            ])
            if let spans = e.typography,let table = out.spelling?.addresses[row] {
                var i = 0
                while i < table.count {
                    let start = i,span = table[i].span
                    i += 1
                    while i < table.count,table[i].span == span { i += 1 }
                    if let span,spans.indices.contains(span) {
                        let s = spans[span]
                        let face = font(s.font.isEmpty ? e.font:s.font,size*s.size)
                        attributed.addAttribute(NSAttributedString.Key(kCTFontAttributeName as String),value:face,range:NSRange(location:start,length:i-start))
                    }
                }
            }
            let ct = CTLineCreateWithAttributedString(attributed)
            let width = max(0, CTLineGetTypographicBounds(ct, nil, nil, nil) - tracking * size)
            widths.append(width)
            var list: [Glyph] = []
            for run in CTLineGetGlyphRuns(ct) as! [CTRun] {
                let n = CTRunGetGlyphCount(run)
                var ids = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n), adv = [CGSize](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRange(), &ids); CTRunGetPositions(run, CFRange(), &at); CTRunGetAdvances(run, CFRange(), &adv)
                let rf = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] as! CTFont
                let isColor = CTFontGetSymbolicTraits(rf).contains(.traitColorGlyphs)
                var offsets = [CFIndex]()
                if out.spelling != nil {
                    offsets = [CFIndex](repeating:0,count:n)
                    CTRunGetStringIndices(run,CFRange(),&offsets)
                }
                for k in 0..<n {
                    let path = isColor ? nil : CTFontCreatePathForGlyph(rf, ids[k], nil)
                    if path == nil, !isColor { index += 1; continue }  // 空白
                    let w = adv[k].width - tracking * size
                    let address = out.spelling?.at(row,offsets[k])
                    let span = address?.span.flatMap { e.typography?[$0] }
                    let shift = (span?.baseline ?? 0)*size
                    var origin = at[k];origin.y += shift
                    let middle = CGPoint(x:at[k].x+w/2,y:(span == nil ? size : CTFontGetSize(rf))*0.36+shift)
                    list.append(Glyph(path:path,emoji:isColor ? (rf,ids[k]):nil,origin:origin,
                                      center:middle,index:index,line:row,source:address.map { SourceGlyph(address:$0,font:rf,glyph:ids[k]) }))
                    index += 1
                }
            }
            rows.append(list)
        }
        let maxWidth = widths.max() ?? 0
        let total = pitch * CGFloat(max(0, lines.count - 1))
        for (row, list) in rows.enumerated() {
            let x: CGFloat = switch e.align { case .left: 0; case .center: -widths[row] / 2; case .right: -widths[row] }
            // 文字の見た目の中心が原点に来るように置く
            let baseline = total / 2 - CGFloat(row) * pitch - size * 0.36
            for g in list {
                var g = g
                g.origin.x += x; g.origin.y += baseline; g.center.x += x; g.center.y += baseline
                out.glyphs.append(g)
            }
            out.lineRects.append(CGRect(x: x, y: baseline - size * 0.16, width: widths[row], height: size * 1.06))
        }
        let left: CGFloat = switch e.align { case .left: 0; case .center: -maxWidth / 2; case .right: -maxWidth }
        out.bounds = CGRect(x: left, y: -total / 2 - size / 2, width: maxWidth, height: total + size)
        out.count = max(1, index)
        return out
    }

    /// 縦書き。長音や括弧は回し、句読点と小書きのかなは右上へ寄せる。
    private func verticalLines(_ lines: [String], _ f: CTFont, _ e: TitleElement, _ size: Double, _ tracking: Double, _ pitch: Double, into out: Layout) {
        let turned: Set<Character> = ["ー", "〜", "～", "—", "―", "…", "-", "「", "」", "『", "』", "（", "）", "(", ")", "［", "］", "：", "="]
        let corner: Set<Character> = ["、", "。", "，", "．"]
        let small: Set<Character> = Set("ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ")
        let step = size * (1 + tracking)
        let height = Double(lines.map(\.count).max() ?? 0) * step - size * tracking
        let total = pitch * Double(max(0, lines.count - 1))
        var index = 0
        for (column, line) in lines.enumerated() {
            let cx = total / 2 - Double(column) * pitch
            var utf16 = 0
            for (row, ch) in line.enumerated() {
                let address = out.spelling?.at(column,utf16)
                utf16 += String(ch).utf16.count
                let span = address?.span.flatMap { e.typography?[$0] }
                let face = span.map { font($0.font.isEmpty ? e.font:$0.font,size*$0.size) } ?? f
                let cy = height / 2 - size / 2 - Double(row) * step
                let ct = CTLineCreateWithAttributedString(NSAttributedString(string: String(ch), attributes: [NSAttributedString.Key(kCTFontAttributeName as String): face]))
                for run in CTLineGetGlyphRuns(ct) as! [CTRun] {
                    var id: CGGlyph = 0
                    guard CTRunGetGlyphCount(run) > 0 else { continue }
                    CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &id)
                    let rf = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] as! CTFont
                    let isColor = CTFontGetSymbolicTraits(rf).contains(.traitColorGlyphs)
                    guard let path = CTFontCreatePathForGlyph(rf, id, nil) ?? (isColor ? CGPath(rect: .zero, transform: nil) : nil) else { continue }
                    let w = CTLineGetTypographicBounds(ct, nil, nil, nil)
                    var ox = cx - w / 2, oy = cy - size * (span?.size ?? 1) * 0.38 + (span?.baseline ?? 0)*size
                    if corner.contains(ch) { ox += size * 0.55; oy += size * 0.55 }
                    if small.contains(ch) { ox += size * 0.1; oy += size * 0.1 }
                    out.glyphs.append(Glyph(path: isColor ? nil : path, emoji: isColor ? (rf, id) : nil, origin: CGPoint(x: ox, y: oy), center: CGPoint(x: cx, y: cy),
                                            angle: turned.contains(ch) ? -.pi / 2 : 0, index:index,line:column,source:address.map { SourceGlyph(address:$0,font:rf,glyph:id) }))
                }
                index += 1
            }
            out.lineRects.append(CGRect(x: cx - size / 2, y: -height / 2, width: size, height: height))
        }
        out.bounds = CGRect(x: -total / 2 - size / 2, y: -height / 2, width: total + size, height: height)
        out.count = max(1, index)
    }

    // MARK: 描画

    /// placement はクリップ側の位置・拡大・回転（文字をぼけさせないため、描く時点で反映する）
    func image(_ spec: TitleSpec, size: CGSize, time: Double, duration: Double, placement: Transform2D = Transform2D(), letters:TextOnPath? = nil,clock:LetterClock? = nil) -> CIImage? {
        let unit = min(size.width, size.height)
        let states = spec.elements.map { state($0, time: time, duration: duration) }
        let isStill = letters == nil && !spec.isRoll && states.allSatisfy(\.isRest) && !spec.elements.contains { $0.letterEffects != nil || $0.countTo != nil && time - $0.delay < $0.countDuration }
        let key = "\(spec.hashValue)|\(Int(size.width))x\(Int(size.height))|\(placement.hashValue)" as NSString
        if isStill, let hit = still.object(forKey: key) { return hit.image }

        var layers: [CIImage] = []
        var pending: [(CGContext) -> Void] = []
        func flush(blur: Double = 0) {
            guard !pending.isEmpty else { return }
            let jobs = pending
            pending = []
            guard var image = PixelBuffers.draw(Int(size.width), Int(size.height), { ctx in
                ctx.setAllowsAntialiasing(true)
                ctx.translateBy(x: size.width * (0.5 + placement.x), y: size.height * (0.5 - placement.y))
                ctx.rotate(by: -placement.rotation * .pi / 180)
                ctx.scaleBy(x: placement.scale, y: placement.scale)
                ctx.translateBy(x: size.width * (spec.anchorX - 0.5), y: size.height * (0.5 - spec.anchorY))
                for job in jobs { ctx.saveGState(); job(ctx); ctx.restoreGState() }
            }) else { return }
            if blur > 0.0005 { image = image.applyingGaussianBlur(sigma: blur * unit).cropped(to: CGRect(origin: .zero, size: size)) }
            layers.append(image)
        }

        var roll = 0.0
        if spec.isRoll { roll = rollOffset(spec, size: size, unit: unit, time: time, duration: duration) }
        for (e, s) in zip(spec.elements, states) where s.alpha > 0.001 {
            if s.blur > 0.0005 { flush() }
            pending.append { [self] ctx in draw(e, s, ctx, unit: unit, canvas: size, time: time, duration: duration, roll: roll, scale: placement.scale, letters:letters,clock:clock ?? LetterClock(time:time,duration:duration)) }
            if s.blur > 0.0005 { flush(blur: s.blur * placement.scale) }
        }
        flush()
        guard var out = layers.first else { return nil }
        for l in layers.dropFirst() { out = l.composited(over: out) }
        if isStill { still.setObject(Box(out), forKey: key, cost: Int(size.width * size.height * 4) * layers.count) }
        return out
    }

    private static let perCharacter: Set<String> = ["typewriter", "charFade", "charRise", "charDrop", "charPop", "charSpin", "charScatter", "charMask", "tracking"]

    private func state(_ e: TitleElement, time: Double, duration: Double) -> AnimState {
        var s = AnimState()
        s.alpha = 1
        let t = time - e.delay
        if let a = e.animIn {
            if t < 0 { s.alpha = 0; return s }
            let p = t / max(0.01, a.duration)
            if Self.perCharacter.contains(a.type) {
                // 個々の文字の動きは描くときに決める。ここでは静止していないことだけ伝える。
                if p < 1 { s.tracking = 1 }
            } else { s = s.combined(AnimationMath.enter(a.type, p)) }
        }
        if let a = e.animOut {
            let d = max(0.01, a.duration)
            let p = (time - (duration - d)) / d
            s = s.combined(AnimationMath.exit(Self.perCharacter.contains(a.type) ? "fade" : a.type, p))
        }
        if let a = e.animLoop {
            s = s.combined(a.type == "wave" ? AnimState() : AnimationMath.loop(a.type, time, amount: a.duration))
            if a.type == "wave" { s.tracking = 1 }
        }
        return s
    }

    /// 1文字ごとの状態。x は文字送り方向の広がりにも使う。
    private func glyphState(_ e: TitleElement, _ g: Glyph, count: Int, time: Double) -> AnimState {
        var s = AnimState()
        if let a = e.animIn, Self.perCharacter.contains(a.type) {
            let p = (time - e.delay) / max(0.01, a.duration)
            if p < 1 {
                let order = count > 1 ? Double(g.index) / Double(count - 1) : 0
                let own = 0.5
                let x = ((p - order * (1 - own)) / own).clamped(to: 0...1), out = 1 - Easing.easeOut(x)
                switch a.type {
                case "typewriter": s.alpha = p >= Double(g.index) / Double(max(1, count)) ? 1 : 0
                case "charRise": s.dy = 0.55 * out; s.alpha = min(1, x * 2)
                case "charDrop": s.dy = -1.6 * (1 - Easing.bounce(x)); s.alpha = min(1, x * 5)
                case "charPop": s.scale = max(0.01, Easing.back(x)); s.alpha = min(1, x * 4)
                case "charSpin": s.rotation = -180 * out; s.scale = 0.2 + 0.8 * (1 - out); s.alpha = min(1, x * 2)
                case "charScatter":
                    let h = sin(Double(g.index) * 127.1) * 43758.5, k = sin(Double(g.index) * 311.7) * 24634.6
                    s.dx = ((h - h.rounded(.down)) * 2 - 1) * 4 * out; s.dy = ((k - k.rounded(.down)) * 2 - 1) * 3 * out
                    s.rotation = ((h - h.rounded(.down)) * 2 - 1) * 200 * out; s.alpha = x
                case "charMask": s.rise = out
                case "tracking": s.dx = (Double(g.index) - Double(count - 1) / 2) * 0.42 * (1 - Easing.easeOut(p.clamped(to: 0...1))); s.alpha = Easing.easeInOut(p * 1.4)
                default: s.alpha = Easing.easeInOut(x)
                }
            }
        }
        if e.animLoop?.type == "wave" { s.dy += 0.1 * sin(time * 5 - Double(g.index) * 0.7) }
        return s
    }

    private func text(_ e: TitleElement, time: Double) -> String {
        guard let to = e.countTo else { return e.text }
        let from = e.countFrom ?? 0
        let p = Easing.easeOut((time - e.delay) / max(0.01, e.countDuration))
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = to > 9999 || (to >= 1000 && !(1900...2100).contains(to))
        return e.text.replacingOccurrences(of: "{n}", with: f.string(from: NSNumber(value: (from + (to - from) * p).rounded())) ?? "")
    }

    private func rollOffset(_ spec: TitleSpec, size: CGSize, unit: CGFloat, time: Double, duration: Double) -> Double {
        var top = -Double.infinity, last = 0.0
        for e in spec.elements where e.kind == .text {
            let l = layout(e.text, e, size: e.size * unit, limit: e.maxWidth * size.width)
            top = max(top, -e.dy * unit + (e.align == .center ? l.bounds.height / 2 : l.bounds.height / 2)); last = -e.dy * unit
        }
        // 画面の下から入り、最後の行が中央に来たところで止まる
        let begin = -size.height / 2 - top, end = -last
        return begin + (end - begin) * (time / max(0.1, duration * 0.9)).clamped(to: 0...1)
    }

    private func draw(_ e: TitleElement, _ s: AnimState, _ ctx: CGContext, unit: CGFloat, canvas: CGSize, time: Double, duration: Double, roll: Double, scale: Double, letters:TextOnPath?,clock:LetterClock) {
        ctx.translateBy(x: (e.dx + s.dx) * unit, y: -(e.dy + s.dy) * unit + roll)
        ctx.setAlpha(e.opacity * s.alpha)
        if e.kind != .text { shape(e, s, ctx, unit: unit, scale: scale); return }

        let content = text(e, time: time)
        let limit = (e.isVertical ? 0.86 * canvas.height : e.maxWidth * canvas.width)
        let l = layout(content, e, size: e.size * unit, limit: limit)
        guard !l.glyphs.isEmpty else { return }
        let c = CGPoint(x: l.bounds.midX, y: l.bounds.midY)
        ctx.translateBy(x: c.x, y: c.y)
        ctx.rotate(by: -(e.rotation + s.rotation) * .pi / 180)
        ctx.scaleBy(x: s.scale, y: s.scale)
        ctx.translateBy(x: -c.x, y: -c.y)

        var frame = l.bounds
        if e.plate != nil { frame = frame.insetBy(dx: -e.platePadX * l.size, dy: -e.platePadY * l.size) }
        if s.reveal < 1 {
            let pad = l.size * 0.6
            ctx.clip(to: CGRect(x: frame.minX - pad, y: frame.minY - pad * 4, width: (frame.width + pad * 2) * s.reveal, height: frame.height + pad * 8))
        }
        if s.rise > 0 { ctx.clip(to: frame.insetBy(dx: -l.size * 0.3, dy: -l.size * 0.08)); ctx.translateBy(x: 0, y: -frame.height * 1.1 * s.rise) }

        let hasShadow = e.shadowColor.a > 0
        func shadow(_ on: Bool) {
            guard on, hasShadow else { return }
            ctx.setShadow(offset: CGSize(width: e.shadowX * l.size * scale, height: -e.shadowY * l.size * scale), blur: e.shadowBlur * l.size * scale, color: e.shadowColor.cgColor)
        }
        if let plate = e.plate {
            ctx.saveGState()
            shadow(true)
            let radius = min(e.plateRadius * l.size, frame.height / 2)
            ctx.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setFillColor(plate.cgColor); ctx.fillPath()
            ctx.restoreGState()
        }

        let states = l.glyphs.map { glyphState(e, $0, count: l.count, time: time) }
        let rich = l.spelling != nil
        let uniform = !rich && states.allSatisfy { $0.alpha == 1 && $0.rise == 0 }
        let masked = e.animIn?.type == "charMask" && states.contains { $0.rise > 0 }
        func transform(_ g: Glyph, _ st: AnimState) -> CGAffineTransform {
            let (center,turn) = letters?.map(g.center,bounds:l.bounds) ?? (g.center,0)
            var m = CGAffineTransform(translationX: center.x + st.dx * l.size, y: center.y - st.dy * l.size - st.rise * l.size * 1.15)
            m = m.rotated(by: g.angle + turn - st.rotation * .pi / 180).scaledBy(x: st.scale, y: st.scale)
            return m.translatedBy(x: g.origin.x - g.center.x, y: g.origin.y - g.center.y)
        }
        // 明るい空や雪の上でも白い文字が溶けないよう、暗い影には輪郭に沿った細い影を重ねる
        var brush = e
        let isCrisp = hasShadow && e.plate == nil && e.color.a >= 1 && max(e.shadowColor.r, e.shadowColor.g, e.shadowColor.b) < 0.2 && min(e.color.r, e.color.g) > 0.5
        func paint(_ path: CGPath, shadowed: Bool) {
            guard isCrisp, shadowed else { return fill(path, shadowed: shadowed) }
            ctx.saveGState(); ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -0.012 * l.size * scale), blur: 0.075 * l.size * scale, color: e.shadowColor.with(alpha: min(0.75, e.shadowColor.a * 1.35)).cgColor)
            ctx.setFillColor(brush.color.cgColor); ctx.addPath(path); ctx.fillPath(); ctx.restoreGState()
            fill(path, shadowed: true)
            ctx.endTransparencyLayer(); ctx.restoreGState()
        }
        func fill(_ path: CGPath, shadowed: Bool) {
            ctx.setLineJoin(.round); ctx.setLineCap(.round)
            var first = shadowed && e.plate == nil
            // 外側の縁から順に重ねる
            for stroke in brush.strokes where stroke.width > 0 {
                ctx.saveGState(); shadow(first); first = false
                ctx.setStrokeColor(stroke.color.cgColor); ctx.setLineWidth(stroke.width * l.size)
                ctx.addPath(path); ctx.strokePath(); ctx.restoreGState()
            }
            guard brush.color.a > 0 else { return }
            ctx.saveGState(); shadow(first)
            if let second = brush.color2 {
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                ctx.addPath(path); ctx.clip()
                let g = CGGradient(colorsSpace: ColorSpaces.srgb, colors: [brush.color.cgColor, second.cgColor] as CFArray, locations: [0, 1])!
                ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: l.bounds.maxY - l.size * 0.05), end: CGPoint(x: 0, y: l.bounds.minY + l.size * 0.12), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                ctx.endTransparencyLayer()
            } else { ctx.setFillColor(brush.color.cgColor); ctx.addPath(path); ctx.fillPath() }
            ctx.restoreGState()
        }
        func emoji(_ g: Glyph, _ st: AnimState,_ projected:CGAffineTransform? = nil) {
            guard let em = g.emoji else { return }
            ctx.saveGState(); ctx.concatenate(projected ?? transform(g, st))
            var id = em.glyph, at = CGPoint.zero
            CTFontDrawGlyphs(em.font, &id, &at, 1, ctx); ctx.restoreGState()
        }
        if rich {
            let moves = glyphTransforms(e,layout:l,clock:clock,letters:letters)
            for move in moves {
                let g = l.glyphs[move.index],st = states[move.index]
                let alpha = e.opacity*s.alpha*st.alpha*move.opacity
                guard alpha > 0.002 else { continue }
                let value = transform(g,st)
                brush = e
                if let color = move.color { brush.color = color;brush.color2 = nil }
                if let stroke = move.stroke { brush.strokes.insert(stroke,at:0) }
                ctx.saveGState()
                if masked { ctx.clip(to:l.lineRects[g.line].insetBy(dx:-l.size*0.4,dy:-l.size*0.03)) }
                ctx.setAlpha(min(1,alpha))
                if let path = move.path(g,transform:value) { paint(path,shadowed:true) }
                if g.emoji != nil { emoji(g,st,move.affine(value)) }
                ctx.restoreGState()
            }
        } else if uniform {
            // 重なりで縁が欠けないよう、全文字をまとめて縁→塗りの順に描く
            let all = CGMutablePath()
            for (g, st) in zip(l.glyphs, states) { if let p = g.path { all.addPath(p, transform: transform(g, st)) } }
            paint(all, shadowed: true)
            for (g, st) in zip(l.glyphs, states) { emoji(g, st) }
        } else {
            for (g, st) in zip(l.glyphs, states) where st.alpha > 0.002 {
                ctx.saveGState()
                if masked { ctx.clip(to: l.lineRects[g.line].insetBy(dx: -l.size * 0.4, dy: -l.size * 0.03)) }
                ctx.setAlpha(e.opacity * s.alpha * st.alpha)
                if let p = g.path { let one = CGMutablePath(); one.addPath(p, transform: transform(g, st)); paint(one, shadowed: true) }
                emoji(g, st)
                ctx.restoreGState()
            }
        }
    }

    private func shape(_ e: TitleElement, _ s: AnimState, _ ctx: CGContext, unit: CGFloat, scale: Double) {
        ctx.rotate(by: -(e.rotation + s.rotation) * .pi / 180)
        ctx.scaleBy(x: s.scale, y: s.scale)
        let w = e.w * unit, h = e.h * unit
        let r = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        if e.shadowColor.a > 0 { ctx.setShadow(offset: CGSize(width: e.shadowX * unit * scale, height: -e.shadowY * unit * scale), blur: e.shadowBlur * unit * scale, color: e.shadowColor.cgColor) }
        ctx.setFillColor(e.color.cgColor); ctx.setStrokeColor(e.color.cgColor); ctx.setLineWidth(e.lineWidth * unit)
        if s.rise > 0 { ctx.clip(to: r); ctx.translateBy(x: 0, y: -h * s.rise) }
        switch e.kind {
        case .ellipse: ctx.fillEllipse(in: r)
        case .frame:
            // 線を引くように現れる
            if s.reveal < 1 { let n = 2 * (w + h); ctx.setLineDash(phase: 0, lengths: [n * s.reveal, n]) }
            ctx.stroke(r)
        case .bracket:
            let a = min(w, h) * 0.32
            ctx.move(to: CGPoint(x: r.minX, y: r.maxY - a)); ctx.addLine(to: CGPoint(x: r.minX, y: r.maxY)); ctx.addLine(to: CGPoint(x: r.minX + a, y: r.maxY))
            ctx.move(to: CGPoint(x: r.maxX, y: r.minY + a)); ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY)); ctx.addLine(to: CGPoint(x: r.maxX - a, y: r.minY))
            ctx.strokePath()
        default: ctx.fill(CGRect(x: r.minX, y: r.minY, width: w * s.reveal, height: h))
        }
    }

    /// 編集画面で枠を出すための、題字全体の範囲（画面比、左上原点）
    func extent(_ spec: TitleSpec, size: CGSize) -> UnitRect {
        let unit = min(size.width, size.height)
        var box = CGRect.null
        for e in spec.elements {
            var r: CGRect
            if e.kind == .text {
                let l = layout(text(e, time: 999), e, size: e.size * unit, limit: e.isVertical ? 0.86 * size.height : e.maxWidth * size.width)
                r = l.bounds
                if e.plate != nil { r = r.insetBy(dx: -e.platePadX * l.size, dy: -e.platePadY * l.size) }
            } else { r = CGRect(x: -e.w * unit / 2, y: -e.h * unit / 2, width: e.w * unit, height: e.h * unit) }
            box = box.union(r.offsetBy(dx: e.dx * unit, dy: -e.dy * unit))
        }
        if box.isNull { return .full }
        let x = box.minX / size.width + spec.anchorX, top = spec.anchorY - box.maxY / size.height
        return UnitRect(x, top, box.width / size.width, box.height / size.height)
    }
}
