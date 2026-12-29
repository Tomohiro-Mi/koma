import KomaCore
import KomaRender
import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    @Environment(Editor.self) private var editor
    @State private var zoom = 4.0
    @State private var guides = false
    @State private var fitted = false
    @AppStorage("timelineHeight") private var timelineHeight = 300.0
    @AppStorage("libraryWidth") private var libraryWidth = 372.0

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                TopBar()
                HStack(spacing: 0) {
                    LibraryView().frame(width: min(libraryWidth, g.size.width * 0.4))
                    Divide(vertical: true) { libraryWidth = min(max(libraryWidth + $0, 280), 620) }
                    VStack(spacing: 0) {
                        CanvasRep(editor: editor, revision: editor.revision, selection: editor.selection, frame: editor.playback.frame, isPlaying: editor.playback.isPlaying, guides: guides, isPicking: editor.isPickingColor)
                            .overlay(alignment: .top) { if let n = editor.playback.status { HStack(spacing: 6) { ProgressView().controlSize(.small); Text(n).font(.system(size: 12)) }.padding(.horizontal, 12).padding(.vertical, 7).background(Ink.raised, in: Capsule()).padding(.top, 14) } }
                            .overlay(alignment: .bottom) { if let t = editor.toast { ToastView(text: t).padding(.horizontal, 20).padding(.bottom, 24) } }
                        Transport(guides: $guides)
                    }.frame(minWidth: 320)
                        .overlay(alignment: .bottom) { if editor.narrator.phase != .closed { NarrationBar().padding(.horizontal, 14).padding(.bottom, 52) } }
                        .overlay { if let s = editor.source { SourceView(source: s).id(s.item.id) } }
                    Rectangle().fill(Ink.canvas).frame(width: 1)
                    InspectorView().frame(width: 314).clipped()
                }
                Divide(vertical: false) { timelineHeight = min(max(timelineHeight - $0, 170), g.size.height * 0.62) }
                TimelineBar(zoom: $zoom, width: g.size.width)
                TimelineRep(editor: editor, revision: editor.revision, selection: editor.selection, picked: editor.pickedTransition, frame: editor.playback.frame, isPlaying: editor.playback.isPlaying, zoom: $zoom).frame(height: timelineHeight)
            }
            .onAppear { if !fitted { fitted = true; zoom = min(6, TimelineNSView.fit(editor.project.duration, width: g.size.width)) } }
            // 空のところに最初の素材が入ったら、全体が見える幅にする
            .onChange(of: editor.project.duration == 0) { if editor.project.duration > 0 { zoom = min(6, TimelineNSView.fit(editor.project.duration, width: g.size.width)) } }
            .onChange(of: editor.project.id) { zoom = min(6, TimelineNSView.fit(editor.project.duration, width: g.size.width)) }
        }.background(Ink.canvas).foregroundStyle(Ink.text)
    }
}

/// 境目をつかんで広さを変える
struct Divide: View {
    let vertical: Bool
    let move: (Double) -> Void
    @State private var last = 0.0
    var body: some View {
        Rectangle().fill(Ink.canvas).frame(width: vertical ? 3 : nil, height: vertical ? nil : 3)
            .overlay { Color.clear.frame(width: vertical ? 9 : nil, height: vertical ? nil : 9).contentShape(Rectangle())
                .onHover { if $0 { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set() } else { NSCursor.arrow.set() } }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { v in let d = vertical ? v.translation.width : v.translation.height; move(d - last); last = d }.onEnded { _ in last = 0 }) }
            .zIndex(2)
    }
}

