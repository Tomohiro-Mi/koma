import KomaCore
import KomaRender
import SwiftUI

struct DeliveryView: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var config = DeliveryBundle()
    @State private var frames = [AspectPreset: CGImage]()
    @State private var progress = 0.0
    @State private var phase = ""
    @State private var output: URL?
    @State private var failure: String?
    @State private var work: Task<Void, Never>?
    @State private var at = 0.0
    @State private var unavailable = false
    private let choices: [AspectPreset] = [.landscape, .portrait, .square, .feed]

    private var p: Project { editor.project }
    private var bounds: Range<Int> { config.range ?? 0..<p.duration }
    private var key: String { "\(Int(at))-\(config.layout.rawValue)-\(config.includeCaptions)" }
    private var warning: String? {
        if config.selected.isEmpty { return "画面比を 1 つ以上選んでください。" }
        return ExportInspection(p, config.settings(.landscape)).issue
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("まとめて書き出す").font(.system(size: 19, weight: .bold))
                Spacer()
                Text("MP4  /  H.264  /  \(p.fps) fps").font(.system(size: 12).monospacedDigit()).foregroundStyle(Ink.dim)
            }
            HStack(spacing: 10) { ForEach(choices) { aspect in card(aspect) } }.disabled(work != nil || output != nil)
            if let output {
                HStack {
                    Text("「\(output.lastPathComponent)」に保存しました").lineLimit(2)
                    Spacer()
                    Button("Finder で表示") { NSWorkspace.shared.open(output) }.buttonStyle(QuietButton())
                }
            } else if work != nil {
                Text(phase).font(.system(size: 13, weight: .medium))
                ProgressView(value: progress).tint(Ink.mark)
            } else {
                options
                if let problem = failure ?? warning {
                    Text(problem).foregroundStyle(Ink.warn).font(.system(size: 12)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Text(work != nil ? "\(Int(progress*100))%" : "\(config.selected.count) 本の動画  ・  \(Timecode.string(frame: bounds.count, fps: p.fps))")
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Ink.dim)
                Spacer()
                if output != nil {
                    Button("閉じる") { dismiss() }.buttonStyle(MarkButton()).keyboardShortcut(.defaultAction)
                } else if let work {
                    Button("中止する") { work.cancel() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                } else {
                    Button("キャンセル") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                    Button("保存先を選ぶ…") { choose() }.buttonStyle(MarkButton()).disabled(warning != nil).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(20).frame(width: 800).background(Ink.panel).foregroundStyle(Ink.text)
            .interactiveDismissDisabled(work != nil)
            .onAppear { at = Double(editor.playhead.clamped(to: 0...max(0, p.duration-1))) }
            .task(id: key) {
                let frame = Int(at), video = config.videoProject(p), layout = config.layout
                try? await Task.sleep(for: .milliseconds(165))
                guard !Task.isCancelled, work == nil else { return }
                unavailable = false
                for choice in choices {
                    var settings = config.settings(choice); settings.shortSide = 224
                    let size = settings.size(for: p.settings)
                    let still = try? await Exporter.still(video, frame: frame, size: size, layout: layout)
                    guard !Task.isCancelled else { return }
                    frames[choice] = still
                    if still == nil { unavailable = true }
                }
            }
    }

    private func card(_ aspect: AspectPreset) -> some View {
        let selected = config.aspects.contains(aspect), size = config.settings(aspect).size(for: p.settings)
        return Button {
            if selected { config.aspects.remove(aspect) } else { config.aspects.insert(aspect) }
            failure = nil
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    Color.black
                    if let frame = frames[aspect] {
                        Image(decorative: frame, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    } else if unavailable { Text("見本を取得できません").font(.caption) }
                    else { ProgressView().controlSize(.small) }
                }.frame(height: 148).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 5))
                HStack {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? Ink.mark : Ink.dim)
                    Text(aspect.label).font(.system(size: 12, weight: .medium))
                }
                Text("\(Int(size.width)) × \(Int(size.height))").font(.system(size: 11).monospacedDigit()).foregroundStyle(Ink.dim)
            }.padding(8).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Ink.mark : Ink.line, lineWidth: selected ? 1.5 : 1) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(aspect.label).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("見本の位置").foregroundStyle(Ink.dim)
                Slider(value: $at, in: Double(bounds.lowerBound)...Double(max(bounds.lowerBound, bounds.upperBound-1)), step: 1)
                    .controlSize(.small).disabled(bounds.count <= 1)
                Text(Timecode.string(frame: Int(at), fps: p.fps)).monospacedDigit()
            }
            HStack(spacing: 12) {
                Picker("構図", selection: $config.layout) {
                    ForEach(DeliveryLayout.allCases, id: \.self) { Text($0.label).tag($0) }
                }.fixedSize()
                Picker("短辺", selection: $config.shortSide) {
                    Text("720p").tag(720); Text("1080p").tag(1080); Text("2160p").tag(2160)
                }.fixedSize()
                Spacer()
                if let cut = editor.cutRange {
                    Toggle("選んだ範囲だけ", isOn: Binding(get: { config.range != nil }, set: { on in
                        config.range = on ? cut : nil; at = at.clamped(to: Double(bounds.lowerBound)...Double(max(bounds.lowerBound,bounds.upperBound-1)))
                    }))
                }
            }
            Text(config.layout == .crop || config.layout == .reflow
                 ? "画面比によって文字や物体が切れることがあります。見本の位置を動かして確認してください。"
                 : "元の配置のまま画面に収めます。書き出し先には新しいフォルダーを作ります。")
                .foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 18) {
                Toggle("字幕を映像に入れる", isOn: $config.includeCaptions).disabled(config.cues(p).isEmpty)
                Toggle("字幕 SRT", isOn: $config.subtitles).disabled(config.cues(p).isEmpty)
                Toggle("役割別 WAV", isOn: $config.audioFiles).disabled(p.soundingRoles.isEmpty)
                Toggle("動画の音量を配信向けに調整", isOn: $config.normalize).disabled(p.soundingRoles.isEmpty)
            }
        }.font(.system(size: 12)).toggleStyle(.checkbox).controlSize(.small)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "ここに書き出す"
        guard let base = panel.ask() else { return }
        let name = (editor.url?.deletingPathExtension().lastPathComponent ?? "Koma") + " 書き出し"
        var folder = base.appendingPathComponent(name, isDirectory: true), number = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = base.appendingPathComponent(name + " \(number)", isDirectory: true); number += 1
        }
        let settings = config, snapshot = p, destination = folder
        failure = nil; progress = 0; phase = "書き出しを準備しています"
        work = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "まとめて書き出す")
            defer { ProcessInfo.processInfo.endActivity(activity); work = nil }
            do {
                try await settings.run(snapshot, to: destination) { name, amount in
                    Task { @MainActor in if work != nil && amount >= progress { phase = name; progress = amount } }
                }
                output = destination
            } catch { failure = Task.isCancelled ? "中止しました。" : error.localizedDescription }
        }
    }
}
