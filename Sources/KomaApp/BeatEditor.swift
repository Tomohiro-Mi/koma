import AVFoundation
import KomaCore
import KomaRender
import SwiftUI
import UniformTypeIdentifiers

extension Editor {
    func openBeat(_ clip: UUID? = nil) {
        guard isOpen, !narrator.isBusy, busy == nil, sheet == nil else { return }
        SoundPlayer.shared.stop(); playback.pause()
        sheet = .beat(clip)
    }
}

/// 試聴はタイムラインから切り離し、最後に確定したパターンだけを取り込む。
@MainActor @Observable private final class PatternPreview {
    private var task: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private(set) var preparing = false
    private(set) var position: Int?
    var error: String?

    func stop() {
        task?.cancel(); task = nil; player?.stop(); player = nil
        preparing = false; position = nil
    }
    func play(_ pattern: BeatPattern) {
        if position != nil || preparing { stop(); return }
        var cycle = pattern; cycle.loops = 1
        let source = cycle
        preparing = true; error = nil
        task = Task { [weak self] in
            do {
                let audio = try await Task.detached(priority: .userInitiated) {
                    try BuiltInAudio.file(BuiltInAudio.pattern(source).path)
                }.value
                try Task.checkCancellation()
                guard let self else { return }
                let p = try AVAudioPlayer(contentsOf: audio)
                p.numberOfLoops = -1; p.volume = 0.75
                #if DEBUG
                if ProcessInfo.processInfo.environment["KOMA_DRIVE"] != nil { p.volume = 0 }
                #endif
                guard p.play() else { throw CocoaError(.fileReadUnknown) }
                self.player = p; self.preparing = false
                while !Task.isCancelled {
                    self.position = source.step(at: p.currentTime)
                    try await Task.sleep(for: .milliseconds(30))
                }
            } catch is CancellationError {}
            catch { self?.stop(); self?.error = "試聴できませんでした。\(error.localizedDescription)" }
        }
    }
}

struct BeatEditor: View {
    private let editor: Editor
    private let clipID: UUID?
    private let start: Int
    private let projectID: UUID
    @State private var grid: BeatPattern
    @State private var page = 0
    @State private var pianoLane: Int?
    private var pitched: [Int] { grid.lanes.indices.filter { grid.lanes[$0].sound.pitched } }
    @State private var fitToPicture = false
    @State private var keepTrim = false
    @State private var setMarkers = false
    @State private var strength = UInt8(92)
    @State private var preview = PatternPreview()
    @State private var message: String?
    @State private var history = [BeatPattern]()
    @State private var future = [BeatPattern]()
    @State private var restoring = false
    @Environment(\.dismiss) private var dismiss

    init(editor: Editor, id: UUID?) {
        self.editor = editor; clipID = id; projectID = editor.project.id
        let clip = id.flatMap(editor.project.clip)
        let m = clip.flatMap(editor.project.mediaItem(for:))
        let original = m.flatMap { BuiltInAudio.pattern(in: $0.path) }
        start = clip?.start ?? editor.playhead
        _grid = State(initialValue: original ?? BeatPattern())
        if let clip, let m {
            _keepTrim = State(initialValue: clip.sourceStart > 0 || abs(clip.sourceLength(fps: editor.project.fps)-m.duration) > 0.51 / Double(editor.project.fps))
        }
    }

