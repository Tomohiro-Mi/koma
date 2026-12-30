import AVFoundation
import AppKit
import KomaCore
import KomaRender
import Observation
import SwiftUI

/// タイムラインに入れる前の素材を再生して、使う範囲を選ぶ
@MainActor @Observable final class SourcePreview {
    let item: MediaItem
    @ObservationIgnored let player = AVPlayer()
    private(set) var time = 0.0
    private(set) var isPlaying = false
    @ObservationIgnored private var opening: Task<Void,Never>?
    @ObservationIgnored private var observer: Any?
    /// 範囲の中から再生し始めたときは、範囲の終わりで止める
    @ObservationIgnored private var end: Double?
    @ObservationIgnored private var target: Double?
    @ObservationIgnored private var isSeeking = false
    var frame: Double { 1 / max(1, item.fps > 0 ? item.fps : 30) }

    init(_ m: MediaItem, isMuted: Bool) {
        item = m
        guard m.kind != .photo else { return }
        player.isMuted = isMuted
        player.actionAtItemEnd = .pause
        // Queue the default position before returning. Match Frame and
        // scrubbing can override it while a file or network volume resolves.
        seek(m.useRange.lowerBound)
        opening = Task { [weak self] in
            let url = await Task.detached(operation: { m.resolvedURL() }).value
            guard !Task.isCancelled,let self else { return }
            self.opening = nil
            guard let url else { self.pause();return }
            self.player.replaceCurrentItem(with: AVPlayerItem(url:url))
            self.chase()
            if self.isPlaying { self.player.play() }
        }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in MainActor.assumeIsolated { self?.tick(t.seconds) } }
    }
    private func tick(_ t: Double) {
        guard isPlaying, !isSeeking, t.isFinite else { return }
        time = min(t, item.duration)
        if let end, t >= end - 0.02 { pause(); seek(end) } else if t >= item.duration - 0.03 { pause() }
    }
    func toggle(_ range: ClosedRange<Double>) {
        if isPlaying { return pause() }
        guard item.kind != .photo else { return }
        if time >= range.upperBound - 0.05 && time <= range.upperBound + 0.05 || time >= item.duration - 0.05 { seek(range.lowerBound) }
        end = range.contains(time) ? range.upperBound : nil
        isPlaying = true; player.play()
    }
    func pause() { player.pause(); isPlaying = false }
    func seek(_ t: Double) { time = min(max(0, t), item.duration); target = time; chase() }
    private func chase() {
        guard !isSeeking, let t = target, player.currentItem != nil else { return }
        target = nil; isSeeking = true
        player.seek(to: CMTime(seconds: min(t, max(0, item.duration - 0.001)), preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.isSeeking = false; self?.chase() } } }
    }
    func close() { opening?.cancel();opening = nil;target = nil;pause(); if let observer { player.removeTimeObserver(observer) }; observer = nil; player.replaceCurrentItem(with: nil) }
}

extension Editor {
    func preview(_ m: MediaItem) {
        guard source?.item.id != m.id else { return }
        guard !m.isMissing else { toast = "ファイルが見つかりません"; return }
        source?.close(); playback.pause()
        source = SourcePreview(m, isMuted: playback.player.isMuted)
    }
    func closePreview() { source?.close(); source = nil }
    /// 下見している素材の、いまの状態
    var sourceItem: MediaItem? { source.flatMap { project.media($0.item.id) } }

    func setUse(_ id: UUID, from: Double? = nil, to: Double? = nil, merging: Bool = false) {
        edit("使う範囲", merging: merging) { p in
            guard let i = p.media.firstIndex(where: { $0.id == id }) else { return }
            let m = p.media[i], least = 0.1, r = m.useRange
            if let from { p.media[i].useFrom = min(max(0, from), m.duration - least); if m.useTo != nil, r.upperBound < p.media[i].useFrom! + least { p.media[i].useTo = nil } }
            if let to { p.media[i].useTo = min(max(least, to), m.duration); if m.useFrom != nil, r.lowerBound > p.media[i].useTo! - least { p.media[i].useFrom = nil } }
        }
    }
    func clearUse(_ id: UUID) { edit("使う範囲") { p in if let i = p.media.firstIndex(where: { $0.id == id }) { p.media[i].useFrom = nil; p.media[i].useTo = nil } } }
    func toggleFavorite(_ id: UUID) { edit("お気に入り") { p in if let i = p.media.firstIndex(where: { $0.id == id }) { p.media[i].isFavorite.toggle() } } }

