import KomaCore
import KomaRender
import SwiftUI

/// クリップ同士の色を自動でそろえる
struct MatchSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    @State private var isChoosing = false
    var body: some View {
        let ids = editor.selection
        Group2("色合わせ", isChanged: c.colorMatch != nil, reset: { editor.removeMatch(ids) }) {
            VStack(alignment: .leading, spacing: 6) {
                if let m = c.colorMatch {
                    Text(m.source.isEmpty ? "全体の色にそろえています。" : "「\(m.source)」の色に合わせています。").font(.system(size: 11)).foregroundStyle(Ink.dim).lineLimit(2)
                    ValueRow(label: "強さ", value: Binding(get: { editor.selectedClips.first?.colorMatch?.amount ?? 1 }, set: { v in editor.change("色合わせの強さ") { $0.colorMatch?.amount = v } }), range: 0...1, initial: 1)
                } else {
                    Text("明るさと色かぶりを、ほかのクリップに合わせます。").font(.system(size: 11)).foregroundStyle(Ink.dim)
                }
                HStack(spacing: 6) {
                    Button("前に合わせる") { neighbor(-1) }.buttonStyle(QuietButton(wide: true))
                    Button("次に合わせる") { neighbor(1) }.buttonStyle(QuietButton(wide: true))
                    Button("選ぶ") { isChoosing = true }.buttonStyle(QuietButton(isOn: isChoosing))
                        .popover(isPresented: $isChoosing, arrowEdge: .leading) { MatchChooser { r in isChoosing = false; editor.matchColors(ids, to: r) }.environment(editor) }
                }
                if editor.single != nil { Button("メイン全体をこの色に寄せる") { editor.matchColors(to: c.id) }.buttonStyle(QuietButton(wide: true)) }
            }
        }
    }
    /// 選んだまとまりのすぐ前か後ろにある、写真か動画
    private func neighbor(_ d: Int) {
        let ids = editor.selection
        guard let l = editor.project.locate(c.id) else { return }
        let list = editor.project.tracks[l.track].clips
        guard let edge = d < 0 ? list.firstIndex(where: { ids.contains($0.id) }) : list.lastIndex(where: { ids.contains($0.id) }) else { return }
        let rest = d < 0 ? Array(list[..<edge].reversed()) : Array(list[(edge + 1)...])
        guard let r = rest.first(where: { editor.project.mediaItem(for: $0) != nil }) else { editor.toast = d < 0 ? "前に写真や動画がありません" : "次に写真や動画がありません"; return }
        editor.matchColors(ids, to: r.id)
    }
}

/// 基準にするクリップを絵で選ぶ
private struct MatchChooser: View {
    let pick: (UUID) -> Void
    @Environment(Editor.self) private var editor
    var body: some View {
        let list = (editor.project.mainTrack?.clips ?? []).filter { editor.project.mediaItem(for: $0) != nil && !editor.selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 8) {
            Text(list.isEmpty ? "メイントラックに、ほかの写真や動画がありません。" : "どのクリップの色に合わせますか").font(.system(size: 12, weight: .semibold))
            SteadyScroll {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(104), spacing: 6), count: 3), spacing: 6) {
                    ForEach(list) { c in
                        if let m = editor.project.mediaItem(for: c) {
                            Button { pick(c.id) } label: { MediaThumb(item: m, time: m.kind == .video ? c.sourceTime(atLocal: Double(c.duration) / 2, fps: editor.project.fps) : nil).frame(width: 104, height: 60).clipShape(RoundedRectangle(cornerRadius: 4)) }
                                .buttonStyle(.plain).help(c.name).accessibilityLabel(c.name)
                        }
                    }
                }
            }.frame(height: min(320, Double((list.count + 2) / 3) * 66))
        }.padding(12).frame(width: 370).background(Ink.panel).foregroundStyle(Ink.text)
    }
}

// MARK: フィルム

