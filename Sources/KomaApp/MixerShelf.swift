import KomaCore
import KomaRender
import SwiftUI

extension Editor {
    func openMixer() {
        guard isOpen else { return }
        showMixer = true; tab = .audio
    }
    func chooseStems() {
        guard isOpen, busy == nil, !narrator.isBusy else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true; picker.canChooseFiles = false; picker.canCreateDirectories = true
        picker.message = "選んだ場所に新しいフォルダーを作り、ミュートしていない役割を個別の WAV で保存します。"
        picker.prompt = "ここに書き出す"
        guard let root = picker.ask() else { return }
        let name = (url?.deletingPathExtension().lastPathComponent ?? "Koma") + " 音声"
        var folder = root.appendingPathComponent(name, isDirectory: true), n = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = root.appendingPathComponent("\(name) \(n)", isDirectory: true); n += 1
        }
        openMixer(); runAudio(folder: folder)
    }
    func runAudio(folder: URL? = nil) {
        guard isOpen, busy == nil, !narrator.isBusy else { return }
        let p = project, selected = cutRange, rev = revision
        let label = folder == nil ? "音量を測定しています" : "役割別に書き出しています"
        playback.pause(); busy = (label, nil)
        audioJob = Task {
            defer { busy = nil; audioJob = nil }
            let report: @Sendable (Double) -> Void = { value in
                Task { @MainActor in
                    guard self.audioJob != nil, self.revision == rev else { return }
                    self.busy = (label, value)
                }
            }
            do {
                if let folder {
                    let urls = try await AudioDelivery.stems(p, to: folder, range: selected, progress: report)
                    if project.id == p.id { recentStems = folder; toast = "\(urls.count) 個の WAV を「\(folder.lastPathComponent)」に保存しました" }
                } else {
                    let r = try await AudioDelivery.measure(p, range: selected, progress: report)
                    if project.id == p.id { mixMeasurement = (r, rev, selected) }
                }
            } catch is CancellationError { toast = "中止しました" }
            catch { toast = error.localizedDescription }
        }
    }
}