struct TopBar: View {
    @Environment(Editor.self) private var editor
    @State private var name = ""
    var body: some View {
        HStack(spacing: 6) {
            Button { editor.closeProject() } label: { HStack(spacing: 7) { KomaMark().frame(width: 22, height: 17); Text("一覧へ") } }.buttonStyle(QuietButton()).help("保存して一覧に戻る")
            Spacer().frame(width: 8)
            TextField("名前", text: $name).textFieldStyle(.plain).font(.system(size: 13, weight: .semibold)).fixedSize().frame(maxWidth: 320, alignment: .leading).fixedSize(horizontal: true, vertical: false).onSubmit { editor.rename(name) }.onAppear { name = editor.project.name }.onChange(of: editor.project.name) { name = editor.project.name }
            Text(editor.hasUnsaved ? "保存しています" : "保存済み").font(.system(size: 11)).foregroundStyle(Ink.faint)
            Spacer()
            IconButton(symbol: "clock.arrow.circlepath", name: "前の状態に戻す") { if !editor.narrator.isBusy { editor.saveNow(); editor.sheet = .versions } }
            IconButton(symbol: "arrow.uturn.backward", name: editor.undoName.map { "「\($0)」を取り消す" } ?? "取り消す", isEnabled: editor.undoName != nil) { editor.undo() }
            IconButton(symbol: "arrow.uturn.forward", name: editor.redoName.map { "「\($0)」をやり直す" } ?? "やり直す", isEnabled: editor.redoName != nil) { editor.redo() }
            Spacer().frame(width: 8)
            Button("テンプレートで作り直す") { WizardDraft.shared.items = []; editor.sheet = .wizard(nil) }.buttonStyle(QuietButton())
            Button("書き出す") { editor.playback.pause(); editor.sheet = .export }.buttonStyle(MarkButton()).disabled(editor.project.duration == 0)
        }.padding(.leading, 82).padding(.trailing, 12).frame(height: 44).background(Ink.panel).overlay(alignment: .bottom) { Rectangle().fill(Ink.canvas).frame(height: 1) }
    }
}

struct Transport: View {
    @Environment(Editor.self) private var editor
    @Binding var guides: Bool
    var body: some View {
        let play = editor.playback, p = editor.project
        ZStack {
            HStack(spacing: 4) {
                Text(Timecode.string(frame: play.frame, fps: p.fps)).foregroundStyle(Ink.text)
                Text(Timecode.string(frame: p.duration, fps: p.fps)).foregroundStyle(Ink.faint)
                Spacer()
                Menu {
                    Picker("画質", selection: Binding(get: { play.quality }, set: { play.quality = $0 })) { ForEach(Playback.Quality.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.inline)
                } label: { Text("画質 \(play.quality.label)").font(.system(size: 11)) }.menuStyle(.borderlessButton).fixedSize().help("プレビューだけの画質です。書き出しには影響しません")
                IconButton(symbol: "repeat", name: "繰り返し再生", isOn: play.isLooping, size: 12) { play.isLooping.toggle() }
                IconButton(symbol: "grid", name: "目安の線", isOn: guides, size: 12) { guides.toggle() }
                IconButton(symbol: "camera", name: "この絵を画像で保存", size: 12, isEnabled: p.duration > 0) { still() }
            }.font(.system(size: 12, weight: .medium).monospacedDigit())
            HStack(spacing: 4) {
                IconButton(symbol: "backward.end.fill", name: "前の切れ目へ") { editor.jumpCut(-1) }
                IconButton(symbol: "backward.frame.fill", name: "1コマ戻る") { play.pause(); play.seek(play.frame - 1) }
                Button { play.toggle() } label: { Image(systemName: play.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 15)).foregroundStyle(Ink.onMark).frame(width: 34, height: 28).background(Ink.mark, in: RoundedRectangle(cornerRadius: 6)) }.buttonStyle(.plain).help("再生（スペース）").accessibilityLabel(play.isPlaying ? "止める" : "再生")
                IconButton(symbol: "forward.frame.fill", name: "1コマ進む") { play.pause(); play.seek(play.frame + 1) }
                IconButton(symbol: "forward.end.fill", name: "次の切れ目へ") { editor.jumpCut(1) }
            }
        }.padding(.horizontal, 14).frame(height: 40).background(Ink.panel)
    }
    private func still() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.png]; panel.nameFieldStringValue = "\(editor.project.name) \(Timecode.string(frame: editor.playhead, fps: editor.project.fps).replacingOccurrences(of: ":", with: "-")).png"
        guard let u = panel.ask() else { return }
        let p = editor.project, f = editor.playhead
        Task {
            do {
                let image = try await Exporter.still(p, frame: f)
                guard let d = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                try d.write(to: u); editor.toast = "画像を保存しました"
            } catch { editor.toast = "画像を保存できませんでした。\(error.localizedDescription)" }
        }
    }
}

