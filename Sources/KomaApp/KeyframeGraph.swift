import KomaCore
import SwiftUI

/// グラフの横軸はクリップ内の時間、縦軸は右パネルの各スライダーと同じ範囲。
struct KeyframeGraph: View {
    let clip: Clip
    let audioOnly: Bool
    @Environment(Editor.self) private var editor
    @State private var chosen: AnimProperty?
    @State private var dragging: Int?
    @State private var fitValues = true
    @State private var heldRange: ClosedRange<Double>?

    private var available: [AnimProperty] {
        if audioOnly { return [.volume] }
        var list: [AnimProperty] = []
        if clip.graphic != nil { list.append(.draw) }
        if clip.scene != nil { list += [.orbit, .tilt, .distance, .lightAngle] }
        list += [.x, .y, .scale, .rotation, .opacity, .blur]
        if editor.project.mediaItem(for: clip)?.hasAudio == true { list.append(.volume) }
        return list
    }
    private var property: AnimProperty {
        if let chosen, available.contains(chosen) { return chosen }
        return available.first(where: clip.hasKeyframes) ?? available.first ?? .x
    }
    private var keys: [Keyframe] { clip.keyframes[property.rawValue] ?? [] }
    private var last: Int { max(0, clip.duration - 1) }
    private var local: Int { (editor.playhead - clip.start).clamped(to: 0...last) }
    private var plotRange: ClosedRange<Double> {
        if let heldRange { return heldRange }
        return fitValues ? KeyframeMath.plotRange(keys, through: last, limits: limits) : limits
    }
    private var limits: ClosedRange<Double> {
        switch property {
        case .x, .y: -1...1
        case .scale: 0.05...4
        case .rotation: -180...180
        case .volume: 0...3
        case .orbit: -720...720
        case .tilt: -89...89
        case .distance: 1.2...16
        case .lightAngle: -360...360
        default: 0...1
        }
    }
    private var activeEnd: Keyframe? {
        let candidates = keys.dropFirst()
        return candidates.first { $0.time >= local } ?? candidates.last
    }

    var body: some View {
        Group2("キーフレームのグラフ", open: false) {
            VStack(alignment: .leading, spacing: 7) {
                if !audioOnly {
                    PickRow(label: "項目", value: Binding(get: { property }, set: { chosen = $0 }),
                            options: available.map { ($0, $0.label + (clip.hasKeyframes($0) ? " ◆" : "")) })
                }
                HStack {
                    Text("\(local) f").monospacedDigit()
                    Text(property.label + String(format: "  %.2f", clip.value(property, atLocal: Double(local)))).monospacedDigit()
                    Spacer()
                    Button(keys.contains { $0.time == local } ? "キーを消す" : "キーを打つ") {
                        let t = local, p = property, exists = keys.contains { $0.time == t }
                        editor.change("キーを編集", merging: false) { c in
                            if exists { c.removeKeyframe(p, at: t) }
                            else { c.setKeyframe(p, at: t, value: c.value(p, atLocal: Double(t))) }
                        }
                    }.buttonStyle(QuietButton())
                }.font(.system(size: 11))
                let scale = plotRange
                HStack {
                    Button { fitValues.toggle() } label: {
                        Label(fitValues ? "キーに合わせる" : "全範囲", systemImage: "arrow.up.and.down")
                    }.buttonStyle(.plain).foregroundStyle(fitValues ? Ink.mark : Ink.dim)
                        .help("縦軸を値に合わせて拡大するか、設定できる値の全範囲にします")
                    Spacer()
                    Text(String(format: "%.2f 〜 %.2f", scale.lowerBound, scale.upperBound))
                        .monospacedDigit().foregroundStyle(Ink.dim)
                }.font(.system(size: 11))
                GeometryReader { geo in
                    Canvas { gc, size in graph(&gc, size: size, bounds: scale) }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { drag($0, size: geo.size, bounds: scale) }
                            .onEnded { _ in dragging = nil; heldRange = nil })
                }.frame(height: 112).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 5)).clipped()
                Text("空白で追加。左右で時刻、上下で値を調整。")
                    .font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                if let key = activeEnd {
                    PickRow(label: "\(key.time) f へ", value: Binding(get: { key.bezier != nil ? "custom" : key.easing.rawValue },
                        set: { raw in
                            update(key.time, merge: false) { k in
                                k.bezier = raw == "custom" ? BezierTiming() : nil
                                if let easing = Easing(rawValue: raw) { k.easing = easing }
                            }
                        }), options: Easing.allCases.map { ($0.rawValue, $0.label) } + [("custom", "ベジェ曲線")])
                    if let timing = key.bezier {
                        TimingHandles(timing: timing) { value in update(key.time, merge: true) { $0.bezier = value } }
                            .id(key.time)
                        Text("両端のハンドルで加速と減速を調整します。").font(.system(size: 11)).foregroundStyle(Ink.dim)
                    }
                }
            }
        }.onChange(of: clip.id) { chosen = nil; dragging = nil; heldRange = nil }
    }

    private func update(_ time: Int, merge: Bool, body: (inout Keyframe) -> Void) {
        let name = property.rawValue
        editor.change("補間曲線", merging: merge) { c in
            guard var list = c.keyframes[name], let i = list.firstIndex(where: { $0.time == time }) else { return }
            list[i].section = nil; body(&list[i]); c.keyframes[name] = list
        }
    }
    private func point(_ t: Double, _ v: Double, _ size: CGSize, _ bounds: ClosedRange<Double>) -> CGPoint {
        CGPoint(x: 8 + t / Double(max(1, last)) * (size.width-16),
                y: 8 + (bounds.upperBound - v) / (bounds.upperBound - bounds.lowerBound) * (size.height-16))
    }
    private func graph(_ gc: inout GraphicsContext, size: CGSize, bounds: ClosedRange<Double>) {
        grid(&gc, size)
        var line = Path()
        let p = property, list = keys
        for i in 0...180 {
            let t = Double(i * last) / 180
            let pt = point(t, KeyframeMath.value(list, at: t) ?? clip.baseValue(p), size, bounds)
            if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
        }
        gc.stroke(line, with: .color(Ink.mark), lineWidth: 1.8)
        let x = point(Double(local), 0, size, bounds).x
        gc.fill(Path(CGRect(x: x, y: 3, width: 1, height: size.height-6)), with: .color(.white.opacity(0.55)))
        for k in list where (0...last).contains(k.time) {
            let p = point(Double(k.time), k.value, size, bounds)
            let circle = Path(ellipseIn: CGRect(x: p.x-4, y: p.y-4, width: 8, height: 8))
            gc.fill(circle, with: .color(k.time == local ? Ink.mark : Ink.text))
            gc.stroke(circle, with: .color(Ink.canvas), lineWidth: 1)
        }
    }
    private func drag(_ event: DragGesture.Value, size: CGSize, bounds: ClosedRange<Double>) {
        let current = event.location, p = property
        let time = Int(((current.x-8) / max(1, size.width-16) * Double(last)).rounded()).clamped(to: 0...last)
        let value = (bounds.upperBound - (current.y-8) / max(1, size.height-16) * (bounds.upperBound-bounds.lowerBound)).clamped(to: bounds)
        if dragging == nil {
            heldRange = bounds
            let start = event.startLocation
            func distance(_ k: Keyframe) -> CGFloat {
                let center = point(Double(k.time), k.value, size, bounds)
                return hypot(center.x-start.x, center.y-start.y)
            }
            if let k = keys.filter({ (0...last).contains($0.time) }).min(by: { distance($0) < distance($1) }), distance(k) < 10 {
                dragging = k.time
                editor.playback.seek(clip.start + k.time)
                return
            }
            editor.change("グラフでキーを追加", merging: false) { $0.setKeyframe(p, at: time, value: value) }
            dragging = time
        } else if let from = dragging {
            var result = from
            editor.change("グラフでキーを移動") { c in
                guard let i = c.keyframes[p.rawValue]?.firstIndex(where: { $0.time == from }) else { return }
                c.moveKey(p, from: from, to: time, value: value)
                result = c.keyframes[p.rawValue]?[i].time ?? from
            }
            dragging = result
        }
        editor.playback.seek(clip.start + (dragging ?? time))
    }
}

