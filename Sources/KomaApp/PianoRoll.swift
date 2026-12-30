import SwiftUI
import KomaCore

/// 同じビートの1行を拡大する。音程を変えても発音位置と音量は全体のグリッドと共有する。
struct PianoRoll<Selector: View>: View {
    @Binding var lane: BeatPattern.Lane
    let offset: Int
    let strength: UInt8
    let position: Int?
    @ViewBuilder let selector: () -> Selector
    @State private var base: Int?
    private var bottom: Int { base ?? min(84, lane.pitch / 12 * 12) }
    private var top: Int { bottom + 12 }
    private let mint = Color(hex: 0x71DBCD)

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                selector()
                Divider()
                HStack {
                    IconButton(symbol: "minus", name: "1 オクターブ下に移動", size: 11, isEnabled: bottom > 24) { base = max(24, bottom-12) }
                    Spacer()
                    Text(BeatPattern.pitchName(bottom) + "〜" + BeatPattern.pitchName(top)).monospacedDigit()
                    Spacer()
                    IconButton(symbol: "plus", name: "1 オクターブ上に移動", size: 11, isEnabled: top < 96) { base = min(84, bottom+12) }
                }.background(Ink.panel, in: RoundedRectangle(cornerRadius: 5))
                Button("基本の音域に戻る") { base = nil }.buttonStyle(QuietButton(wide: true))
                Text("音域の外にある音は、列の上の音名を押すと表示できます。")
                    .foregroundStyle(Ink.dim).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                Spacer()
                HStack {
                    IconButton(symbol: lane.muted ? "speaker.slash.fill" : "speaker.wave.1.fill",
                               name: "この音色を消音", isOn: lane.muted, size: 11) { lane.muted.toggle() }
                    Slider(value: $lane.level, in: 0...1).controlSize(.small).accessibilityLabel(lane.sound.label + " 音量")
                }
            }.frame(width: 155).font(.system(size: 12)).padding(.vertical, 5)
            VStack(spacing: 2) {
                HStack(spacing: 2) {
                    Text("拍").foregroundStyle(Ink.dim).frame(width: 43)
                    ForEach(0..<16, id: \.self) { column in
                        let step = offset + column, note = lane.note(at: step)
                        let outside = lane.steps[step] > 0 && !(bottom...top).contains(note)
                        Button {
                            base = (note / 12 * 12).clamped(to: 24...84)
                        } label: {
                            Text(outside ? BeatPattern.pitchName(note) : (column % 4 == 0 ? "\(column/4+1)" : "·"))
                                .foregroundStyle(outside ? mint : (column % 4 == 0 ? Ink.text : Ink.faint))
                                .frame(maxWidth: .infinity).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!outside)
                    }
                }.frame(height: 20)
                ForEach(0..<13, id: \.self) { row in
                    let note = top - row, dark = [1,3,6,8,10].contains(note % 12)
                    HStack(spacing: 2) {
                        Text(BeatPattern.pitchName(note)).fontWeight(.medium)
                            .foregroundStyle(dark ? Ink.text : Ink.canvas).frame(width: 43, height: 19)
                            .background(dark ? Ink.raised : Ink.text, in: RoundedRectangle(cornerRadius: 3))
                        ForEach(0..<16, id: \.self) { column in
                            key(note, column, dark: dark)
                        }
                    }
                }
            }.font(.system(size: 11).monospacedDigit()).opacity(lane.muted ? 0.5 : 1)
        }
    }

    private func key(_ note: Int, _ column: Int, dark: Bool) -> some View {
        let step = offset + column
        let value = lane.steps[step]
        let on = value > 0 && lane.note(at: step) == note
        let natural = (column / 4).isMultiple(of: 2) ? Ink.raised : Ink.line
        return Button {
            lane.setNote(note, strength: on && value == strength ? 0 : strength, at: step)
        } label: {
            RoundedRectangle(cornerRadius: 3)
                .fill(on ? mint.opacity(0.3+0.7*Double(value)/127) : natural.opacity(dark ? 0.53 : 1))
                .frame(maxWidth: .infinity, minHeight: 19, maxHeight: 19)
                .overlay { if position == step { RoundedRectangle(cornerRadius: 3).strokeBorder(Ink.mark, lineWidth: 1) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel("\(BeatPattern.pitchName(note))・\(step+1) ステップ")
            .accessibilityValue(on ? "強さ \(value)" : "オフ")
    }
}