struct TimelineBar: View {
    @Environment(Editor.self) private var editor
    @Binding var zoom: Double
    let width: Double
    var body: some View {
        @Bindable var editor = editor
        let none = editor.selection.isEmpty && editor.pickedTransition == nil
        HStack(spacing: 2) {
            IconButton(symbol: "scissors", name: "分割（B）") { editor.split() }
            IconButton(symbol: "arrow.left.to.line", name: "再生位置より前を切り落とす（Q）") { editor.trimToPlayhead(.leading) }
            IconButton(symbol: "arrow.right.to.line", name: "再生位置より後ろを切り落とす（W）") { editor.trimToPlayhead(.trailing) }
            IconButton(symbol: "plus.square.on.square", name: "複製（Command + D）", isEnabled: !editor.selection.isEmpty) { editor.duplicate() }
            IconButton(symbol: "trash", name: "削除（Delete）", isEnabled: !none) { editor.deleteSelection() }
            sep
            IconButton(symbol: "mic", name: "ナレーションを録る（Command + Shift + R）", isOn: editor.narrator.phase != .closed) { if editor.narrator.phase == .closed { editor.narrator.open(editor) } else if !editor.narrator.isBusy { editor.narrator.close(editor) } }
            IconButton(symbol: "flag", name: "マーカー（M）") { editor.toggleMarker() }
            IconButton(symbol: "arrow.right.and.line.vertical.and.arrow.left", name: "吸い付き（N）", isOn: editor.isSnapping) { editor.isSnapping.toggle() }
            IconButton(symbol: "rectangle.compress.vertical", name: "メインのすき間を自動で詰める", isOn: editor.project.isMagnetic) { editor.edit("すき間の自動詰め") { p in p.isMagnetic.toggle(); if p.isMagnetic { p.editingMain { _ in } } } }
            sep
            Menu {
                Section(editor.selection.isEmpty ? "メイン全体に" : "選んだものに") {
                    let ids = editor.selection
                    Button("写真に寄り引きをつける") { editor.edit("動きをまとめて") { $0.applyMotion(ids: ids) } }
                    Button("おまかせで切り替えを入れる") { editor.edit("切り替えをまとめて") { $0.applyTransitions(["dissolve", "pushLeft", "zoomIn", "wipeDiagonal", "circleOpen", "whipLeft"], ids: ids) } }
                    Button("切り替えを全部消す") { editor.edit("切り替えの削除") { $0.removeTransitions(ids: ids) } }
                    Button("色のばらつきをそろえる") { editor.matchColors(ids) }
                    Button("撮影日を入れる") { editor.edit("撮影日") { $0.addDateCaptions(preset: "dateMinimal", ids: ids) } }
                }
                Button("撮影日順に並べる") { editor.edit("日付順") { $0.sortMainByDate() } }
                Button("月の題字を入れる") { editor.edit("月の題字") { $0.addMonthTitles(preset: "monthLine") } }
                Button("BGM を映像の長さに合わせる") { editor.edit("BGM の長さ") { $0.fitMusicToVideo() } }
                Divider()
                Button("話し声を字幕にする") { editor.transcribe() }
                Button("音量差をそろえる") { editor.matchLevels(editor.selection) }
                Button("無音を詰める") { editor.cutSilence() }
                Button("字幕ファイル（SRT）を読み込む…") { SubtitleFiles.load(editor) }
                Button("字幕を SRT で保存…") { SubtitleFiles.save(editor) }
            } label: { Label("まとめて", systemImage: "wand.and.stars").font(.system(size: 12)) }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 6)
            Spacer()
            if !editor.selection.isEmpty { Text("\(editor.selection.count) 個を選択中").font(.system(size: 11)).foregroundStyle(Ink.dim).padding(.trailing, 8) }
            IconButton(symbol: "arrow.left.and.right.square", name: "全体を表示（Shift + Z）") { zoom = TimelineNSView.fit(editor.project.duration, width: width) }
            Image(systemName: "minus.magnifyingglass").font(.system(size: 10)).foregroundStyle(Ink.faint)
            Slider(value: Binding(get: { log(zoom) }, set: { zoom = exp($0) }), in: log(0.05)...log(40)).controlSize(.mini).frame(width: 130).tint(Ink.mark).accessibilityLabel("タイムラインの拡大")
            Image(systemName: "plus.magnifyingglass").font(.system(size: 10)).foregroundStyle(Ink.faint)
        }.padding(.horizontal, 10).frame(height: 34).background(Ink.panel).overlay(alignment: .bottom) { Rectangle().fill(Ink.canvas).frame(height: 1) }
            .onReceive(NotificationCenter.default.publisher(for: .fitTimeline)) { _ in zoom = TimelineNSView.fit(editor.project.duration, width: width) }
            .onReceive(NotificationCenter.default.publisher(for: .zoomTimeline)) { n in zoom = min(40, max(0.05, zoom * ((n.object as? Double) ?? 1))) }
    }
    private var sep: some View { Rectangle().fill(Ink.line).frame(width: 1, height: 16).padding(.horizontal, 6) }
}
extension Notification.Name { static let fitTimeline = Notification.Name("koma.fit"), zoomTimeline = Notification.Name("koma.zoom") }