private func grid(_ gc: inout GraphicsContext, _ size: CGSize) {
    var grid = Path()
    for i in 0...4 {
        let x = 8 + Double(i)*(size.width-16)/4, y = 8 + Double(i)*(size.height-16)/4
        grid.move(to: CGPoint(x: x, y: 8)); grid.addLine(to: CGPoint(x: x, y: size.height-8))
        grid.move(to: CGPoint(x: 8, y: y)); grid.addLine(to: CGPoint(x: size.width-8, y: y))
    }
    gc.stroke(grid, with: .color(Ink.line.opacity(0.7)), lineWidth: 0.7)
}

private struct TimingHandles: View {
    let timing: BezierTiming
    let apply: (BezierTiming) -> Void
    @State private var isFirst: Bool?

    private func point(_ x: Double, _ y: Double, _ size: CGSize) -> CGPoint {
        CGPoint(x: 8+x*(size.width-16), y: 8+(1.5-y)*0.5*(size.height-16))
    }
    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let a = point(timing.x1, timing.y1, size), b = point(timing.x2, timing.y2, size)
            Canvas { gc, size in
                grid(&gc, size)
                let origin = point(0, 0, size), end = point(1, 1, size)
                var handles = Path()
                handles.move(to: origin); handles.addLine(to: a)
                handles.move(to: end); handles.addLine(to: b)
                gc.stroke(handles, with: .color(Ink.dim), lineWidth: 1)
                var path = Path()
                path.move(to: origin); path.addCurve(to: end, control1: a, control2: b)
                gc.stroke(path, with: .color(Ink.mark), lineWidth: 2)
                for pt in [a, b] {
                    gc.fill(Path(ellipseIn: CGRect(x: pt.x-5, y: pt.y-5, width: 10, height: 10)), with: .color(Ink.text))
                }
            }.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { e in
                let p = e.location
                if isFirst == nil { isFirst = hypot(p.x-a.x, p.y-a.y) <= hypot(p.x-b.x, p.y-b.y) }
                let x = ((p.x-8) / max(1, size.width-16)).clamped(to: 0...1)
                let y = (1.5 - 2*(p.y-8) / max(1, size.height-16)).clamped(to: -0.5...1.5)
                var t = timing
                if isFirst == true { t.x1 = x; t.y1 = y } else { t.x2 = x; t.y2 = y }
                apply(t)
            }.onEnded { _ in isFirst = nil })
        }.frame(height: 108).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 5))
    }
}