    enum Placement { case playhead, last, above }
    func useSource(_ at: Placement) {
        guard let m = sourceItem else { return }
        source?.pause()
        switch at {
        case .playhead: addToTimeline([m], at: playhead)
        case .last: addToTimeline([m])
        case .above: addToTimeline([m], at: playhead, above: true)
        }
        toast = switch at { case .playhead: "再生位置に近い切れ目に入れました"; case .last: "最後に入れました"; case .above: "再生位置から、上のトラックに重ねました" }
    }
    /// 下見のまま、棚の前後の素材へ移る
    func stepSource(_ d: Int) {
        guard let id = source?.item.id else { return }
        let list = project.media.filter { !BuiltInAudio.isBuiltIn($0.path) && !$0.isStacked && !$0.isMissing }
        if let i = list.firstIndex(where: { $0.id == id }), list.indices.contains(i + d) { preview(list[i + d]) }
    }
    /// 下見の間に効くキー
    func sourceKey(_ e: NSEvent, shift: Bool) -> Bool {
        guard let s = source, let m = sourceItem else { return false }
        let step = s.frame * (shift ? 10 : 1)
        switch e.keyCode {
        case 49: s.toggle(m.useRange)
        case 123: s.pause(); s.seek(s.time - step)
        case 124: s.pause(); s.seek(s.time + step)
        case 125: stepSource(1)
        case 126: stepSource(-1)
        case 36, 76: useSource(shift ? .last : .playhead)
        case 53: closePreview()
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "i" where m.kind != .photo: setUse(m.id, from: s.time)
            case "o" where m.kind != .photo: setUse(m.id, to: s.time)
            case "f": toggleFavorite(m.id)
            default: return false
            }
        }
        return true
    }
}

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    final class Host: NSView { override func makeBackingLayer() -> CALayer { let l = AVPlayerLayer(); l.videoGravity = .resizeAspect; return l } }
    func makeNSView(context: Context) -> Host { let v = Host(); v.wantsLayer = true; (v.layer as? AVPlayerLayer)?.player = player; return v }
    func updateNSView(_ v: Host, context: Context) { if (v.layer as? AVPlayerLayer)?.player !== player { (v.layer as? AVPlayerLayer)?.player = player } }
}

/// 素材の全体を、絵の帯か波形で見せる
struct SourceStrip: View {
    let item: MediaItem
    @State private var wave: [Float] = []
    var body: some View {
        GeometryReader { g in
            if item.kind == .audio {
                Canvas { c, s in
                    guard !wave.isEmpty else { return }
                    var x = 0.0, p = Path()
                    while x < s.width {
                        let a = Int(x / s.width * Double(wave.count)), b = max(a + 1, Int((x + 2) / s.width * Double(wave.count)))
                        let v = min(1, Double(wave[min(a, wave.count - 1)..<min(wave.count, b)].max() ?? 0).squareRoot()), h = max(1, v * s.height)
                        p.addRect(CGRect(x: x, y: (s.height - h) / 2, width: 1.4, height: h)); x += 2
                    }
                    c.fill(p, with: .color(Color(hex: 0x7CC08A)))
                }
            } else {
                let n = max(3, min(24, Int((g.size.width / (g.size.height * min(2, max(0.6, item.aspect)))).rounded())))
                HStack(spacing: 0) { ForEach(0..<n, id: \.self) { i in MediaThumb(item: item, time: item.duration * (Double(i) + 0.5) / Double(n)).frame(width: g.size.width / Double(n), height: g.size.height).clipped() } }
            }
        }.background(Ink.canvas).clipShape(RoundedRectangle(cornerRadius: 4))
            .task(id: item.path) { if item.kind == .audio { wave = await Waveforms.shared.load(item) ?? [] } }
    }
}