@MainActor enum SubtitleFiles {
    static let type = UTType(filenameExtension: "srt") ?? .plainText
    static func load(_ editor: Editor) {
        let p = NSOpenPanel(); p.allowedContentTypes = [type, .plainText]
        guard let u = p.ask() else { return }
        guard let s = (try? String(contentsOf: u, encoding: .utf8)) ?? (try? String(contentsOf: u, encoding: .shiftJIS)) else { editor.toast = "字幕ファイルを読めませんでした"; return }
        let cues = SubRip.parse(s)
        guard !cues.isEmpty else { editor.toast = "字幕が入っていないファイルです"; return }
        editor.edit("字幕の読み込み") { $0.addSubtitles(cues, preset: "caption") }; editor.toast = "字幕を \(cues.count) 個置きました"
    }
    static func save(_ editor: Editor) {
        let cues = editor.project.subtitleCues()
        guard !cues.isEmpty else { editor.toast = "字幕がありません"; return }
        let p = NSSavePanel(); p.allowedContentTypes = [type]; p.nameFieldStringValue = editor.project.name + ".srt"
        guard let u = p.ask() else { return }
        do { try SubRip.format(cues).write(to: u, atomically: true, encoding: .utf8); editor.toast = "字幕を保存しました" } catch { editor.toast = "保存できませんでした。\(error.localizedDescription)" }
    }
}

// MARK: - 書き出し

