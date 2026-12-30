import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import KomaCore
import Vision

/// 描画に必要な情報を固めた、変更されないスナップショット
public final class RenderPlan: @unchecked Sendable {
    public final class Window: Sendable {
        // Keep one immutable track buffer. Copying two full clips per cut
        // was expensive even for a mix update that only reads the IDs.
        private let clips: [Clip]
        private let position: Int
        let fromID: UUID?, toID: UUID
        public let start: Int, end: Int, type: String
        public var from: Clip? { fromID == nil ? nil : clips[position - 1] }
        public var to: Clip { clips[position] }
        fileprivate init(_ clips: [Clip], _ position: Int, paired: Bool, start: Int, end: Int, type: String) {
            self.clips = clips
            self.position = position
            fromID = paired ? clips[position - 1].id : nil
            toID = clips[position].id
            self.start = start; self.end = end; self.type = type
        }
    }
    /// 生成時に切り替えの前後を索引化。タイムラインは昇順・重なりなしが通常だが、
    /// 旧データでこの前提を満たさない行は従来の「最初に見つかったもの」を使う。
    struct Row {
        let track: Track
        let windows: [Window]
        let byClip: [UUID: [Window]]
        let ordered: Bool
        let windowsOrdered: Bool
        init(_ t: Track) {
            track = t
            windows = RenderPlan.windows(t)
            byClip = RenderPlan.index(windows)
            ordered = t.clips.indices.dropFirst().allSatisfy { t.clips[$0 - 1].end <= t.clips[$0].start }
            windowsOrdered = Self.sorted(windows)
        }
        private static func sorted(_ w: [Window]) -> Bool {
            w.indices.dropFirst().allSatisfy { w[$0 - 1].end <= w[$0].start }
        }
        private func find(_ count: Int, _ isPast: (Int) -> Bool) -> Int {
            var lo = 0, hi = count
            while lo < hi { let m = (lo + hi) / 2; if isPast(m) { lo = m + 1 } else { hi = m } }
            return lo
        }
        func clip(at frame: Double) -> Clip? {
            if !ordered { return track.clips.first { Double($0.start) <= frame && frame < Double($0.end) } }
            let i = find(track.clips.count) { Double(track.clips[$0].end) <= frame }
            return i < track.clips.count && Double(track.clips[i].start) <= frame ? track.clips[i] : nil
        }
        func transition(at frame: Double) -> Window? {
            if !windowsOrdered { return windows.first { Double($0.start) <= frame && frame < Double($0.end) } }
            let i = find(windows.count) { Double(windows[$0].end) <= frame }
            return i < windows.count && Double(windows[i].start) <= frame ? windows[i] : nil
        }
    }
    static func index(_ windows: [Window]) -> [UUID: [Window]] {
        var index: [UUID: [Window]] = [:]
        for w in windows {
            index[w.toID, default: []].append(w)
            if let from = w.fromID { index[from, default: []].append(w) }
        }
        return index
    }

    public let project: Project
    let layout: DeliveryLayout
    let master:MasterSignal
    let review:ReviewRenderer?
    let isolate:UUID?
    let media: [UUID: MediaItem]
    let rows: [Row]
    let childRows: [UUID:[Row]]
    let layers:LayerIndex
    var inputRows: [Row] { childRows.isEmpty ? rows : rows + childRows.values.flatMap { $0 } }
    /// 拍の位置（秒）
    let beats: [Double]

    public init(_ project: Project, layout: DeliveryLayout = .reflow, master:MasterSignal = MasterSignal(), stamp:ReviewStamp? = nil,isolate:UUID? = nil) {
        self.isolate = isolate
        review = stamp.map(ReviewRenderer.init)
        self.master = master
        let project = project.renderTimeline
        self.project = project; self.layout = layout
        media = Dictionary(project.media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let visible = project.tracks.filter { $0.kind == .video && !$0.isHidden }
        layers = LayerIndex(visible,size:project.settings.size)
        rows = visible.filter { $0.renderParent == nil }.map(Row.init)
        childRows = Dictionary(grouping:visible.filter { $0.renderParent != nil },by:{ $0.renderParent! }).mapValues { $0.map(Row.init) }
        var b = project.beatFrames.map { Double($0) / Double(project.fps) }
        if b.count < 2 {
            // マーカーが無ければ BGM の拍を使う
            for t in project.audioTracks { for c in t.clips where c.audio.role == .music {
                guard let map = project.mediaItem(for: c)?.beatMap else { continue }
                b += SourceVisits(c,fps:project.fps).beats(map).map { $0.frame/Double(project.fps) }
            } }
            b.sort()
        }
        beats = b
    }

    /// 切り替えの区間。境目を中央に置き、両側のクリップの半分を超えない長さに収める。
    public static func windows(_ track: Track) -> [Window] {
        let clips = track.clips
        var result = [Window]()
        for i in clips.indices {
            guard let t = clips[i].transition, clips[i].isEnabled else { continue }
            let edge = clips[i].start
            let paired = i > 0 && clips[i-1].end == edge && clips[i-1].isEnabled
            let d = min(t.duration, clips[i].duration, paired ? clips[i-1].duration : Int.max)
            guard !paired || d >= 2 else { continue }
            let start = paired ? edge - d/2 : edge
            result.append(Window(clips,i,paired:paired,start:start,end:start+d,type:t.type))
        }
        return result
    }

    /// クリップが画面に現れうる範囲（切り替えののりしろを含む）
    public func visibleRange(_ clip: Clip, in windows: [Window]) -> Range<Int> {
        var lo = clip.start, hi = clip.end
        for w in windows {
            if w.toID == clip.id { lo = min(lo, w.start) }
            if w.fromID == clip.id { hi = max(hi, w.end) }
        }
        return lo..<max(lo + 1, hi)
    }

    /// 実際に拍がある区間だけで反応し、曲の終了後は静かに戻る。
    func pulse(_ t: Double) -> Double {
        guard let first = beats.first, let last = beats.last, beats.count > 1, t >= first, t <= last + 0.45 else { return 0 }
        if t > last { return exp(-12 * (t - last)) }
        return exp(-6 * beatPhase(t))
    }
    func beatPhase(_ t: Double) -> Double {
        guard beats.count > 1 else { return (t * 2) - (t * 2).rounded(.down) }
        var lo = 0, hi = beats.count
        while lo < hi { let m = (lo + hi) / 2; if beats[m] <= t { lo = m + 1 } else { hi = m } }
        guard lo > 0 else { return 1 }
        let gap = lo < beats.count ? beats[lo] - beats[lo - 1] : beats[1] - beats[0]
        return ((t - beats[lo - 1]) / max(0.05, gap)).clamped(to: 0...1)
    }
}

public final class FrameRenderer: @unchecked Sendable {
    public static let shared = FrameRenderer()
    static let wide = FrameRenderer(extended:true)
    public typealias Source = (Clip) -> CIImage?

