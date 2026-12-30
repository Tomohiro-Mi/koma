import AppKit
import KomaCore
import SwiftUI

/// 色の判断を邪魔しない無彩色の地に、編集用の色鉛筆（ダーマトグラフ）の黄で「いま選んでいるもの」だけを示す
enum Ink {
    static let canvas = Color(hex: 0x1B1C1E), panel = Color(hex: 0x26272A), raised = Color(hex: 0x313338), line = Color(hex: 0x3D3F45)
    static let text = Color(hex: 0xECECED), dim = Color(hex: 0xA5A7AD), faint = Color(hex: 0x74767C)
    static let mark = Color(hex: 0xFFB224), onMark = Color(hex: 0x201703)
    static let warn = Color(hex: 0xFF7A6B)
}

extension Color {
    init(hex: Int) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
    init(_ c: RGBA) { self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a) }
}
extension RGBA {
    init(_ c: Color) {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
        self.init(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent), Double(n.alphaComponent))
    }
}
extension NSColor { convenience init(hex: Int, alpha: Double = 1) { self.init(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha) } }

// MARK: - 部品

struct MarkButton: ButtonStyle {
    var wide = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.onMark).padding(.horizontal, 14).frame(height: 28)
            .frame(maxWidth: wide ? .infinity : nil)
            .background(Ink.mark.opacity(c.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 6)).opacity(isEnabled ? 1 : 0.4)
    }
}

struct QuietButton: ButtonStyle {
    var isOn = false
    var wide = false
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12)).foregroundStyle(isOn ? Ink.mark : Ink.text).padding(.horizontal, 9).frame(height: 26)
            .frame(maxWidth: wide ? .infinity : nil)
            .background(c.isPressed ? Ink.line : (hover || isOn ? Ink.raised : Ink.raised.opacity(0.55)), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle()).onHover { hover = $0 }.opacity(isEnabled ? 1 : 0.38)
    }
}

/// 絵だけのボタン。名前は help と読み上げで伝える。
struct IconButton: View {
    let symbol: String, name: String
    var isOn = false
    var size = 13.0
    var isEnabled = true
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium)).frame(width: 28, height: 26)
                .foregroundStyle(isOn ? Ink.mark : Ink.text).background(hover && isEnabled ? Ink.raised : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!isEnabled).opacity(isEnabled ? 1 : 0.35).onHover { hover = $0 }.help(name).accessibilityLabel(name)
    }
}

/// 数値の調整。名前をダブルクリックすると初期値に戻り、数字は直接打ち込める。
struct ValueRow: View {
    enum Style { case percent, degrees, number, seconds, times, signed }
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var initial = 0.0
    var style: Style = .percent
    var key: KeyState?

    struct KeyState { let isOn: Bool; let isHere: Bool; let toggle: () -> Void }

    private var scale: Double { style == .percent || style == .signed ? 100 : 1 }
    private var digits: Int { switch style { case .percent, .signed: 0; case .degrees: 1; default: 2 } }
    private var suffix: String { switch style { case .percent, .signed: "%"; case .degrees: "°"; case .seconds: "秒"; case .times: "倍"; case .number: "" } }

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 12)).foregroundStyle(abs(value - initial) > 0.0005 ? Ink.text : Ink.dim).lineLimit(1).minimumScaleFactor(0.8).frame(width: 74, alignment: .leading)
                .contentShape(Rectangle()).onTapGesture(count: 2) { value = initial }.help("ダブルクリックで初期値に戻す")
            Slider(value: $value, in: range).controlSize(.mini).tint(Ink.mark.opacity(0.9)).accessibilityLabel(label)
            NumberField(value: Binding(get: { value * scale }, set: { value = $0 / scale }), digits: digits, suffix: suffix, range: (range.lowerBound * scale)...(range.upperBound * scale)).frame(width: 52)
            if let key {
                Button(action: key.toggle) {
                    Image(systemName: key.isHere ? "diamond.fill" : (key.isOn ? "diamond.lefthalf.filled" : "diamond")).font(.system(size: 9)).foregroundStyle(key.isOn ? Ink.mark : Ink.faint).frame(width: 14, height: 18).contentShape(Rectangle())
                }.buttonStyle(.plain).help(key.isHere ? "この時点のキーフレームを消す" : "この時点にキーフレームを打つ").accessibilityLabel("\(label)のキーフレーム")
            }
        }.frame(height: 22)
    }
}

struct NumberField: View {
    @Binding var value: Double
    let digits: Int
    let suffix: String
    let range: ClosedRange<Double>
    @State private var text = ""
    @FocusState private var focused: Bool
    private var shown: String { String(format: "%.\(digits)f", value == 0 ? 0 : value) }
    var body: some View {
        TextField("", text: $text).textFieldStyle(.plain).font(.system(size: 11).monospacedDigit()).multilineTextAlignment(.trailing).focused($focused)
            .padding(.trailing, suffix.isEmpty ? 4 : 16).padding(.leading, 2).frame(height: 18)
            .overlay(alignment: .trailing) { Text(suffix).font(.system(size: 10)).foregroundStyle(Ink.faint).padding(.trailing, 3).allowsHitTesting(false) }
            .background(Ink.canvas.opacity(focused ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 3))
            .onAppear { text = shown }
            .onChange(of: value) { if !focused { text = shown } }
            .onSubmit(commit).onChange(of: focused) { if !focused { commit() } }
    }
    private func commit() {
        // 全角で打っても受け付ける
        let half = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        if let v = Double(half.filter { "0123456789.-".contains($0) }), v.isFinite, abs(v - value) > 0.0001 { value = min(max(v, range.lowerBound), range.upperBound) }
        text = shown
    }
}