struct ExportView: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var s = ExportSettings()
    @State private var progress: Double?
    @State private var began = Date()
    @State private var done: URL?
    @State private var error: String?
    @State private var note = ""
    @State private var exporter: Exporter?
    @State private var poster: CGImage?

    var body: some View {
        let p = editor.project
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 18) {
                ZStack { Color.black; if let poster { Image(decorative: poster, scale: 2).resizable().aspectRatio(contentMode: .fit) } }.frame(width: 250, height: 250).clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 12) {
                    Text("書き出し").font(.system(size: 18, weight: .bold))
                    if let done { finished(done) } else if let progress { running(progress) } else { form(p) }
                    if let error { Text(error).font(.system(size: 12)).foregroundStyle(Ink.warn).fixedSize(horizontal: false, vertical: true) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(20)
            Rectangle().fill(Ink.canvas).frame(height: 1)
            HStack {
                Spacer()
                if done != nil { Button("閉じる") { dismiss() }.buttonStyle(MarkButton()).keyboardShortcut(.defaultAction) }
                else if progress != nil { Button("中止する") { exporter?.cancel() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction) }
                else { Button("やめる") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction); Button("保存先を選んで書き出す") { start() }.buttonStyle(MarkButton()).keyboardShortcut(.defaultAction) }
            }.padding(.horizontal, 16).frame(height: 52)
        }.frame(width: 660).background(Ink.panel).foregroundStyle(Ink.text).interactiveDismissDisabled(progress != nil)
            .task { let f = p.duration / 5; let k = 480 / Double(max(p.settings.width, p.settings.height)); poster = try? await Exporter.still(p, frame: f, size: CGSize(width: (Double(p.settings.width) * k / 2).rounded() * 2, height: (Double(p.settings.height) * k / 2).rounded() * 2)) }
    }

    @ViewBuilder private func form(_ p: Project) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PickRow(label: "形式", value: $s.format, options: ExportSettings.Format.allCases.map { ($0, $0.label) })
            if s.format != .audio {
                line("大きさ") { Chips(options: s.format == .gif ? [(270, "270p"), (360, "360p"), (480, "480p"), (540, "540p")] : [(720, "720p"), (1080, "1080p"), (1440, "1440p"), (2160, "4K")], selected: s.shortSide) { s.shortSide = $0 } }
                line("コマ数") { Chips(options: s.format == .gif ? [(10, "10"), (15, "15"), (20, "20")] : [(0, "そのまま \(p.fps)"), (24, "24"), (30, "30"), (60, "60")], selected: s.fps) { s.fps = $0 } }
            }
            if s.format == .h264 || s.format == .hevc { line("画質") { Chips(options: ExportSettings.Quality.allCases.map { ($0, $0.label) }, selected: s.quality) { s.quality = $0 } } }
            if s.format != .gif { Toggle("音の大きさを配信向けにそろえる", isOn: $s.evensLoudness).toggleStyle(.checkbox).font(.system(size: 12)) }
            let z = s.size(for: p.settings)
            Text([s.format == .audio ? nil : "\(Int(z.width)) × \(Int(z.height))", Timecode.short(seconds: p.seconds(p.duration)), s.estimatedBytes(p).map { "およそ " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }].compactMap { $0 }.joined(separator: "、")).font(.system(size: 12)).foregroundStyle(Ink.dim)
            let slots = p.tracks.filter { $0.kind == .video }.flatMap(\.clips).filter(\.isPlaceholder).count
            if slots > 0 { Text("素材の入っていない空き枠が \(slots) 個あります。そのまま書き出すと枠の絵が入ります。").font(.system(size: 12)).foregroundStyle(Ink.warn).fixedSize(horizontal: false, vertical: true) }
        }.onChange(of: s.format) { if s.format == .gif { s.shortSide = 360; s.fps = 15 } else if s.shortSide < 720 { s.shortSide = 1080; s.fps = 0 } }
    }
    private func line<C: View>(_ n: String, @ViewBuilder _ c: () -> C) -> some View { HStack(alignment: .top, spacing: 6) { Text(n).font(.system(size: 12)).foregroundStyle(Ink.dim).frame(width: 74, alignment: .leading).padding(.top, 3); c() } }
    private func running(_ v: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: v).tint(Ink.mark)
            let spent = Date().timeIntervalSince(began)
            Text(v > 0.03 ? "\(Int(v * 100))%、残りおよそ \(Timecode.short(seconds: spent / v * (1 - v)))" : (note.isEmpty ? "準備しています" : note)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Ink.dim)
        }
    }
    private func finished(_ u: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("「\(u.lastPathComponent)」を保存しました").font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            HStack { Button("再生する") { NSWorkspace.shared.open(u) }.buttonStyle(QuietButton()); Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([u]) }.buttonStyle(QuietButton()); ShareLink(item: u) { Text("共有") }.buttonStyle(QuietButton()) }
        }
    }
    private func start() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = editor.project.name + "." + s.format.fileExtension; panel.allowedContentTypes = [UTType(filenameExtension: s.format.fileExtension) ?? .data]; panel.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        guard let u = panel.ask() else { return }
        let e = Exporter(), p = editor.project, settings = s
        exporter = e; error = nil; progress = 0; note = ""; began = Date()
        // 書き出し中に Mac が眠らないようにする
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "動画の書き出し")
        Task {
            defer { ProcessInfo.processInfo.endActivity(awake) }
            do { try await e.run(p, settings, to: u, note: { s in Task { @MainActor in note = s } }) { v in Task { @MainActor in if progress != nil { progress = max(progress ?? 0, v) } } }; progress = nil; done = u }
            catch { progress = nil; self.error = error.localizedDescription }
        }
    }
}

struct MissingView: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let lost = editor.project.media.filter(\.isMissing)
        VStack(alignment: .leading, spacing: 12) {
            Text(lost.isEmpty ? "すべての素材がそろっています" : "\(lost.count) 件の素材が見つかりません").font(.system(size: 16, weight: .bold))
            if !lost.isEmpty {
                Text("ファイルを移動したり名前を変えたりすると、つながりが切れます。移した先のフォルダーを選ぶと、同じ名前のファイルにつなぎ直します。").font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                ScrollView { VStack(alignment: .leading, spacing: 4) { ForEach(lost) { Text($0.path).font(.system(size: 11)).foregroundStyle(Ink.dim).textSelection(.enabled) } }.frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 140).padding(8).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 5))
            }
            HStack {
                Spacer()
                Button(lost.isEmpty ? "閉じる" : "あとで") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                if !lost.isEmpty { Button("フォルダーを選ぶ") { let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; if let u = p.ask() { editor.relink(in: u) } }.buttonStyle(MarkButton()).keyboardShortcut(.defaultAction) }
            }
        }.padding(20).frame(width: 480).background(Ink.panel).foregroundStyle(Ink.text)
    }
}