/// フィルムで撮って焼き付けたような色と質感
struct FilmSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    private func row(_ label: String, _ p: WritableKeyPath<FilmLook, Double>, _ initial: Double) -> some View {
        ValueRow(label: label, value: Binding(get: { editor.selectedClips.first?.film?[keyPath: p] ?? initial }, set: { v in editor.change("フィルムの\(label)") { $0.film?[keyPath: p] = v } }), range: 0...1, initial: initial)
    }
    var body: some View {
        let stock = Films.stock(c.film?.stock)
        Group2("フィルム") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Button(stock?.label ?? "選ぶ") { editor.tab = .filters; editor.showsFilms = true }.buttonStyle(QuietButton(wide: true))
                    if c.film != nil { Button("外す") { editor.change("フィルムを外す", merging: false) { $0.film = nil } }.buttonStyle(QuietButton()) }
                }
                if let f = c.film, let stock {
                    Text(stock.note + "。").font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                    Text("仕上げ").font(.system(size: 12)).foregroundStyle(Ink.dim)
                    Chips(options: Films.prints.map { ($0.id, $0.label) }, selected: f.print) { id in editor.change("フィルムの仕上げ", merging: false) { $0.film?.print = id } }
                    VStack(spacing: 3) {
                        row("色の強さ", \.amount, 1)
                        row("粒子", \.grain, stock.grain)
                        row("粒の大きさ", \.grainSize, stock.grainSize)
                        row("赤いにじみ", \.halation, stock.halation)
                        row("揺れ", \.weave, stock.weave)
                        row("ちらつき", \.flicker, stock.flicker)
                    }
                    if f != FilmLook(stock) { Button("このフィルムの初期値に戻す") { editor.change("フィルムを初期値に戻す", merging: false) { $0.film = FilmLook(stock) } }.buttonStyle(QuietButton(wide: true)) }
                    if editor.single != nil { Button("メイン全体に同じフィルムをかける") { editor.edit("フィルムをまとめて") { $0.applyFilm(f) }; editor.toast = "メインの写真と動画すべてに「\(stock.label)」をかけました" }.buttonStyle(QuietButton(wide: true)) }
                }
            }
        }
    }
}

// MARK: トーンカーブ

struct CurveSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    @State private var channel = ToneCurves.Channel.all
    @State private var bars: [Double] = []
    static func tint(_ c: ToneCurves.Channel) -> Color { switch c { case .all: Ink.text; case .red: Color(hex: 0xFF6F63); case .green: Color(hex: 0x6FCB87); case .blue: Color(hex: 0x6AA7FF) } }
    private struct Source: Hashable { let media: UUID?, start: Double, look: ColorAdjust, channel: ToneCurves.Channel }

    var body: some View {
        let curves = c.color.curves
        var before = c.look(); let _ = { before.curves = ToneCurves(); before.bands = ColorBands(); before.hue = 0; before.fade = 0 }()
        Group2("トーンカーブ", open: false, isChanged: !curves.isIdentity, reset: { editor.change("カーブを戻す", merging: false) { $0.color.curves = ToneCurves() } }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    ForEach(ToneCurves.Channel.allCases, id: \.self) { k in
                        Button { channel = k } label: { HStack(spacing: 4) { if k != .all { Circle().fill(channel == k ? Ink.onMark : Self.tint(k)).frame(width: 6, height: 6) }; Text(k.label) } }
                            .buttonStyle(ChipStyle(isOn: channel == k)).overlay(alignment: .topTrailing) { if !curves[k].isIdentity { Circle().fill(Ink.mark).frame(width: 5, height: 5).offset(x: 1, y: -1) } }
                    }
                    Spacer(minLength: 0)
                    if !curves[channel].isIdentity { Button("まっすぐに") { editor.change("カーブを戻す", merging: false) { $0.color.curves[channel] = ToneCurve() } }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Ink.dim) }
                }
                CurveEditor(curve: editor.bind("トーンカーブ", \.color.curves[channel], ToneCurve()), tint: Self.tint(channel), bars: bars)
                Text("押した所に点ができます。点はダブルクリックか、枠の外へ引くと消えます。").font(.system(size: 10)).foregroundStyle(Ink.faint).fixedSize(horizontal: false, vertical: true)
                Chips(options: ColorPresets.curves.map { ($0.id, $0.label) }, selected: ColorPresets.curves.first { $0.curves == curves }?.id ?? "") { id in
                    if let p = ColorPresets.curves.first(where: { $0.id == id }) { editor.change("カーブのひな形", merging: false) { $0.color.curves = p.curves } }
                }
            }
        }
        .task(id: Source(media: c.mediaID, start: c.sourceStart, look: before, channel: channel)) {
            guard let m = editor.project.mediaItem(for: c) else { bars = []; return }
            let clip = c, fps = editor.project.fps, k = channel, look = before
            bars = await Task.detached(priority: .userInitiated) { () -> [Double] in Self.histogram(await ColorSampler.pixels(clip, m, fps: fps, side: 80), look, k) }.value
        }
    }

    /// カーブを通す前の明るさの分布。0…1 にそろえて返す。
    nonisolated private static func histogram(_ p: [ColorMath.RGB], _ look: ColorAdjust, _ k: ToneCurves.Channel) -> [Double] {
        guard !p.isEmpty else { return [] }
        let math = ColorMath(look), n = 64
        var count = [Double](repeating: 0, count: n)
        for x in p {
            let y = math(x), v: Float = switch k { case .all: ColorMath.luma(y); case .red: y.x; case .green: y.y; case .blue: y.z }
            count[min(n - 1, Int(v * Float(n)))] += 1
        }
        let soft = count.indices.map { i in (count[max(0, i - 1)] + count[i] * 2 + count[min(n - 1, i + 1)]) / 4 }
        // 一部だけが突き出ても、ほかの所が見えるように平方根で縮める
        let top = max(1, soft.max()!)
        return soft.map { ($0 / top).squareRoot() }
    }
}