/// 見出しで折りたためるまとまり
struct Group2<Content: View>: View {
    let title: String
    var isChanged = false
    var reset: (() -> Void)?
    @AppStorage private var open: Bool
    @ViewBuilder let content: Content
    init(_ title: String, open: Bool = true, isChanged: Bool = false, reset: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.isChanged = isChanged; self.reset = reset; self.content = content()
        _open = AppStorage(wrappedValue: open, "group." + title)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { open.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Ink.faint)
                        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text)
                        if isChanged { Circle().fill(Ink.mark).frame(width: 5, height: 5).accessibilityLabel("変更あり") }
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if isChanged, let reset { Button("戻す", action: reset).buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Ink.dim) }
            }.frame(height: 24)
            if open { content.padding(.leading, 2).padding(.bottom, 6) }
        }
        .padding(.horizontal, 12).padding(.vertical, 3)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.canvas).frame(height: 1) }
    }
}

struct PickRow<T: Hashable>: View {
    let label: String
    @Binding var value: T
    let options: [(T, String)]
    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 12)).foregroundStyle(Ink.dim).frame(width: 74, alignment: .leading)
            Picker("", selection: $value) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden().controlSize(.small).accessibilityLabel(label)
            Spacer(minLength: 0)
        }.frame(height: 24)
    }
}

struct ColorRow: View {
    let label: String
    @Binding var value: RGBA
    static let quick = ["#FFFFFF", "#17181B", "#FFC22E", "#FF5D52", "#FF7FAE", "#4CC3FF", "#5BE3B0", "#8B6CFF"]
    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 12)).foregroundStyle(Ink.dim).frame(width: 74, alignment: .leading)
            ForEach(Self.quick, id: \.self) { h in
                Button { value = RGBA(hex: h).with(alpha: max(0.05, value.a)) } label: { Circle().fill(Color(RGBA(hex: h))).overlay(Circle().strokeBorder(.white.opacity(0.25))).frame(width: 14, height: 14) }.buttonStyle(.plain).accessibilityLabel("色 \(h)")
            }
            Spacer(minLength: 0)
            ColorPicker("", selection: Binding(get: { Color(value) }, set: { value = RGBA($0) }), supportsOpacity: true).labelsHidden().controlSize(.small).accessibilityLabel(label)
        }.frame(height: 24)
    }
}

/// 縦に送る欄。中身の幅を、スクロールバーの有無に関係なく一定に保つ。
/// 幅で高さが変わる中身では、バーが出たり消えたりを繰り返して、配置が決まらなくなることがあるため。
struct SteadyScroll<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        GeometryReader { g in
            let bar = NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            ScrollView { content.frame(width: max(0, g.size.width - bar), alignment: .top) }
        }
    }
}

/// 折り返して並べる小さな選択肢
struct Chips<T: Hashable>: View {
    let options: [(T, String)]
    let selected: T
    let pick: (T) -> Void
    var body: some View {
        FlowLayout(spacing: 5) { ForEach(options, id: \.0) { o in Button(o.1) { pick(o.0) }.buttonStyle(ChipStyle(isOn: o.0 == selected)) } }
    }
}
struct ChipStyle: ButtonStyle {
    let isOn: Bool
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 11, weight: isOn ? .semibold : .regular)).foregroundStyle(isOn ? Ink.onMark : Ink.text).padding(.horizontal, 8).frame(height: 22)
            .background(isOn ? Ink.mark : Ink.raised.opacity(c.isPressed ? 1 : 0.8), in: Capsule())
    }
}

struct FlowLayout: Layout {
    var spacing = 6.0
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(proposal.width ?? 300, subviews).1 }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (p, v) in zip(arrange(bounds.width, subviews).0, subviews) { v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }
    private func arrange(_ width: Double, _ views: Subviews) -> ([CGPoint], CGSize) {
        var x = 0.0, y = 0.0, row = 0.0, out: [CGPoint] = []
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            out.append(CGPoint(x: x, y: y)); x += s.width + spacing; row = max(row, s.height)
        }
        return (out, CGSize(width: width, height: y + row))
    }
}

extension NSSavePanel {
    /// 選ばれた場所。やめたときは nil。
    @MainActor func ask() -> URL? { askAll().first }
    @MainActor func askAll() -> [URL] {
        #if DEBUG
        if !TestDriver.answers.isEmpty { return [TestDriver.answers.removeFirst()] }
        // 自動操作中に予定外のモーダルパネルがユーザーの画面を占有しないようにする。
        if TestDriver.shared != nil { return [] }
        #endif
        guard runModal() == .OK else { return [] }
        return (self as? NSOpenPanel)?.urls ?? url.map { [$0] } ?? []
    }
}