/// 使う範囲を両端のつまみで選ぶ帯。つまみ以外をなぞると、その位置を映す。
struct RangeStrip: View {
    let item: MediaItem, source: SourcePreview
    @Environment(Editor.self) private var editor
    private enum Grip { case from, to, head }
    @State private var grip: Grip?
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, k = w / max(0.01, item.duration), r = item.useRange, a = r.lowerBound * k, b = r.upperBound * k
            ZStack(alignment: .topLeading) {
                SourceStrip(item: item)
                Rectangle().fill(.black.opacity(0.62)).frame(width: max(0, a), height: h)
                Rectangle().fill(.black.opacity(0.62)).frame(width: max(0, w - b), height: h).offset(x: b)
                RoundedRectangle(cornerRadius: 4).strokeBorder(Ink.mark, lineWidth: 2).frame(width: max(4, b - a), height: h).offset(x: a)
                ForEach([a, b - 7], id: \.self) { x in RoundedRectangle(cornerRadius: 3).fill(Ink.mark).frame(width: 7, height: h).overlay(Capsule().fill(Ink.onMark.opacity(0.6)).frame(width: 1.5, height: 14)).offset(x: x) }
                Rectangle().fill(.white).frame(width: 2, height: h + 8).offset(x: min(w - 2, source.time * k - 1), y: -4).shadow(radius: 1)
            }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if grip == nil { let x = v.startLocation.x; grip = abs(x - a) < 10 && abs(x - a) <= abs(x - b) ? .from : (abs(x - b) < 10 ? .to : .head) }
                let t = min(max(0, v.location.x / k), item.duration)
                source.pause(); source.seek(t)
                switch grip { case .from: editor.setUse(item.id, from: min(t, r.upperBound - 0.1), merging: true); case .to: editor.setUse(item.id, to: max(t, r.lowerBound + 0.1), merging: true); default: break }
            }.onEnded { _ in grip = nil })
        }.accessibilityLabel("使う範囲")
    }
}