    private var fit: (pattern: BeatPattern, frames: Int)? {
        guard fitToPicture else { return nil }
        return try? editor.project.patternFit(grid, at: start, replacing: clipID)
    }
    private var lengthLabel: String {
        if let fit {
            return String(format: "映像の末尾まで  %.2f 秒", editor.project.seconds(fit.frames))
        }
        return "\(grid.bars * grid.loops) 小節  ·  " + String(format: "%.2f 秒", grid.duration)
    }
    private var playing: Bool { preview.position != nil || preview.preparing }
    private var prefix: String { clipID == nil ? "ビートを作る" : "パターンを編集" }
    private var active: Int? { preview.position.map { $0 / 16 } }
    private func undo(_ forward: Bool) {
        guard let state = forward ? future.popLast() : history.popLast() else { return }
        if forward { history.append(grid) } else { future.append(grid) }
        restoring = true; grid = state
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "pianokeys").foregroundStyle(Ink.mark).font(.title2)
                Text(prefix).font(.system(size: 19, weight: .bold))
                IconButton(symbol: "arrow.uturn.backward", name: "打ち込みを取り消す", isEnabled: !history.isEmpty) { undo(false) }
                IconButton(symbol: "arrow.uturn.forward", name: "打ち込みをやり直す", isEnabled: !future.isEmpty) { undo(true) }
                Spacer()
                Text(lengthLabel).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(Ink.dim)
                Button { preview.play(grid) } label: {
                    Label(playing ? "停止" : "ループ試聴", systemImage: playing ? "stop.fill" : "play.fill")
                        .frame(width: 104)
                }.buttonStyle(QuietButton(isOn: playing)).disabled(grid.isEmpty).keyboardShortcut(.space, modifiers: [])
            }
            settings
            HStack(spacing: 6) {
                Text("小節").foregroundStyle(Ink.dim)
                ForEach(0..<grid.bars, id: \.self) { bar in
                    Button(" \(bar+1) ") { page = bar }.buttonStyle(ChipStyle(isOn: page == bar))
                        .overlay(alignment: .bottom) { if active == bar { Capsule().fill(Ink.text).frame(height: 2).offset(y: 3) } }
                }
                Button("次の小節に複製") { grid.copyBar(page, to: page+1); page += 1 }.buttonStyle(QuietButton()).disabled(page >= 3)
                Button("この小節を消去") { grid.clearBar(page) }.buttonStyle(QuietButton())
                Button { pianoLane = pianoLane == nil ? pitched.first : nil } label: {
                    Label(pianoLane == nil ? "音程を打つ" : "全体に戻る", systemImage: pianoLane == nil ? "pianokeys" : "square.grid.3x3")
                }.buttonStyle(QuietButton(isOn: pianoLane != nil)).disabled(pitched.isEmpty)
                Spacer()
                Text("打つ強さ").foregroundStyle(Ink.dim)
                Chips(options: [(UInt8(50),"弱"), (UInt8(92),"中"), (UInt8(127),"強")], selected: strength) { strength = $0 }
            }.font(.system(size: 12))
            Group {
                if let i = pianoLane, pitched.contains(i) {
                    PianoRoll(lane: $grid.lanes[i], offset: page*16, strength: strength, position: preview.position) {
                        Picker("音色", selection: Binding(get: { i }, set: { pianoLane = $0 })) {
                            ForEach(pitched, id: \.self) { n in
                                Text("\(n+1)　" + grid.lanes[n].sound.label).tag(n)
                            }
                        }.controlSize(.small).frame(width: 152)
                    }.id(i)
                } else {
                    gridRows
                }
            }.frame(height: 298).padding(12).frame(maxWidth: .infinity).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 9))
            Text(pianoLane == nil ? "1 マスは 16 分音符です。同じ強さでもう一度押すと消えます。右クリックでその行の音程を打てます。" :
                 "縦は音の高さです。1 列に 1 音を打てます。同じ音と強さをもう一度押すと消えます。和音は別の行に重ねます。")
                .font(.system(size: 12)).foregroundStyle(Ink.dim)
            HStack(spacing: 18) {
                Toggle(editor.project.beatFrames.isEmpty ? "拍マーカーも追加" : "既存の拍マーカーを置き換える", isOn: $setMarkers)
                if clipID != nil { Toggle("元のカット位置と長さを維持", isOn: $keepTrim).disabled(fitToPicture) }
                Spacer(minLength: 0)
                Text("挿入位置  " + Timecode.string(frame: start, fps: editor.project.fps)).foregroundStyle(Ink.dim).monospacedDigit()
            }.font(.system(size: 12)).toggleStyle(.checkbox)
            HStack {
                Button("MIDI を保存…") { exportMIDI() }.buttonStyle(QuietButton()).disabled(grid.isEmpty)
                if let note = message ?? preview.error {
                    Text(note).font(.system(size: 11)).foregroundStyle(Ink.warn).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button("キャンセル") { preview.stop(); dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                Button(clipID == nil ? "タイムラインに追加" : "変更を反映") { apply() }
                    .buttonStyle(MarkButton()).disabled(grid.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 972).background(Ink.panel).foregroundStyle(Ink.text)
            .onDisappear { preview.stop() }
            .onChange(of: grid) { old, new in
                page = min(page, new.bars-1)
                if let pianoLane, !pitched.contains(pianoLane) { self.pianoLane = nil }
                if fitToPicture, fit == nil { fitToPicture = false }
                if restoring { restoring = false }
                else {
                    history.append(old); if history.count > 100 { history.removeFirst() }
                    future.removeAll()
                }
                preview.stop(); message = nil
            }
    }

    private var gridRows: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text("音色 ／ 音程").frame(width: 193, alignment: .leading)
                ForEach(0..<16, id: \.self) { slot in
                    Text(slot % 4 == 0 ? "\(slot/4+1)" : "·")
                        .fontWeight(.medium).foregroundStyle(slot % 4 == 0 ? Ink.text : Ink.faint)
                        .frame(width: 35)
                }
                Text("音量").frame(width: 68)
            }.font(.system(size: 11)).foregroundStyle(Ink.dim)
            ForEach(0..<8, id: \.self) { i in
                BeatRow(lane: $grid.lanes[i], offset: page*16, position: preview.position,
                        strength: strength, index: i)
                    .contextMenu {
                        if grid.lanes[i].sound.pitched {
                            Button("この行の音程を打つ") { pianoLane = i }
                            Button("この行を基本の音程に戻す") {
                                var lane = grid.lanes[i]
                                for step in 0..<64 { lane.setNote(nil, strength: lane.steps[step], at: step) }
                                grid.lanes[i] = lane
                            }
                        }
                    }
            }
        }
    }

    private var settings: some View {
        HStack(spacing: 15) {
            HStack(spacing: 4) {
                Text("BPM")
                NumberField(value: Binding(get: { Double(grid.bpm) }, set: { grid.bpm = Int($0.rounded()).clamped(to: 40...240) }),
                            digits: 0, suffix: "", range: 40...240).frame(width: 48)
                Stepper("", value: $grid.bpm, in: 40...240).labelsHidden()
            }
            Text("スウィング")
            Slider(value: $grid.swing, in: 0...0.48, step: 0.01).frame(width: 106)
            Text("\(Int((grid.swing*100).rounded()))%").monospacedDigit().frame(width: 32)
            Spacer()
            Picker("長さ", selection: $grid.bars) {
                ForEach(1...4, id: \.self) { Text("\($0) 小節").tag($0) }
            }.fixedSize()
            Stepper("反復  \(fit?.pattern.loops ?? grid.loops) 回", value: $grid.loops, in: 1...32).fixedSize().disabled(fitToPicture)
            Button("映像尺に合わせる") {
                fitToPicture.toggle(); message = nil
                if fitToPicture {
                    do { _ = try editor.project.patternFit(grid, at: start, replacing: clipID) }
                    catch { fitToPicture = false; message = error.localizedDescription }
                }
            }.buttonStyle(QuietButton(isOn: fitToPicture)).help("反復数を自動で計算し、最後の映像と同じコマで音楽を終えます。もう一度押すと解除します")
        }.font(.system(size: 12)).controlSize(.small)
    }

    private func apply() {
        guard editor.project.id == projectID else { message = "プロジェクトが変わりました。開き直してください。"; return }
        var p = editor.project
        do {
            let id = try p.installPattern(grid, at: start, replacing: clipID, keepTrim: keepTrim, markers: setMarkers, fitToPicture: fitToPicture)
            preview.stop()
            editor.edit(prefix) { $0 = p }; editor.selection = [id]
            editor.playback.seek(start); editor.tab = .audio; editor.showMixer = false
            dismiss()
        } catch { message = error.localizedDescription }
    }
    private func exportMIDI() {
        preview.stop()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ビート \(grid.bpm) BPM.mid"
        panel.allowedContentTypes = [UTType(filenameExtension: "mid") ?? .data]
        guard let url = panel.ask() else { return }
        do {
            let pattern = fitToPicture ? try editor.project.patternFit(grid, at: start, replacing: clipID).pattern : grid
            try pattern.midi().write(to: url, options: .atomic)
            message = "「\(url.lastPathComponent)」を保存しました" }
        catch { message = error.localizedDescription }
    }
}

