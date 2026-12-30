import SwiftUI

struct SoundPage: View {
    @Environment(Link.self) private var link
    var body: some View {
        HStack(spacing: 12) {
            ForEach(link.status.strips) { s in
                VStack(spacing: 12) {
                    Text(s.label).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center).frame(height: 40)
                    Text(decibels(link.strip(s, .decibels))).font(.title3.monospacedDigit().weight(.medium))
                    TallFader(place: Self.place(link.strip(s, .decibels)), unity: Self.place(0), name: "\(s.label)の音量", value: decibels(link.strip(s, .decibels))) { link.setStrip(s, .decibels, Self.level($0)) } reset: { link.setStrip(s, .decibels, 0) }
                    VStack(spacing: 2) {
                        Fader(value: link.strip(s, .balance), range: -1...1, center: 0, name: "\(s.label)の左右") { link.setStrip(s, .balance, $0) }.frame(height: 40)
                        Text(balance(link.strip(s, .balance))).font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
                    }
                    HStack(spacing: 8) { toggle(s, .mute, "消音", Ink.warn); toggle(s, .solo, "ソロ", Ink.mark) }.frame(height: 48)
                }.padding(14).frame(maxWidth: .infinity).background(Ink.panel, in: RoundedRectangle(cornerRadius: 12))
            }
            VStack(spacing: 12) {
                Text("全体").font(.subheadline.weight(.semibold)).frame(height: 40)
                Text(String(format: "%.0f%%", link.master * 100)).font(.title3.monospacedDigit().weight(.medium))
                TallFader(place: link.master / 2, unity: 0.5, name: "全体の音量", value: String(format: "%.0f%%", link.master * 100)) { link.setMaster($0 * 2) } reset: { link.setMaster(1) }
            }.padding(14).frame(maxWidth: .infinity).background(Ink.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
        }.padding(14)
    }
    /// よく使う 0 dB の近くを広く、下を狭くする
    static func place(_ db: Double) -> Double { db >= -12 ? 0.4 + (db + 12) / 24 * 0.6 : 0.4 * pow((db + 60) / 48, 1.5) }
    static func level(_ p: Double) -> Double { p >= 0.4 ? (p - 0.4) / 0.6 * 24 - 12 : pow(max(0, p) / 0.4, 1 / 1.5) * 48 - 60 }
    private func decibels(_ v: Double) -> String { v <= -59.9 ? "−∞" : String(format: "%+.1f dB", v) }
    private func balance(_ v: Double) -> String { abs(v) < 0.005 ? "中央" : String(format: "%@ %.0f", v < 0 ? "左" : "右", abs(v) * 100) }
    private func toggle(_ s: RemoteStrip, _ f: RemoteStrip.Field, _ label: String, _ color: Color) -> some View {
        let on = link.strip(s, f) > 0.5
        return Button { link.setStrip(s, f, on ? 0 : 1) } label: { Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(on ? Ink.onMark : Ink.text).frame(maxWidth: .infinity, maxHeight: .infinity).background(on ? color : Ink.raised, in: RoundedRectangle(cornerRadius: 10)) }
            .buttonStyle(.plain).accessibilityLabel("\(s.label)の\(label)").accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// 縦のフェーダー。位置は 0（下）から 1（上）。
private struct TallFader: View {
    let place: Double, unity: Double, name: String, value: String
    let set: (Double) -> Void
    let reset: () -> Void
    @State private var start: Double?
    var body: some View {
        GeometryReader { g in
            let h = g.size.height - 46, y = { (p: Double) in 23 + (1 - min(max(p, 0), 1)) * h }
            ZStack {
                Capsule().fill(Ink.line).frame(width: 8).position(x: g.size.width / 2, y: g.size.height / 2).frame(height: g.size.height)
                Capsule().fill(Ink.mark).frame(width: 8, height: max(0, g.size.height - y(place))).position(x: g.size.width / 2, y: (g.size.height + y(place)) / 2)
                Rectangle().fill(Ink.dim).frame(width: 44, height: 2).position(x: g.size.width / 2, y: y(unity))
                RoundedRectangle(cornerRadius: 8).fill(Ink.text).frame(width: min(78, g.size.width), height: 46).overlay(Rectangle().fill(Ink.canvas).frame(height: 3).padding(.horizontal, 10)).shadow(color: .black.opacity(0.4), radius: 3, y: 2).position(x: g.size.width / 2, y: y(place))
            }.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { v in let s = start ?? place; start = s; set(min(max(s - v.translation.height / h, 0), 1)) }.onEnded { _ in start = nil })
                .simultaneousGesture(TapGesture(count: 2).onEnded(reset))
        }
        .accessibilityElement().accessibilityLabel(name).accessibilityValue(value)
        .accessibilityAdjustableAction { set(min(max(place + ($0 == .increment ? 0.025 : -0.025), 0), 1)) }
    }
}