/// 画面のところに重ねて出す、素材の下見
struct SourceView: View {
    let source: SourcePreview
    @Environment(Editor.self) private var editor
    @State private var photo: CGImage?
    var body: some View {
        if let m = editor.sourceItem {
            let r = m.useRange, long = r.upperBound - r.lowerBound
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Text("下見").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.onMark).padding(.horizontal, 7).frame(height: 19).background(Ink.mark, in: RoundedRectangle(cornerRadius: 4))
                    Text(m.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle).padding(.leading, 4)
                    if let d = m.createdAt, m.kind != .audio { Text(d, format: .dateTime.year().month().day().hour().minute()).font(.system(size: 11)).foregroundStyle(Ink.faint).lineLimit(1).padding(.leading, 4) }
                    Spacer()
                    IconButton(symbol: "chevron.up", name: "前の素材（↑）", size: 11) { editor.stepSource(-1) }
                    IconButton(symbol: "chevron.down", name: "次の素材（↓）", size: 11) { editor.stepSource(1) }
                    IconButton(symbol: m.isFavorite ? "heart.fill" : "heart", name: "お気に入り（F）", isOn: m.isFavorite, size: 12) { editor.toggleFavorite(m.id) }
                    IconButton(symbol: "xmark", name: "下見を閉じる（Esc）", size: 12) { editor.closePreview() }
                }.padding(.horizontal, 12).frame(height: 38)
                ZStack {
                    Color.black
                    switch m.kind {
                    case .video: PlayerSurface(player: source.player)
                    case .photo: if let photo { Image(decorative: photo, scale: 2).resizable().aspectRatio(contentMode: .fit) }
                    case .audio: Image(systemName: "waveform").font(.system(size: 54)).foregroundStyle(Color(hex: 0x7CC08A))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()).onTapGesture { source.toggle(r) }
                    .overlay(alignment: .bottom) { if let t = editor.toast { ToastView(text: t).padding(.horizontal, 20).padding(.bottom, 14) } }
                if m.kind != .photo {
                    RangeStrip(item: m, source: source).frame(height: 46).padding(.horizontal, 14).padding(.top, 12)
                    HStack(spacing: 6) {
                        Button { source.toggle(r) } label: { Image(systemName: source.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 13)).foregroundStyle(Ink.onMark).frame(width: 32, height: 26).background(Ink.mark, in: RoundedRectangle(cornerRadius: 6)) }.buttonStyle(.plain).help("再生（スペース）").accessibilityLabel(source.isPlaying ? "止める" : "再生")
                        Text(Self.clock(source.time)).font(.system(size: 12, weight: .medium).monospacedDigit()).lineLimit(1).fixedSize().frame(minWidth: 52, alignment: .leading)
                        Button("ここから") { editor.setUse(m.id, from: source.time) }.buttonStyle(QuietButton()).help("いまの位置から使う（I）")
                        Button("ここまで") { editor.setUse(m.id, to: source.time) }.buttonStyle(QuietButton()).help("いまの位置まで使う（O）")
                        if m.hasUseRange { Button("全体に戻す") { editor.clearUse(m.id) }.buttonStyle(QuietButton()) }
                        Spacer(minLength: 4)
                        Text("使う長さ \(String(format: "%.1f", long)) 秒").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(m.hasUseRange ? Ink.mark : Ink.dim).lineLimit(1)
                    }.padding(.horizontal, 14).padding(.top, 10)
                }
                HStack(spacing: 6) {
                    Button("再生位置に入れる") { editor.useSource(.playhead) }.buttonStyle(MarkButton()).help("メインの、再生位置に近い切れ目に入れます（Return）")
                    Button("最後に入れる") { editor.useSource(.last) }.buttonStyle(QuietButton()).help("Shift + Return")
                    if m.kind != .audio { Button("上に重ねる") { editor.useSource(.above) }.buttonStyle(QuietButton()).help("いまの映像の上に、別のトラックで重ねます") }
                    Spacer(minLength: 0)
                }.lineLimit(1).padding(.horizontal, 14).padding(.vertical, 10)
            }.background(Ink.panel)
                .task(id: m.path) { photo = m.kind == .photo ? await Task.detached(priority: .userInitiated) { ImageStore.load(m.path, maxPixel: 1800) }.value : nil }
        }
    }
    static func clock(_ t: Double) -> String { String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }
}

/// 長さと位置を変えずに、素材のどこを使うかをずらす
struct SlipStrip: View {
    let c: Clip, item: MediaItem
    @Environment(Editor.self) private var editor
    @State private var began: Double?
    var body: some View {
        let need = c.sourceLength(fps: editor.project.fps)
        VStack(alignment: .leading, spacing: 5) {
            HStack { Text("使う場面").font(.system(size: 12)).foregroundStyle(Ink.dim); Spacer(); Text("\(SourceView.clock(c.sourceStart)) から").font(.system(size: 11).monospacedDigit()).foregroundStyle(Ink.dim) }
            GeometryReader { g in
                let w = g.size.width, h = g.size.height, k = w / max(0.01, item.duration), a = c.sourceStart * k, long = max(6, need * k)
                ZStack(alignment: .topLeading) {
                    SourceStrip(item: item)
                    Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, a), height: h)
                    Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, w - a - long), height: h).offset(x: a + long)
                    RoundedRectangle(cornerRadius: 4).strokeBorder(Ink.mark, lineWidth: 2).frame(width: long, height: h).offset(x: min(a, w - long))
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 1).onChanged { v in
                    if began == nil {
                        began = c.sourceStart
                        editor.playback.pause()
                        if !c.range.contains(editor.playhead) { editor.playback.seek(c.start) }
                    }
                    guard let began, let now = editor.project.clip(c.id)?.sourceStart else { return }
                    editor.edit("使う場面", merging: true) { $0.slip(c.id, by: began + v.translation.width / k - now) }
                }.onEnded { _ in began = nil })
            }.frame(height: 34).help("枠を左右に動かすと、長さはそのままで、使う場面だけが変わります（Option + ← →）")
        }.accessibilityLabel("使う場面")
    }
}