struct MixerShelf: View {
    @Environment(Editor.self) private var editor
    @State private var chosen = AudioRole.voice
    private func strip<T>(_ role: AudioRole, _ field: WritableKeyPath<ChannelStrip, T>, _ name: String) -> Binding<T> {
        Binding(get: { editor.project.mix[role][keyPath: field] }, set: { v in
            editor.edit(role.label + "・" + name, merging: T.self != Bool.self) { $0.mix[role][keyPath: field] = v }
        })
    }
    private func duck(_ field: WritableKeyPath<MixerSettings, Double>, _ name: String) -> Binding<Double> {
        Binding(get: { editor.project.mix[keyPath: field] }, set: { v in editor.edit(name, merging: true) { $0.mix[keyPath: field] = v } })
    }
    private var isEmpty: Bool { editor.project.soundingRoles.isEmpty }
    var body: some View {
        SteadyScroll {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach([AudioRole.original, .voice, .music, .effect], id: \.self) { channel($0) }
                    ValueRow(label: "全体", value: Binding(get: { editor.project.masterVolume }, set: { value in
                        editor.edit("全体の音量", merging: true) { $0.masterVolume = value }
                    }), range: 0...2, initial: 1)
                    Text("M は消音、S はソロ。役割名を選ぶと、その音のバランスや音質を調整できます。")
                        .font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                }.padding(.horizontal, 12).padding(.bottom, 10)
                HStack(spacing:5) {
                    Button("音の位置と配線") { editor.tools(.patch) }.buttonStyle(QuietButton())
                    Button("カーブ・音質") { editor.tools(.rides) }.buttonStyle(QuietButton())
                }.padding(.bottom,12)
                delivery
                processing
                Group2("BGM の自動調整", open: false) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("声などのクリップで「BGM を下げる」を有効にすると、その前後に適用されます。")
                            .font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                        ValueRow(label: "下げ幅", value: duck(\.duckAmount, "下げ幅"), range: 0...1, initial: 0.72)
                        ValueRow(label: "下げ始め", value: duck(\.attack, "下げ始め"), range: 0.01...3, initial: 0.3, style: .seconds)
                        ValueRow(label: "戻す時間", value: duck(\.release, "戻す時間"), range: 0.01...5, initial: 0.6, style: .seconds)
                    }
                }
            }.padding(.bottom, 16)
        }
    }
    @ViewBuilder private func channel(_ role: AudioRole) -> some View {
        let s = editor.project.mix[role]
        let gain = strip(role, \.decibels, "ゲイン")
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                Button { chosen = role } label: {
                    HStack(spacing: 5) {
                        Circle().fill(chosen == role ? Ink.mark : Ink.faint).frame(width: 6, height: 6)
                        Text(role.label).font(.system(size: 12, weight: .medium)).foregroundStyle(chosen == role ? Ink.mark : Ink.text)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("音質を調整")
                Spacer(minLength: 0)
                Button("M") { strip(role, \.mute, "消音").wrappedValue.toggle() }
                    .buttonStyle(ChipStyle(isOn: s.mute)).help("ミュート").accessibilityLabel(role.label + "を消音")
                Button("S") { strip(role, \.solo, "ソロ").wrappedValue.toggle() }
                    .buttonStyle(ChipStyle(isOn: s.solo)).help("ソロ").accessibilityLabel(role.label + "をソロ")
                IconButton(symbol: "slider.horizontal.3", name: role.label + "の音質", isOn: s.hasProcessing, size: 11) { chosen = role }
            }
            HStack(spacing: 6) {
                Slider(value: gain, in: -48...12).controlSize(.small).tint(editor.project.mix.isAudible(role) ? Ink.mark : Ink.faint)
                    .accessibilityLabel(role.label + "のゲイン")
                NumberField(value: gain, digits: 1, suffix: "dB", range: -48...12).frame(width: 58)
            }.frame(height: 18)
        }
    }
    private var processing: some View {
        let r = chosen
        let s = editor.project.mix[r]
        return Group2(r.label + "の音質", isChanged: s.hasProcessing || s.bypass, reset: {
            editor.edit("音質を戻す") { $0.mix[r].resetProcessing() }
        }) {
            VStack(alignment: .leading, spacing: 4) {
                PickRow(label: "役割", value: $chosen, options: AudioRole.allCases.map { ($0, $0.label) })
                Toggle("処理を一時停止", isOn: strip(r, \.bypass, "バイパス")).font(.system(size: 12)).controlSize(.small)
                VStack(alignment: .leading, spacing: 4) {
                    ValueRow(label: "左右", value: strip(r, \.balance, "左右"), range: -1...1, style: .signed)
                    section("イコライザー   /   dB")
                    ValueRow(label: "120 Hz", value: strip(r, \.bass, "低域"), range: -18...18, style: .number)
                    ValueRow(label: "1.2 kHz", value: strip(r, \.middle, "中域"), range: -18...18, style: .number)
                    ValueRow(label: "7 kHz", value: strip(r, \.treble, "高域"), range: -18...18, style: .number)
                    section("コンプレッサー   /   1 倍でオフ")
                    ValueRow(label: "しきい値 dB", value: strip(r, \.threshold, "しきい値"), range: -60...0, initial: -18, style: .number)
                    ValueRow(label: "圧縮比", value: strip(r, \.ratio, "圧縮比"), range: 1...20, initial: 1, style: .times)
                }.disabled(s.bypass).opacity(s.bypass ? 0.55 : 1)
            }
        }
    }
    private func section(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.dim).padding(.top, 6)
    }
    private var delivery: some View {
        Group2(editor.cutRange == nil ? "測定と書き出し・全体" : "測定と書き出し・指定範囲") {
            VStack(alignment: .leading, spacing: 8) {
                if let last = editor.mixMeasurement, last.revision == editor.revision, last.range == editor.cutRange {
                    let m = last.report
                    HStack {
                        Text("平均").foregroundStyle(Ink.dim)
                        Spacer()
                        Text(m.lufs.map { String(format: "%.1f LUFS", $0) } ?? "測定範囲外")
                    }.font(.system(size: 12, weight: .medium).monospacedDigit())
                    meter("L", m.leftPeak); meter("R", m.rightPeak)
                    HStack {
                        Text(m.truePeak.map { String(format:"%.1f dBTP",$0) } ?? "— dBTP").foregroundStyle((m.truePeak ?? -90) > -1 ? Ink.warn : Ink.text)
                        Spacer()
                        Text(m.rangeLU.map { String(format:"LRA %.1f LU",$0) } ?? "LRA —")
                    }.font(.system(size:11).monospacedDigit())
                    if let high = m.maxShortTerm { Text(String(format:"短時間の最大  %.1f LUFS",high)).font(.system(size:11)).foregroundStyle(Ink.dim) }
                }
                HStack {
                    Button("音量を測定") { editor.runAudio() }.buttonStyle(QuietButton(wide: true))
                    Button("役割別 WAV…") { editor.chooseStems() }.buttonStyle(QuietButton(wide: true))
                }.disabled(isEmpty || editor.narrator.isBusy)
                if let folder = editor.recentStems {
                    Button("書き出し先を表示") { NSWorkspace.shared.open(folder) }.buttonStyle(QuietButton(wide: true))
                }
                Text(isEmpty ? "ミュートされていない音声を追加してください。" : "48 kHz・32 bit float。鳴る役割ごとに同じ長さで保存します。")
                    .font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func meter(_ name: String, _ db: Double?) -> some View {
        HStack(spacing: 5) {
            Text(name)
            GeometryReader { geo in
                let fraction = (1 + (db ?? -60) / 60).clamped(to: 0...1)
                Capsule().fill(Ink.canvas).overlay(alignment: .leading) {
                    Capsule().fill((db ?? -60) > -1 ? Ink.warn : Color(hex: 0x5BE3B0)).frame(width: geo.size.width*fraction)
                }
            }.frame(height: 5)
            Text(db.map { String(format: "%.1f dBFS", $0) } ?? "−∞ dBFS").frame(width: 78, alignment: .trailing)
        }.font(.system(size: 11).monospacedDigit())
    }
}