/// 点をつかんで曲げる枠
struct CurveEditor: View {
    @Binding var curve: ToneCurve
    let tint: Color
    let bars: [Double]
    @State private var grab: Grab?
    private struct Grab { let base: ToneCurve, index: Int }
    /// 直前に押して足した点。続けて2回押したときに、すぐ消してしまわないようにする。
    @State private var added = Date.distantPast
    private let reach = 11.0

    /// 端の点が欠けないよう、枠の内側に余白を取る
    private static let pad = 7.0
    private struct Plot {
        let size: CGSize
        var w: Double { max(1, size.width - pad * 2) }
        var h: Double { max(1, size.height - pad * 2) }
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: pad + x * w, y: pad + (1 - y) * h) }
        func value(_ p: CGPoint) -> ToneCurve.Point { .init((p.x - pad) / w, 1 - (p.y - pad) / h) }
    }

    var body: some View {
        GeometryReader { g in
            let plot = Plot(size: g.size)
            Canvas { x, _ in
                if bars.count > 1 {
                    let hill = Path { p in
                        p.move(to: plot.point(0, 0))
                        for (i, b) in bars.enumerated() { p.addLine(to: plot.point(Double(i) / Double(bars.count - 1), b * 0.86)) }
                        p.addLine(to: plot.point(1, 0)); p.closeSubpath()
                    }
                    x.fill(hill, with: .color(Ink.raised))
                }
                let grid = Path { p in for i in 0...4 { let k = Double(i) / 4; p.move(to: plot.point(k, 0)); p.addLine(to: plot.point(k, 1)); p.move(to: plot.point(0, k)); p.addLine(to: plot.point(1, k)) } }
                x.stroke(grid, with: .color(Ink.line.opacity(0.7)), lineWidth: 0.5)
                x.stroke(Path { $0.move(to: plot.point(0, 0)); $0.addLine(to: plot.point(1, 1)) }, with: .color(Ink.faint.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                let f = curve.sampler()
                x.stroke(Path { p in for i in 0...120 { let k = Double(i) / 120, q = plot.point(k, f(k)); i == 0 ? p.move(to: q) : p.addLine(to: q) } }, with: .color(tint), lineWidth: 1.75)
                for (i, p) in curve.shown.enumerated() {
                    let q = plot.point(p.x, p.y), dot = Path(ellipseIn: CGRect(x: q.x - 4.5, y: q.y - 4.5, width: 9, height: 9)), isHeld = grab?.index == i
                    x.fill(dot, with: .color(isHeld ? Ink.mark : Ink.canvas)); x.stroke(dot, with: .color(isHeld ? Ink.mark : tint), lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag($0, plot) }.onEnded { _ in grab = nil })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { v in
                guard Date().timeIntervalSince(added) > 0.6, let i = nearest(v.location, plot) else { return }
                var c = curve; c.remove(i); curve = c
            })
        }
        .frame(height: 196).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 4))
        .accessibilityLabel("トーンカーブ").accessibilityValue("点が \(curve.shown.count) 個")
    }

    private func nearest(_ p: CGPoint, _ plot: Plot) -> Int? {
        let d = curve.shown.map { let q = plot.point($0.x, $0.y); return hypot(q.x - p.x, q.y - p.y) }
        return d.indices.min { d[$0] < d[$1] }.flatMap { d[$0] < reach ? $0 : nil }
    }
    private func drag(_ v: DragGesture.Value, _ plot: Plot) {
        let to = plot.value(v.location)
        if grab == nil {
            if let i = nearest(v.startLocation, plot) { grab = Grab(base: curve, index: i) } else {
                // 線の近くを押したときは形を変えずに点だけ足し、離れた所ならそこまで曲げる
                var c = curve
                let on = c.sampler()(to.x)
                guard let i = c.insert(abs(on - to.y) * plot.h < reach ? .init(to.x, on) : to) else { return }
                added = Date(); curve = c; grab = Grab(base: c, index: i)
            }
            return
        }
        guard let g = grab, hypot(v.translation.width, v.translation.height) > 1.5 else { return }
        var c = g.base
        let isOut = !CGRect(origin: .zero, size: plot.size).insetBy(dx: -20, dy: -20).contains(v.location)
        if isOut, g.index > 0, g.index < c.shown.count - 1 { c.remove(g.index) } else { c.move(g.index, to: to) }
        if c != curve { curve = c }
    }
}

