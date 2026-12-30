import SwiftUI

struct ColorPage: View {
    @Environment(Link.self) private var link
    var body: some View {
        GeometryReader { g in
            if g.size.width > g.size.height {
                HStack(alignment: .top, spacing: 18) {
                    VStack(spacing: 14) { Monitor(); live(wheels).frame(height: g.size.height * 0.56) }.frame(width: g.size.width * 0.57)
                    VStack(alignment: .leading, spacing: 12) { header; live(ScrollView { VStack(spacing: 2) { dials } }.scrollBounceBehavior(.basedOnSize)) }
                }.padding(14)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Monitor().frame(height: g.size.height * 0.28)
                    header
                    live(wheels).frame(height: g.size.width * 0.42)
                    live(ScrollView { LazyVGrid(columns: [.init(spacing: 20), .init()], spacing: 4) { dials } }.scrollBounceBehavior(.basedOnSize))
                }.padding(14)
            }
        }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(link.status.color == nil ? "色を変えるクリップを選んでください" : link.status.target).font(.headline).foregroundStyle(link.status.color == nil ? Ink.dim : Ink.text).lineLimit(1)
            HStack(spacing: 8) {
                Button("今のカットを選ぶ") { link.run("markMain") }.buttonStyle(KeyStyle())
                Button("色をすべて戻す") { link.setColor(RemoteDial.ranges.mapValues { _ in 0 }) }.buttonStyle(KeyStyle()).disabled(link.status.color?.values.allSatisfy { $0 == 0 } ?? true)
            }.font(.subheadline.weight(.medium)).frame(height: 48)
        }
    }
    private func live(_ v: some View) -> some View { v.disabled(link.status.color == nil).opacity(link.status.color == nil ? 0.35 : 1) }
    private var dials: some View { ForEach(RemoteDial.basic + RemoteDial.texture) { DialRow(dial: $0) } }
    private var wheels: some View { HStack(spacing: 14) { ForEach(RemoteWheel.all) { WheelView(wheel: $0) } } }
}

/// 円の中で色の偏り、下のつまみで明るさを決める。指の位置へ飛ばず、動かした分だけ効く。
private struct WheelView: View {
    let wheel: RemoteWheel
    @Environment(Link.self) private var link
    @State private var start: RemoteWheel.Position?
    private var now: RemoteWheel.Position { wheel.position(Dictionary(uniqueKeysWithValues: wheel.keys.map { ($0, link.color($0)) })) }
    private static let ring: [Color] = [0, 300, 240, 180, 120, 60, 0].map { Color(hue: $0 / 360, saturation: 0.8, brightness: 0.9) }
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(wheel.label).font(.subheadline.weight(.semibold))
                Spacer()
                Button { link.setColor(wheel.values(.init())) } label: { Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 36).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(now == .init() ? Ink.faint : Ink.mark).accessibilityLabel("\(wheel.label)の色を戻す")
            }
            GeometryReader { g in
                let d = min(g.size.width, g.size.height), p = now
                ZStack {
                    Circle().fill(AngularGradient(colors: Self.ring, center: .center, startAngle: .degrees(-90), endAngle: .degrees(270))).opacity(0.65)
                    Circle().fill(RadialGradient(colors: [Ink.panel, Ink.panel.opacity(0)], center: .center, startRadius: d * 0.08, endRadius: d * 0.5))
                    Path { q in q.move(to: .init(x: d / 2, y: 0)); q.addLine(to: .init(x: d / 2, y: d)); q.move(to: .init(x: 0, y: d / 2)); q.addLine(to: .init(x: d, y: d / 2)) }.stroke(Ink.line, lineWidth: 1)
                    Circle().fill(.white).frame(width: 20, height: 20).overlay(Circle().strokeBorder(.black.opacity(0.5), lineWidth: 2)).position(x: d / 2 + p.x * d / 2, y: d / 2 - p.y * d / 2)
                }.frame(width: d, height: d).clipShape(Circle()).position(x: g.size.width / 2, y: g.size.height / 2).contentShape(Circle())
                    .gesture(DragGesture(minimumDistance: 1).onChanged { v in
                        let s = start ?? now; start = s
                        var q = s; q.x += v.translation.width / d; q.y -= v.translation.height / d
                        let n = hypot(q.x, q.y); if n > 1 { q.x /= n; q.y /= n }
                        link.setColor(wheel.values(q))
                    }.onEnded { _ in start = nil })
                    .simultaneousGesture(TapGesture(count: 2).onEnded { link.setColor(wheel.values(.init(level: now.level))) })
            }
            Fader(value: now.level, range: -0.5...0.5, center: 0, name: "\(wheel.label)の明るさ") { v in var q = now; q.level = v; link.setColor(wheel.values(q)) }.frame(height: 40)
            Text(signed(now.level)).font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
        }.padding(12).background(Ink.panel, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct DialRow: View {
    let dial: RemoteDial
    @Environment(Link.self) private var link
    var body: some View {
        HStack(spacing: 12) {
            Text(dial.label).font(.subheadline).foregroundStyle(link.color(dial.id) == 0 ? Ink.dim : Ink.text).frame(width: 92, alignment: .leading)
            Fader(value: link.color(dial.id), range: dial.low...1, center: 0, name: dial.label) { link.setColor([dial.id: $0]) }
            Text(signed(link.color(dial.id))).font(.subheadline.monospacedDigit()).foregroundStyle(Ink.dim).frame(width: 44, alignment: .trailing)
        }.frame(height: 44)
    }
}

/// 横のつまみ。触れた所へは飛ばず、動かした分だけ変わる。2 回押すと初期値に戻る。
struct Fader: View {
    let value: Double, range: ClosedRange<Double>, center: Double, name: String
    let set: (Double) -> Void
    @State private var start: Double?
    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 26, span = range.upperBound - range.lowerBound, at = { (v: Double) in 13 + (min(max(v, range.lowerBound), range.upperBound) - range.lowerBound) / span * w }
            ZStack(alignment: .leading) {
                Capsule().fill(Ink.line).frame(height: 6)
                Capsule().fill(Ink.mark).frame(width: abs(at(value) - at(center)), height: 6).offset(x: min(at(value), at(center)))
                Circle().fill(Ink.text).frame(width: 26, height: 26).shadow(color: .black.opacity(0.35), radius: 2, y: 1).offset(x: at(value) - 13)
            }.frame(maxHeight: .infinity).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { v in
                    let s = start ?? value; start = s
                    set(min(max(s + v.translation.width / w * span, range.lowerBound), range.upperBound))
                }.onEnded { _ in start = nil })
                .simultaneousGesture(TapGesture(count: 2).onEnded { set(center) })
        }
        .accessibilityElement().accessibilityLabel(name).accessibilityValue(String(format: "%.2f", value))
        .accessibilityAdjustableAction { set(min(max(value + ($0 == .increment ? 1 : -1) * (range.upperBound - range.lowerBound) / 40, range.lowerBound), range.upperBound)) }
    }
}

/// 百分率を符号つきで。0 には符号を付けない
private func signed(_ v: Double) -> String { let n = Int((v * 100).rounded()); return n > 0 ? "+\(n)" : "\(n)" }
