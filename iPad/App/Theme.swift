import SwiftUI

/// Mac の Koma と同じ、色の判断を邪魔しない無彩色の地と、選んでいるものだけを示す黄
enum Ink {
    static let canvas = Color(hex: 0x1B1C1E), panel = Color(hex: 0x26272A), raised = Color(hex: 0x34363B), line = Color(hex: 0x45474E)
    static let text = Color(hex: 0xECECED), dim = Color(hex: 0xA9ABB1), faint = Color(hex: 0x74767C)
    static let mark = Color(hex: 0xFFB224), onMark = Color(hex: 0x201703), warn = Color(hex: 0xFF7A6B), good = Color(hex: 0x66D19E)
}
extension Color {
    init(hex: Int) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
}

/// 手元を見なくても押せる大きさのボタン
struct KeyStyle: ButtonStyle {
    var isOn = false, isStrong = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.foregroundStyle(isStrong ? Ink.onMark : isOn ? Ink.mark : Ink.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isStrong ? Ink.mark : Ink.raised, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(isOn && !isStrong ? Ink.mark : .clear, lineWidth: 1.5))
            .brightness(c.isPressed ? 0.12 : 0).scaleEffect(c.isPressed ? 0.965 : 1).opacity(isEnabled ? 1 : 0.4)
            .animation(.snappy(duration: 0.12), value: c.isPressed).contentShape(Rectangle())
    }
}

/// 絵だけのボタン
struct Tap: View {
    let symbol, name: String
    var isEnabled = true
    let action: () -> Void
    init(_ symbol: String, _ name: String, isEnabled: Bool = true, action: @escaping () -> Void) { self.symbol = symbol; self.name = name; self.isEnabled = isEnabled; self.action = action }
    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(width: 46, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(isEnabled ? Ink.text : Ink.faint).disabled(!isEnabled).accessibilityLabel(name)
    }
}

/// 押している間くり返すボタン（1 コマ送りなど）
struct RepeatKey: View {
    let symbol, name: String
    let action: () -> Void
    @State private var work: Task<Void, Never>?
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(Ink.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.raised, in: RoundedRectangle(cornerRadius: 11))
            .brightness(work != nil ? 0.12 : 0).opacity(isEnabled ? 1 : 0.4).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
                guard work == nil else { return }
                action()
                work = Task { try? await Task.sleep(for: .milliseconds(380)); while !Task.isCancelled { action(); try? await Task.sleep(for: .milliseconds(70)) } }
            }.onEnded { _ in stop() })
            .onChange(of: isEnabled) { if !isEnabled { stop() } }.onDisappear(perform: stop)
            .accessibilityElement().accessibilityLabel(name).accessibilityAddTraits(.isButton).accessibilityAction { action() }
    }
    private func stop() { work?.cancel(); work = nil }
}

/// 操作の名前に合う絵
func commandSymbol(_ id: String) -> String {
    let map = ["toggle": "playpause.fill", "play": "play.fill", "pause": "pause.fill", "back": "backward.fill", "forward": "forward.fill", "slowBack": "tortoise", "slowForward": "tortoise.fill", "loop": "repeat", "around": "arrow.left.and.right", "range": "play.rectangle",
               "prev": "chevron.left", "next": "chevron.right", "prev10": "chevron.left.2", "next10": "chevron.right.2", "prevSec": "gobackward", "nextSec": "goforward", "first": "backward.end.fill", "last": "forward.end.fill", "prevCut": "backward.end", "nextCut": "forward.end", "prevMark": "bookmark", "nextMark": "bookmark.fill",
               "in": "arrow.right.to.line", "out": "arrow.left.to.line", "clip": "rectangle.dashed", "clear": "xmark.square", "toIn": "arrow.uturn.left", "toOut": "arrow.uturn.right", "lift": "square.dashed", "extract": "rectangle.compress.vertical", "marker": "mappin", "chapter": "flag",
               "split": "scissors", "blade": "scissors.badge.ellipsis", "head": "square.lefthalf.filled", "tail": "square.righthalf.filled", "remove": "trash", "rippleDelete": "delete.left", "enabled": "eye", "mute": "speaker.slash", "markMain": "cursorarrow.click", "ahead": "arrow.right.square", "behind": "arrow.left.square",
               "rollBack": "arrow.left.arrow.right", "rollNext": "arrow.left.arrow.right", "nudgeL": "arrow.left", "nudgeR": "arrow.right", "nudgeL10": "arrow.left", "nudgeR10": "arrow.right", "slipL": "arrow.left.square", "slipR": "arrow.right.square", "slipL10": "arrow.left.square", "slipR10": "arrow.right.square",
               "match": "film", "freeze": "snowflake", "snap": "dot.squareshape.split.2x2", "fit": "arrow.up.left.and.arrow.down.right", "monitor": "waveform.path.ecg.rectangle", "search": "text.magnifyingglass", "mixer": "slider.vertical.3", "tools": "magnifyingglass"]
    return map[id] ?? (id.hasPrefix("tool.") ? "wrench.adjustable" : "circle")
}