// MARK: 特定の色だけ

struct BandSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    private static func paint(_ h: Double, _ s: Double = 0.72, _ b: Double = 0.9) -> Color { Color(hue: (h + 360).truncatingRemainder(dividingBy: 360) / 360, saturation: s, brightness: b) }
    var body: some View {
        let bands = c.color.bands, now = editor.band
        Group2("特定の色だけ", open: false, isChanged: !bands.isIdentity, reset: { editor.change("色ごとの調整を戻す", merging: false) { $0.color.bands = ColorBands() } }) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    ForEach(ColorBand.allCases) { b in
                        Button { editor.band = b } label: {
                            VStack(spacing: 4) {
                                Circle().fill(Self.paint(b.center)).frame(width: 18, height: 18).padding(3).overlay(Circle().strokeBorder(b == now ? Ink.mark : .clear, lineWidth: 2))
                                    .overlay(alignment: .topTrailing) { if bands[b] != .init() { Circle().fill(Ink.mark).frame(width: 6, height: 6).overlay(Circle().stroke(Ink.panel, lineWidth: 1)) } }
                                Text(b.label).font(.system(size: 10)).foregroundStyle(b == now ? Ink.text : Ink.dim)
                            }.frame(maxWidth: .infinity).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(b.label).accessibilityAddTraits(b == now ? .isSelected : [])
                    }
                    IconButton(symbol: "eyedropper", name: "画面から色を選ぶ", isOn: editor.isPickingColor) { editor.isPickingColor ? editor.isPickingColor = false : editor.startPicking() }
                }
                row("色合い", \.hue, (0...4).map { Self.paint(now.center + Double($0 - 2) * 15) })
                row("鮮やかさ", \.saturation, [Self.paint(now.center, 0, 0.6), Self.paint(now.center, 0.95, 0.9)])
                row("明るさ", \.lightness, [Self.paint(now.center, 0.8, 0.15), Self.paint(now.center, 0.6, 0.6), Self.paint(now.center, 0.35, 1)])
                Chips(options: ColorPresets.bands.map { ($0.id, $0.label) }, selected: ColorPresets.bands.first { $0.bands == bands }?.id ?? "") { id in
                    if let p = ColorPresets.bands.first(where: { $0.id == id }) { editor.change("色ごとのひな形", merging: false) { $0.color.bands = p.bands } }
                }.padding(.top, 4)
            }
        }
    }
    private func row(_ label: String, _ p: WritableKeyPath<ColorBands.Shift, Double>, _ ramp: [Color]) -> some View {
        VStack(spacing: 0) {
            ValueRow(label: label, value: editor.bind("\(editor.band.label)の\(label)", (\Clip.color.bands[editor.band]).appending(path: p), 0), range: -1...1, style: .signed)
            // つまみをどちらへ動かすと何色になるか
            LinearGradient(colors: ramp, startPoint: .leading, endPoint: .trailing).frame(height: 3).clipShape(Capsule()).padding(.leading, 84).padding(.trailing, 62)
        }
    }
}