    public let context: CIContext
    private let cubes = NSCache<NSString, NSData>()

    public init(extended:Bool = false) {
        let working = extended ? CGColorSpace(name:CGColorSpace.extendedSRGB)! : ColorSpaces.srgb
        let options: [CIContextOption: Any] = [.workingColorSpace: working, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .name: "koma"]
        if let device = MTLCreateSystemDefaultDevice() { context = CIContext(mtlDevice: device, options: options) } else { context = CIContext(options: options) }
    }

    public static func warmUp() { Kernels.warmUp() }

    // MARK: 1フレーム

    public func render(_ plan: RenderPlan, frame: Double, size: CGSize, source: Source) -> CIImage {
        let clean = picture(plan,frame:frame,size:size,source:source)
        return plan.review?.draw(frame,plan:plan,picture:clean,size:size) ?? clean
    }

    private func picture(_ plan:RenderPlan,frame:Double,size:CGSize,source:Source) -> CIImage {
        let original = plan.project.settings.size
        guard plan.layout != .reflow, original.width > 0, original.height > 0,
              abs(original.width * size.height - size.width * original.height) > max(original.width, original.height)
        else { return contents(plan, frame: frame, size: size, source: source) }
        let canvas = CGRect(origin: .zero, size: size)
        let x = size.width / original.width, y = size.height / original.height
        let k = plan.layout == .crop ? min(max(x, y), 4096 / max(original.width, original.height)) : min(x, y)
        let work = CGSize(width: max(2, (original.width*k/2).rounded()*2), height: max(2, (original.height*k/2).rounded()*2))
        let picture = contents(plan, frame: frame, size: work, source: source)
        let cover = max(size.width / work.width, size.height / work.height)
        func placed(_ scale: CGFloat) -> CIImage {
            let dx = (size.width - work.width*scale)/2, dy = (size.height - work.height*scale)/2
            return picture.transformed(by: CGAffineTransform(translationX: dx, y: dy).scaledBy(x: scale, y: scale))
        }
        if plan.layout == .crop { return placed(cover).cropped(to: canvas) }
        let base: CIImage
        if plan.layout == .blurred {
            let faded = placed(cover).cropped(to: canvas).clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: 0.2, y: 0.2), highQualityDownsample: true)
                .applyingGaussianBlur(sigma: max(1, min(size.width,size.height)*0.009))
                .transformed(by: CGAffineTransform(scaleX: 5, y: 5)).cropped(to: canvas)
            base = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.36)).cropped(to: canvas).composited(over: faded)
        } else { base = CIImage(color: .black).cropped(to: canvas) }
        return placed(1).composited(over: base).cropped(to: canvas)
    }

    private func contents(_ plan: RenderPlan, frame: Double, size: CGSize, source: Source, group: UUID? = nil) -> CIImage {
        let canvas = CGRect(origin: .zero, size: size)
        let p = plan.project
        let t = frame / Double(p.fps)
        var out = group == nil && !plan.master.alpha ? background(p.settings.background, size:size, time:t) : CIImage(color:.clear).cropped(to:canvas)
        let samples = LayerSamples()
        if group == nil,let id = plan.isolate {
            guard let c = p.clip(id),c.range.contains(Int(frame.rounded(.down))) else { return out }
            if case .adjustment = c.content { /* the input is the composite of the rows below */ }
            else { return layer(c,plan,frame,size,source,asMatte:true,samples:samples) ?? CIImage(color:.clear).cropped(to:canvas) }
        }
        for row in group.map({ plan.childRows[$0] ?? [] }) ?? plan.rows {
            if let w = row.transition(at: frame) {
                // 調整レイヤーは切り替えの対象にせず、そのまま効かせる
                let clear = CIImage(color: .clear).cropped(to: canvas)
                let a = w.from.flatMap { layer($0, plan, frame, size, source,samples:samples) } ?? clear
                let b = layer(w.to, plan, frame, size, source,samples:samples) ?? clear
                let progress = (frame - Double(w.start) + 0.5) / Double(w.end - w.start)
                let mixed = transition(w.type, a, b, progress, size)
                out = blend(mixed, over: out, mode: w.to.blend).cropped(to: canvas)
                continue
            }
            guard let clip = row.clip(at: frame), clip.isEnabled else { continue }
            if case .adjustment = clip.content {
                if clip.composite?.graph != nil || clip.composite?.keyer != nil || clip.composite?.controls != nil || clip.composite?.portrait != nil || clip.composite?.pins != nil || clip.composite?.paint != nil || clip.composite?.lens != nil {
                    if let result = layer(clip,plan,frame,size,source,samples:samples,backdrop:out) {
                        out = result.composited(over:out).cropped(to:canvas)
                    }
                } else { out = adjust(out, clip, plan, frame, size) }
                if group == nil && plan.isolate == clip.id { return out }
            } else if let image = layer(clip, plan, frame, size, source,samples:samples) {
                out = blend(image, over: out, mode: clip.blend).cropped(to: canvas)
            }
        }
        return out.cropped(to: canvas)
    }

    public func transition(_ type: String, _ a: CIImage, _ b: CIImage, _ p: Double, _ size: CGSize) -> CIImage {
        let canvas = CGRect(origin: .zero, size: size)
        return Kernels.apply("tr_" + type, .transitions, extent: canvas, [a, b, p.clamped(to: 0...1), CIVector(x: size.width, y: size.height)])
            ?? (p < 0.5 ? a : b)
    }

    // MARK: 1クリップ

    /// 画面座標に置いた状態のクリップ
    func rawLayer(_ clip: Clip, _ plan: RenderPlan, _ frame: Double, _ size: CGSize, _ source: Source,backdrop:CIImage? = nil) -> CIImage? {
        let fps = plan.project.fps
        let local = frame - Double(clip.start)
        let t = local / Double(fps)
        let canvas = CGRect(origin: .zero, size: size)
        let anim = AnimationMath.layer(clip, local: local, fps: fps)
        let opacity = clip.value(.opacity, atLocal: local) * anim.alpha
        guard opacity > 0.001 else { return nil }
        let place = Transform2D(x: clip.value(.x, atLocal: local), y: clip.value(.y, atLocal: local),
                                scale: max(0.001, clip.value(.scale, atLocal: local)), rotation: clip.value(.rotation, atLocal: local))
        var image: CIImage
        var center = CGPoint(x: canvas.midX, y: canvas.midY)
        var moved = place

        switch clip.content {
        case .sequence:
            image = contents(plan,frame:frame,size:size,source:source,group:clip.id)
        case .media, .placeholder:
            guard let content = mediaLayer(clip, plan, local, size, source) else { return nil }
            image = content.image
            center = CGPoint(x: content.frame.midX, y: content.frame.midY)
        case .title(let spec):
            guard let i = TitleRenderer.shared.image(spec, size: size, time: max(0, t), duration: Double(clip.duration) / Double(fps), placement: place, letters:plan.layers.letters(clip,local:local,rate:fps,size:size),
                clock:LetterClock(time:clip.designTime(local,fps:fps),duration:Double(clip.duration)/Double(fps),fps:fps,
                                  beat:plan.pulse(frame/Double(fps)),phase:plan.beatPhase(frame/Double(fps)))) else { return nil }
            image = i
            moved = Transform2D()
            let a = CGPoint(x: spec.anchorX - 0.5 + place.x, y: 0.5 - spec.anchorY - place.y)
            center = CGPoint(x: canvas.midX + a.x * size.width, y: canvas.midY + a.y * size.height)
        case .background(let spec):
            image = background(spec, size: size, time: t)
        case .overlay(let spec):
            guard let i = OverlayRenderer.image(spec, size: size, time: t, frame: frame, plan: plan, clip: clip) else { return nil }
            image = i
        case .graphic(let g):
            guard let i = GraphicRenderer.image(g, size: size, time: clip.designTime(local, fps: fps),
                                                progress: clip.value(.draw, atLocal: local), pulse: plan.pulse(frame / Double(fps))) else { return nil }
            image = i
        case .scene(let s):
            guard let i = Studio3D.shared.image(s, clip: clip, size: size, local: local, fps: fps, pulse: plan.pulse(frame / Double(fps))) else { return nil }
            image = i
        case .adjustment:
            guard let backdrop else { return nil };image = backdrop
        }

        image = stylize(image, clip, plan, frame, size)
        if anim.blur > 0 || clip.hasKeyframes(.blur) || (clip.blurAmount ?? 0) > 0 {
            let sigma = (anim.blur + clip.value(.blur, atLocal: local) * 0.05) * min(size.width, size.height)
            if sigma > 0.3 { image = image.applyingGaussianBlur(sigma: sigma) }
        }
        if anim.reveal < 1, let r = Kernels.kernel("wipeReveal") as? CIColorKernel {
            let e = image.extent.intersection(canvas)
            if !e.isEmpty { image = r.apply(extent: e, arguments: [image, CIVector(cgRect: e), anim.reveal]) ?? image }
        }

        let unit = min(size.width, size.height)
        var m = CGAffineTransform(translationX: center.x + moved.x * size.width + anim.dx * unit, y: center.y - moved.y * size.height - (anim.dy + anim.rise) * unit)
        m = m.rotated(by: -(moved.rotation + anim.rotation) * .pi / 180).scaledBy(x: moved.scale * anim.scale, y: moved.scale * anim.scale)
        m = m.translatedBy(x: -center.x, y: -center.y)
        if !m.isIdentity { image = image.transformed(by: m) }
        if clip.shadow > 0, clip.mediaID != nil || clip.isPlaceholder {
            // 影は輪郭をぼかしたものを少し下にずらして敷く
            let dark = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: clip.shadow * 0.7),
            ]).applyingGaussianBlur(sigma: unit * 0.018).transformed(by: CGAffineTransform(translationX: 0, y: -unit * 0.012))
            image = image.composited(over: dark)
        }
        if opacity < 0.999 { image = fade(image, opacity) }
        return image.cropped(to: canvas)
    }

    /// 不透明度だけを下げる（CIColorMatrix は乗算前の色に働くので RGB には触れない）
    private func fade(_ image: CIImage, _ a: Double) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: a)])
    }

    /// 写真・動画を枠に合わせて置く
    private func mediaLayer(_ clip: Clip, _ plan: RenderPlan, _ local: Double, _ size: CGSize, _ source: Source) -> (image: CIImage, frame: CGRect)? {
        let cell = clip.cell.rect(in: size)
        if case .placeholder(let label) = clip.content { return (Self.placeholder(label, size: size, cell: cell), cell) }
        guard let id = clip.mediaID, let item = plan.media[id] else { return nil }
        guard var image = item.kind == .photo ? photo(item, clip, size,plan.master) : source(clip) else {
            return (Self.placeholder("読み込めません\n\(item.name)", size: size, cell: cell), cell)
        }
        if let table = plan.project.flowInput(clip) { image = flowIn(image, table) }
        if item.kind == .video, item.orientation != 1, let o = CGImagePropertyOrientation(rawValue: UInt32(item.orientation)) { image = image.oriented(o) }
        if item.squeeze != nil, image.extent.height > 0, item.aspect > 0 {
            // 代理ファイルはすでに正方形の画素のことがあるので、倍率ではなく仕上がりの比率に合わせる
            let k = item.aspect / Double(image.extent.width / image.extent.height)
            if abs(k - 1) > 0.002 { image = image.transformed(by: item.orientation >= 5 ? CGAffineTransform(scaleX: 1, y: 1 / k) : CGAffineTransform(scaleX: k, y: 1)) }
        }
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        if clip.flipH || clip.flipV {
            let e = image.extent
            image = image.transformed(by: CGAffineTransform(a: clip.flipH ? -1 : 1, b: 0, c: 0, d: clip.flipV ? -1 : 1, tx: clip.flipH ? e.width : 0, ty: clip.flipV ? e.height : 0))
        }
        if !clip.crop.isZero {
            let e = image.extent
            let r = CGRect(x: e.width * clip.crop.left, y: e.height * clip.crop.bottom, width: e.width * max(0.02, 1 - clip.crop.left - clip.crop.right),
                           height: e.height * max(0.02, 1 - clip.crop.top - clip.crop.bottom))
            image = image.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        if clip.removesBackground, item.kind != .audio { image = cutout(image) }

        let e = image.extent.size
        guard e.width > 0, e.height > 0 else { return nil }
        let fillScale = max(cell.width / e.width, cell.height / e.height), fitScale = min(cell.width / e.width, cell.height / e.height)
        let (zoom, pan) = motion(clip, local)
        let isFit = clip.fit != .fill
        let base = isFit ? fitScale : fillScale

        let focus = clip.framedFocus(local:local, fps:plan.project.fps)
        /// focus が枠の中に入るように、はみ出し分の範囲で位置を決める
        func place(_ scale: Double, _ shift: CGPoint) -> CIImage {
            let w = e.width * scale, h = e.height * scale
            let slackX = max(0, w - cell.width), slackY = max(0, h - cell.height)
            var x = cell.midX - w / 2, y = cell.midY - h / 2
            if slackX > 0 { x = (cell.midX - w * focus.x).clamped(to: (cell.minX - slackX)...cell.minX); x = (x - shift.x * slackX).clamped(to: (cell.minX - slackX)...cell.minX) }
            if slackY > 0 { y = (cell.midY - h * (1 - focus.y)).clamped(to: (cell.minY - slackY)...cell.minY); y = (y + shift.y * slackY).clamped(to: (cell.minY - slackY)...cell.minY) }
            return image.transformed(by: CGAffineTransform(translationX: x, y: y).scaledBy(x: scale, y: scale), highQualityDownsample: scale < 0.6)
        }
        var placed = place(base * zoom, pan)
        var frame = cell
        if isFit {
            let w = e.width * fitScale, h = e.height * fitScale
            let inner = CGRect(x: cell.midX - w / 2, y: cell.midY - h / 2, width: w, height: h)
            placed = placed.cropped(to: inner)
            if clip.fit == .blurFill {
                // 小さく縮めてからぼかし、軽く済ませる
                let small = fillScale * 0.12
                // 縮めてから端を延ばすと、半透明になった端の画素が広がって片側だけ暗くなる。先に延ばしておく
                let bw = max(2, (e.width * small).rounded()), bh = max(2, (e.height * small).rounded())
                let blurred = image.clampedToExtent().transformed(by: CGAffineTransform(scaleX: bw / e.width, y: bh / e.height), highQualityDownsample: true)
                    .applyingGaussianBlur(sigma: 0.035 * min(cell.width, cell.height) * 0.12 * 8.3).cropped(to: CGRect(x: 0, y: 0, width: bw, height: bh))
                    .applyingFilter("CIColorControls", parameters: ["inputBrightness": -0.08, "inputSaturation": 1.1])
                let up = max(1 / 0.12, cell.width / bw, cell.height / bh) + 0.02
                let back = blurred.transformed(by: CGAffineTransform(translationX: cell.midX - bw * up / 2, y: cell.midY - bh * up / 2).scaledBy(x: up, y: up)).cropped(to: cell)
                placed = placed.composited(over: back)
            } else { frame = inner }
        }
        placed = placed.cropped(to: frame)

        if clip.chromaKey.isEnabled, let k = Kernels.kernel("chroma") as? CIColorKernel {
            let c = clip.chromaKey
            placed = k.apply(extent: frame, arguments: [placed, CIVector(x: c.color.r, y: c.color.g, z: c.color.b), c.tolerance, c.softness, c.spill]) ?? placed
        }
        let unit = min(size.width, size.height)
        if clip.cornerRadius > 0 || clip.borderWidth > 0, let k = Kernels.kernel("roundRect") as? CIColorKernel {
            let b = clip.borderWidth * unit
            // 縁は画像の外側に付け足す（印画紙の余白のように）
            let outer = clip.fit == .fit ? frame.insetBy(dx: -b, dy: -b) : frame
            let radius = min(clip.cornerRadius, 0.5) * min(outer.width, outer.height)
            let c = clip.borderColor
            placed = k.apply(extent: outer, arguments: [placed, CIVector(cgRect: outer), radius, b, CIVector(x: c.r, y: c.g, z: c.b, w: c.a)]) ?? placed
            frame = outer
        }
        return (placed, frame)
    }

    /// 寄り引きの倍率と、余白に対する位置のずれ（-0.5…0.5）
    private func motion(_ clip: Clip, _ local: Double) -> (Double, CGPoint) {
        let u = local / Double(max(1, clip.duration)), a = 0.06 + clip.motionAmount * 0.26
        switch clip.motion {
        case .none: return (1, .zero)
        case .zoomIn: return (max(1, 1 + a * u), .zero)
        case .zoomOut: return (max(1, 1 + a * (1 - u)), .zero)
        case .panLeft: return (1 + a * 0.7, CGPoint(x: (u - 0.5), y: 0))
        case .panRight: return (1 + a * 0.7, CGPoint(x: (0.5 - u), y: 0))
        case .panUp: return (1 + a * 0.7, CGPoint(x: 0, y: (u - 0.5)))
        case .panDown: return (1 + a * 0.7, CGPoint(x: 0, y: (0.5 - u)))
        case .diagonal: return (1 + a * (0.35 + 0.65 * u.clamped(to: 0...1)), CGPoint(x: (u - 0.5) * 0.8, y: (0.5 - u) * 0.5))
        case .drift:
            let t = local * 0.03
            return (1 + a * 0.5, CGPoint(x: 0.35 * sin(t * 1.1) + 0.12 * sin(t * 2.7), y: 0.35 * cos(t * 0.9) + 0.12 * sin(t * 2.1)))
        case .breathe: return (1 + a * 0.5 * (0.5 - 0.5 * cos(local * 0.045)), .zero)
        }
    }

    private func photo(_ item: MediaItem, _ clip: Clip, _ size: CGSize,_ master:MasterSignal) -> CIImage? {
        if master.deep,let source = ImageStore.shared.master(item.path,hdr:master.color.hdr) { return source }
        // 切り抜きや拡大で粗くならないよう、使われる大きさに合わせて読む
        let cell = max(size.width * clip.cell.w, size.height * clip.cell.h)
        let crop = max(0.1, 1 - max(clip.crop.left + clip.crop.right, clip.crop.top + clip.crop.bottom))
        let long = Double(max(item.width, item.height, 1)), aspect = max(item.aspect, 1 / max(0.01, item.aspect))
        let need = cell * min(aspect, 2.2) * max(1, clip.transform.scale) * 1.15 / crop
        return ImageStore.shared.image(item.path, maxPixel: Int(min(need, long)))
    }

    func prefetch(_ plan: RenderPlan, from frame: Double, seconds: Double, size: CGSize) {
        guard !plan.master.deep else { return }
        let hi = frame + seconds * Double(plan.project.fps)
        for row in plan.rows { for c in row.track.clips where Double(c.start) > frame && Double(c.start) < hi {
            guard let id = c.mediaID, let item = plan.media[id], item.kind == .photo else { continue }
            let cell = max(size.width * c.cell.w, size.height * c.cell.h)
            let crop = max(0.1, 1 - max(c.crop.left + c.crop.right, c.crop.top + c.crop.bottom))
            let aspect = max(item.aspect, 1 / max(0.01, item.aspect))
            ImageStore.shared.prefetch(item.path, maxPixel: Int(min(cell * min(aspect, 2.2) * max(1, c.transform.scale) * 1.15 / crop, Double(max(item.width, item.height, 1)))))
        } }
    }

    // MARK: 色と効果

    func stylize(_ input: CIImage, _ clip: Clip, _ plan: RenderPlan, _ frame: Double, _ size: CGSize) -> CIImage {
        var image = input
        let canvas = CGRect(origin: .zero, size: size)
        let t = frame / Double(plan.project.fps)
        image = grade(image, clip.look(), time: t, size: size)
        if let path = clip.lutPath, clip.lutAmount > 0, let table = LUTStore.shared.table(path) {
            image = cube(image, table, clip.lutAmount)
        }
        if let f = clip.film {
            // 縁や角丸のある札は、そのままの形で揺らす。画面いっぱいの絵は、端が見えないよう少しだけ大きくする。
            let isShape = switch clip.content { case .title, .overlay, .graphic, .scene: true; default: false }
            let isCard = isShape || clip.cornerRadius > 0 || clip.borderWidth > 0 || clip.removesBackground
            image = film(image, f, time: t, size: size, isCard: isCard)
        }
        for e in clip.effects where e.isEnabled {
            guard e.isAnimated else { image = effect(e, image, plan: plan, time: t, size: size); continue }
            var now = e
            now.amount = e.amount(atLocal: frame - Double(clip.start))
            guard now.amount > 0.001 else { continue }
            let changed = effect(now, image, plan: plan, time: t, size: size)
            // 強さ 0 でも絵が変わるエフェクトがあるので、弱いところでは元の絵に溶け込ませる
            let w = (now.amount / 0.12).clamped(to: 0...1)
            image = w >= 0.999 ? changed : image.cropped(to: canvas).applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": changed, "inputTime": w])
        }
        if clip.mask.shape != .none, let k = Kernels.kernel("shapeMask") as? CIColorKernel {
            let m = clip.mask
            let index = Double(MaskSpec.Shape.allCases.firstIndex(of: m.shape) ?? 1)
            let geo = CIVector(x: size.width * (0.5 + m.x), y: size.height * (0.5 - m.y), z: m.size, w: m.rotation * .pi / 180)
            let extent = image.extent.isInfinite ? canvas : image.extent.union(canvas)
            image = k.apply(extent: extent, arguments: [image, index, geo, m.feather, m.isInverted ? 1.0 : 0.0, CIVector(x: size.width, y: size.height)]) ?? image
        }
        return image
    }

    func cube(_ image: CIImage, _ table: LUTStore.Table, _ amount: Double) -> CIImage {
        let f = CIFilter.colorCubeWithColorSpace()
        f.inputImage = image; f.cubeDimension = Float(table.size); f.cubeData = table.data; f.colorSpace = ColorSpaces.srgb
        guard let out = f.outputImage else { return image }
        return amount >= 0.999 ? out : image.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": out, "inputTime": amount])
    }

    /// 光のにじみとちらつき → 色 → 粒子 → 揺れ の順にかける
    public func film(_ input: CIImage, _ f: FilmLook, time: Double, size: CGSize, isCard: Bool = false) -> CIImage {
        guard let stock = Films.stock(f.stock), !input.extent.isInfinite, !input.extent.isEmpty else { return input }
        var image = input
        let e = image.extent, unit = min(size.width, size.height), step = (time * stock.rate + 0.001).rounded(.down)
        /// コマごとに変わる -1…1 の値
        func jitter(_ seed: Double) -> Double { let v = sin(step * 12.9898 + seed * 78.233) * 43758.5453; return (v - v.rounded(.down)) * 2 - 1 }
        let light = 1 + f.flicker * (0.13 * jitter(1) + 0.07 * sin(time * 9.1))
        if f.halation > 0.001 || f.flicker > 0.001, let glow = Kernels.kernel("filmGlow") as? CIColorKernel, let expose = Kernels.kernel("filmExpose") as? CIColorKernel {
            var near = CIImage(color: .clear).cropped(to: e), wide = near
            if f.halation > 0.001, let bright = glow.apply(extent: e, arguments: [image]) {
                // ぼけた絵なので、縮めて計算しても見た目は変わらない
                func soft(_ sigma: Double) -> CIImage {
                    let k = min(1, 2.5 / sigma)
                    return bright.clampedToExtent().transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true)
                        .applyingGaussianBlur(sigma: sigma * k).transformed(by: CGAffineTransform(scaleX: 1 / k, y: 1 / k)).cropped(to: e)
                }
                near = soft(max(0.5, unit * 0.007)); wide = soft(max(1, unit * 0.028))
            }
            image = expose.apply(extent: e, arguments: [image, near, wide, f.halation, light]) ?? image
        }
        if f.amount > 0.001, let t = LUTStore.shared.film(f) { image = cube(image, t, f.amount) }
        if f.grain > 0.001, let k = Kernels.kernel("filmGrain") as? CIColorKernel {
            image = k.apply(extent: e, arguments: [image, f.grain, unit / 1080 * (1.1 + f.grainSize * 3.4), stock.isMono ? 1.0 : 0.0, step.truncatingRemainder(dividingBy: 997)]) ?? image
        }
        if f.weave > 0.001 {
            // ゆっくりした流れに、コマごとの小さなずれを足す
            let reach = unit * 0.007 * f.weave
            let dx = reach * (0.55 * sin(time * 2.3) + 0.2 * sin(time * 5.9 + 1) + 0.25 * jitter(2)), dy = reach * (0.35 * sin(time * 1.7 + 2) + 0.2 * sin(time * 6.7) + 0.45 * jitter(3))
            var m = CGAffineTransform(translationX: e.midX + dx, y: e.midY + dy)
            if !isCard { let z = 1 + 2 * (reach + 1) / min(e.width, e.height); m = m.scaledBy(x: z, y: z) }
            image = image.transformed(by: m.translatedBy(x: -e.midX, y: -e.midY))
            if !isCard { image = image.cropped(to: e) }
        }
        return image
    }

    func curve(_ image: CIImage, _ curves: ToneCurves) -> CIImage {
        let f = CIFilter.colorCurves()
        f.inputImage = image; f.colorSpace = ColorSpaces.srgb; f.curvesDomain = CIVector(x: 0, y: 1)
        f.curvesData = curves.table().flatMap { [$0.x, $0.y, $0.z] }.withUnsafeBufferPointer { Data(buffer: $0) }
        return f.outputImage ?? image
    }

    public func grade(_ input: CIImage, _ c: ColorAdjust, time: Double, size: CGSize) -> CIImage {
        guard !c.isIdentity else { return input }
        var image = input
        let v = CIVector.init(x:y:z:w:)
        // カーブか色ごとの調整があるときは、仕上げ（色相と色あせ）をそのあとへ回す
        let isPlain = c.curves.isIdentity && c.bands.isIdentity
        if let k = Kernels.kernel("grade") as? CIColorKernel {
            image = k.apply(extent: image.extent, arguments: [
                image, v(c.exposure, c.contrast, c.saturation, c.vibrance), v(c.temperature, c.tint, c.highlights, c.shadows), isPlain ? v(c.fade, c.hue, 0, 0) : v(0, 0, 0, 0),
                CIVector(x: c.liftR, y: c.liftG, z: c.liftB), CIVector(x: c.gammaR, y: c.gammaG, z: c.gammaB), CIVector(x: c.gainR, y: c.gainG, z: c.gainB),
            ]) ?? image
        }
        if !c.curves.isIdentity { image = curve(image, c.curves) }
        if !isPlain, !c.bands.isIdentity || c.fade != 0 || c.hue != 0, let k = Kernels.kernel("bands") as? CIColorKernel {
            let s = ColorBand.allCases.map { c.bands[$0] }
            let halves = [s.map(\.hue), s.map(\.saturation), s.map(\.lightness)].flatMap { [v($0[0], $0[1], $0[2], $0[3]), v($0[4], $0[5], $0[6], $0[7])] }
            image = k.apply(extent: image.extent, arguments: [image] + halves + [c.hue, c.fade]) ?? image
        }
        let unit = min(size.width, size.height)
        if c.sharpen > 0.001 { image = image.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": c.sharpen * 1.2, "inputRadius": max(0.6, unit / 700)]) }
        if c.bloom > 0.001 { image = bloom(image, c.bloom, radius: unit * 0.022) }
        if abs(c.vignette) > 0.001 || c.grain > 0.001, let k = Kernels.kernel("finish") as? CIColorKernel {
            image = k.apply(extent: image.extent, arguments: [image, c.vignette, max(0, c.grain), time, CIVector(x: size.width, y: size.height)]) ?? image
        }
        return image
    }

    private func bloom(_ image: CIImage, _ amount: Double, radius: Double) -> CIImage {
        let e = image.extent
        guard !e.isInfinite else { return image }
        // 縮めた明部をぼかしてスクリーンで重ねる
        let s = 0.25
        let glow = image.clampedToExtent().transformed(by: CGAffineTransform(scaleX: s, y: s))
            .applyingFilter("CIColorControls", parameters: ["inputBrightness": -0.28, "inputContrast": 1.25])
            .applyingGaussianBlur(sigma: radius * s * 1.6).transformed(by: CGAffineTransform(scaleX: 1 / s, y: 1 / s)).cropped(to: e)
        return fade(glow, min(1, amount)).applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": image]).cropped(to: e)
            .applyingFilter("CISourceAtopCompositing", parameters: ["inputBackgroundImage": image])
    }

    public func effect(_ e: EffectInstance, _ input: CIImage, plan: RenderPlan?, time: Double, size: CGSize) -> CIImage {
        let canvas = CGRect(origin: .zero, size: size), unit = min(size.width, size.height)
        let image = input.cropped(to: canvas)
        switch e.type {
        case "blur":
            let s = unit * 0.06 * e.amount
            return s < 0.2 ? image : (image.extent == canvas ? image.clampedToExtent() : image).applyingGaussianBlur(sigma: s).cropped(to: canvas)
        case "glow": return bloom(image, 0.3 + e.amount * 0.9, radius: unit * (0.02 + 0.05 * e.speed))
        case "softFocus":
            let soft = image.clampedToExtent().applyingGaussianBlur(sigma: unit * 0.012 * (0.5 + e.amount)).cropped(to: image.extent)
            return fade(soft, 0.35 + e.amount * 0.4).applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": image])
                .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.12 + 0.2 * e.amount]).cropped(to: image.extent)
        case "tiltShift":
            // 上下に向かってぼかしを強める
            let h = size.height, band = 0.10 + 0.16 * (1 - e.speed)
            func ramp(_ a: Double, _ b: Double) -> CIImage {
                let g = CIFilter.smoothLinearGradient()
                g.point0 = CGPoint(x: 0, y: h * a); g.point1 = CGPoint(x: 0, y: h * b); g.color0 = .black; g.color1 = .white
                return g.outputImage!.cropped(to: canvas)
            }
            let mask = ramp(0.5 + band, 0.95).applyingFilter("CIMaximumCompositing", parameters: ["inputBackgroundImage": ramp(0.5 - band, 0.05)])
            return image.clampedToExtent().applyingFilter("CIMaskedVariableBlur", parameters: ["inputMask": mask, "inputRadius": unit * 0.05 * e.amount])
                .applyingFilter("CIColorControls", parameters: ["inputSaturation": 1.25]).cropped(to: canvas)
        default:
            let v = CIVector(x: e.amount, y: time, z: e.speed, w: plan?.beatPhase(time) ?? (time * 2).truncatingRemainder(dividingBy: 1))
            return Kernels.apply("fx_" + e.type, .effects, extent: canvas, [image, v, CIVector(x: size.width, y: size.height)]) ?? image
        }
    }

    private func adjust(_ below: CIImage, _ clip: Clip, _ plan: RenderPlan, _ frame: Double, _ size: CGSize) -> CIImage {
        let local = frame - Double(clip.start)
        let a = clip.value(.opacity, atLocal: local) * AnimationMath.layer(clip, local: local, fps: plan.project.fps).alpha
        guard a > 0.001 else { return below }
        let canvas = CGRect(origin: .zero, size: size)
        let graded = gradeLayer(stylize(below,clip,plan,frame,size),clip,plan,frame,size)
        let top = regionPass(graded,clip,plan,frame,size).cropped(to:canvas)
        return (a < 0.999 ? fade(top, a) : top).composited(over: below)
    }

    func blend(_ top: CIImage, over bottom: CIImage, mode: BlendMode) -> CIImage {
        let name: String? = switch mode {
        case .normal: nil
        case .screen: "CIScreenBlendMode"
        case .add: "CILinearDodgeBlendMode"
        case .multiply: "CIMultiplyBlendMode"
        case .overlay: "CIOverlayBlendMode"
        case .softLight: "CISoftLightBlendMode"
        case .hardLight: "CIHardLightBlendMode"
        case .darken: "CIDarkenBlendMode"
        case .lighten: "CILightenBlendMode"
        case .difference: "CIDifferenceBlendMode"
        case .colorDodge: "CIColorDodgeBlendMode"
        case .luminosity: "CILuminosityBlendMode"
        }
        return name.map { top.applyingFilter($0, parameters: ["inputBackgroundImage": bottom]) } ?? top.composited(over: bottom)
    }

    public func background(_ b: BackgroundSpec, size: CGSize, time: Double) -> CIImage {
        let canvas = CGRect(origin: .zero, size: size)
        if b.style == .solid { return CIImage(color: CIColor(red: b.colorA.r, green: b.colorA.g, blue: b.colorA.b, alpha: b.colorA.a, colorSpace: ColorSpaces.srgb) ?? .black).cropped(to: canvas) }
        let v = { (c: RGBA) in CIVector(x: c.r, y: c.g, z: c.b, w: c.a) }
        return Kernels.apply("bg_" + b.style.rawValue, .backgrounds, extent: canvas, [v(b.colorA), v(b.colorB), CIVector(x: b.angle * .pi / 180, y: time, z: 0, w: 0), CIVector(x: size.width, y: size.height)])
            ?? CIImage(color: .black).cropped(to: canvas)
    }

    // MARK: 人物の切り抜き

    private let segmentation = SegmentationBox()
    private func cutout(_ image: CIImage) -> CIImage {
        guard let mask = segmentation.mask(image, context) else { return image }
        let e = image.extent, m = mask.extent
        let scaled = mask.transformed(by: CGAffineTransform(scaleX: e.width / m.width, y: e.height / m.height))
        return image.applyingFilter("CIBlendWithRedMask", parameters: ["inputBackgroundImage": CIImage(color: .clear).cropped(to: e), "inputMaskImage": scaled]).cropped(to: e)
    }

    private final class SegmentationBox: @unchecked Sendable {
        private let lock = NSLock()
        private let request: VNGeneratePersonSegmentationRequest = {
            let r = VNGeneratePersonSegmentationRequest(); r.qualityLevel = .balanced; r.outputPixelFormat = kCVPixelFormatType_OneComponent8; return r
        }()
        func mask(_ image: CIImage, _ context: CIContext) -> CIImage? {
            lock.lock(); defer { lock.unlock() }
            let s = min(1, 1024 / max(image.extent.width, image.extent.height))
            let small = image.transformed(by: CGAffineTransform(scaleX: s, y: s))
            guard let cg = context.createCGImage(small, from: small.extent) else { return nil }
            try? VNImageRequestHandler(cgImage: cg).perform([request])
            return request.results?.first.map { CIImage(cvPixelBuffer: $0.pixelBuffer) }
        }
    }

    // MARK: 空き枠

    private final class ImageBox { let image: CIImage; init(_ i: CIImage) { image = i } }
    private static let slots: NSCache<NSString, ImageBox> = { let c = NSCache<NSString, ImageBox>(); c.countLimit = 24; return c }()

    static func placeholder(_ label: String, size: CGSize, cell: CGRect) -> CIImage {
        let key = "\(label)|\(size)|\(cell)" as NSString
        if let hit = slots.object(forKey: key) { return hit.image }
        let image = drawPlaceholder(label, size: size, cell: cell)
        slots.setObject(ImageBox(image), forKey: key)
        return image
    }

    private static func drawPlaceholder(_ label: String, size: CGSize, cell: CGRect) -> CIImage {
        PixelBuffers.draw(Int(size.width), Int(size.height)) { ctx in
            let tone = 0.24 + 0.10 * Double(abs(label.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) }) % 5) / 5
            ctx.setFillColor(CGColor(srgbRed: tone, green: tone + 0.01, blue: tone + 0.03, alpha: 1)); ctx.fill(cell)
            let u = min(cell.width, cell.height)
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.35)); ctx.setLineWidth(max(1, u * 0.006))
            ctx.setLineDash(phase: 0, lengths: [u * 0.03, u * 0.022]); ctx.stroke(cell.insetBy(dx: u * 0.06, dy: u * 0.06))
            let line = TitleElement.text(label, font: "HiraginoSans-W5", size: 0.07) { $0.maxWidth = 0.8 }
            let l = TitleRenderer.shared.layout(label, line, size: u * 0.07, limit: cell.width * 0.8)
            ctx.setLineDash(phase: 0, lengths: []); ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.75))
            ctx.translateBy(x: cell.midX, y: cell.midY)
            for g in l.glyphs { if let p = g.path { var m = CGAffineTransform(translationX: g.origin.x, y: g.origin.y); if let q = p.copy(using: &m) { ctx.addPath(q) } } }
            ctx.fillPath()
        } ?? CIImage(color: .gray).cropped(to: cell)
    }

    // MARK: 画像への書き出し

    public func cgImage(_ image: CIImage, size: CGSize) -> CGImage? {
        context.createCGImage(image, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: ColorSpaces.srgb)
    }
}