private struct BeatRow: View {
    @Binding var lane: BeatPattern.Lane
    let offset: Int
    let position: Int?
    let strength: UInt8
    let index: Int

    private var color: Color { lane.sound.pitched ? Color(hex: 0x71DBCD) : Ink.mark }
    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 3) {
                IconButton(symbol: lane.muted ? "speaker.slash.fill" : "speaker.wave.1.fill",
                           name: "\(index+1) 行目を消音", isOn: lane.muted, size: 11) { lane.muted.toggle() }
                Picker("音色", selection: $lane.sound) {
                    ForEach(BeatPattern.Sound.allCases, id: \.self) { sound in Text(sound.label).tag(sound) }
                }.labelsHidden().frame(width: 102)
                if lane.sound.pitched {
                    Picker("音程", selection: $lane.pitch) {
                        ForEach(24...96, id: \.self) { note in Text(BeatPattern.pitchName(note)).tag(note) }
                    }.labelsHidden().frame(width: 57)
                }
                Spacer(minLength: 0)
            }.controlSize(.small).frame(width: 193, alignment: .leading)
            ForEach(0..<16, id: \.self) { i in
                cell(i)
            }
            Slider(value: $lane.level, in: 0...1).frame(width: 62).controlSize(.small).padding(.leading, 6).accessibilityLabel(lane.sound.label + " 音量")
        }.frame(height: 33)
    }
    private func cell(_ i: Int) -> some View {
        let step = offset+i, n = lane.steps[step]
        let off = (i/4).isMultiple(of: 2) ? Ink.raised : Ink.line
        let fill = n == 0 ? off : color.opacity(0.3+0.7*Double(n)/127)
        return Button {
            if n == strength { lane.setNote(nil, strength: 0, at: step) }
            else { lane.steps[step] = strength }
        } label: {
            RoundedRectangle(cornerRadius: 5).fill(fill)
                .overlay {
                    if n > 0, lane.sound.pitched {
                        Text(BeatPattern.pitchName(lane.note(at: step))).font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Ink.canvas).padding(.bottom, 5)
                    }
                }
                .overlay { if position == step { RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.text, lineWidth: 2) } }
                .overlay(alignment: .bottom) {
                    if n > 0 { Capsule().fill(Ink.canvas.opacity(0.64)).frame(width: 21*Double(n)/127, height: 3).padding(.bottom, 5) }
                }.frame(width: 35, height: 30).contentShape(Rectangle())
        }.buttonStyle(.plain).opacity(lane.muted ? 0.4 : 1)
            .accessibilityLabel("\(index+1) 行目・\(step+1) ステップ")
            .accessibilityValue(n > 0 ? "強さ \(n)" : "オフ")
    }
}
