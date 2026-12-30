import KomaCore
import SwiftUI

extension Editor {
    var cutRange: Range<Int>? { markedTime.range(duration: project.duration) }
    func markIn() { markedTime.markIn(min(playhead, max(0, project.duration - 1))) }
    func markOut() { markedTime.markOut(min(playhead, max(0, project.duration - 1))) }
    func markClip() {
        guard let c = single ?? project.mainTrack?.clip(at: playhead) else { return }
        markedTime.set(c.range)
    }
    func clearRange() { if playback.audition != nil { playback.pause() }; markedTime = CutSelection() }
    func removeTime(_ range: Range<Int>, ripple: Bool) {
        let locks = project.locksBlocking(range, ripple: ripple)
        guard locks.isEmpty else { toast = "操作するには「" + locks.joined(separator: "、") + "」のロックを外してください"; return }
        playback.pause()
        edit(ripple ? "範囲を詰める" : "範囲を空ける") { $0.removeTime(range, ripple: ripple) }
        playback.seek(range.lowerBound); clearRange()
    }
    func rollBoundary(_ delta: Int) {
        guard let id = boundaryTarget else { toast = "動かしたい境界の右側を選んでください"; return }
        var moved = 0
        edit("切り替わる位置", merging: true) { moved = $0.roll(id, by: delta) }
        if moved == 0 { toast = "素材の端まで来たか、トラックがロックされています"; return }
        playback.pause(); playback.seek(project.clip(id)?.start ?? playhead)
    }
    var boundaryTarget: UUID? {
        guard let c = single ?? project.mainTrack?.clip(at: playhead), project.previousAdjacent(c.id) != nil else { return nil }
        return c.id
    }
    func showIndex() { closePreview(); tab = .index; searchFocus += 1 }
}

struct CutCommands: View {
    let editor: Editor
    var body: some View {
        Button("ここから  I") { editor.markIn() }
        Button("ここまで  O") { editor.markOut() }
        Button("クリップを範囲にする  X") { editor.markClip() }
        if let range = editor.cutRange {
            Button("範囲を再生") { editor.playback.audition(range) }
            Button("範囲を空ける（全トラック）") { editor.removeTime(range, ripple: false) }
            Button("範囲を詰める…") { editor.pendingCut = range }
            Button("範囲を解除  Esc") { editor.clearRange() }
        }
        Divider()
        Button("手前の境界を 1 コマ左へ") { editor.rollBoundary(-1) }.keyboardShortcut("[", modifiers: [.option])
        Button("手前の境界を 1 コマ右へ") { editor.rollBoundary(1) }.keyboardShortcut("]", modifiers: [.option])
    }
}

struct CutMenu: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        HStack(spacing: 1) {
            Menu { CutCommands(editor: editor) } label: {
                Label(editor.cutRange.map { Timecode.string(frame: $0.count, fps: editor.project.fps) } ?? "範囲", systemImage: "inset.filled.rectangle")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }.menuStyle(.borderlessButton).fixedSize()
                .disabled(editor.project.duration == 0 || editor.source != nil || editor.narrator.isBusy)
                .help("I で始点、O で終点、X でクリップ全体。書き出す区間にも使えます")
            if let r = editor.cutRange {
                IconButton(symbol: "play.rectangle", name: "範囲を再生", size: 12) { editor.playback.audition(r) }
                IconButton(symbol: "xmark", name: "範囲を解除（Esc）", size: 10) { editor.clearRange() }
            }
        }.padding(.horizontal, 4)
    }
}

/// 素材の名前、発話、マーカーを一つの時間軸で探す。再生ヘッドの移動だけでは一覧を再生成しない。
struct TimelineIndex: View {
    @Environment(Editor.self) private var editor
    @State private var query = ""
    @State private var kind = "すべて"
    @State private var rows: [Entry] = []
    @FocusState private var focused: Bool
    private struct Entry: Identifiable {
        let id: UUID
        let text: String, track: String, kind: String, symbol: String
        let range: Range<Int>
        let locked: Bool
        var isMarker: Bool { kind == "目印" }
    }

    private func refresh() {
        var result: [Entry] = []
        let p = editor.project
        for t in p.tracks {
            for c in t.clips {
                let name = c.title?.texts.joined(separator: " ") ?? c.name
                let k = c.isCaption ? "字幕" : (t.kind == .audio ? "音" : "映像")
                let icon = c.isCaption ? "captions.bubble" : (c.isTitle ? "textformat" : (k == "音" ? "waveform" : "film"))
                result.append(Entry(id: c.id, text: name, track: t.name, kind: k, symbol: icon, range: c.range, locked: t.isLocked))
            }
        }
        for m in p.markers where m.kind != .beat {
            let k = m.kind == .chapter ? "章" : "マーカー"
            result.append(Entry(id: m.id, text: m.name.isEmpty ? k : m.name, track: k, kind: "目印", symbol: "flag", range: m.frame..<(m.frame + 1), locked: false))
        }
        rows = result.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
    private var matches: [Entry] {
        rows.filter { (kind == "すべて" || kind == $0.kind) && (query.isEmpty || ($0.text + " " + $0.track).localizedCaseInsensitiveContains(query)) }
    }
    var body: some View {
        let visible = matches
        VStack(alignment: .leading, spacing: 9) {
            Text("台本・一覧").font(.system(size: 14, weight: .semibold))
            SearchField(text: $query, prompt: "発言・クリップ・目印を検索").focused($focused)
            Chips(options: ["すべて", "字幕", "映像", "音", "目印"].map { ($0, $0) }, selected: kind) { kind = $0 }
            HStack {
                Text("\(visible.count) 件").foregroundStyle(Ink.dim)
                Spacer()
                Menu("字幕") {
                    Button("話し声を字幕にする") { editor.transcribe() }
                    Button("SRT を読み込む…") { SubtitleFiles.load(editor) }
                    Button("SRT を保存…") { SubtitleFiles.save(editor) }
                    Button("言語・形式と字幕の調整…") { editor.tools(.captions) }
                }.menuStyle(.borderlessButton).fixedSize()
            }
            if visible.isEmpty {
                Text(kind == "字幕" ? "「字幕」から音声を文字にするか、SRT を読み込むと、発言ごとに映像を編集できます。" : "一致する項目がありません。").foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            }
            SteadyScroll {
                LazyVStack(spacing: 3) { ForEach(visible) { row($0) } }
            }
        }.font(.system(size: 12)).foregroundStyle(Ink.text).padding(12)
            .onAppear { refresh(); if editor.searchFocus > 0 { focused = true } }
            .onChange(of: editor.revision) { refresh() }
            .onChange(of: editor.searchFocus) { focused = true }
    }

    private func visit(_ e: Entry) {
        focused = false
        editor.playback.pause(); editor.playback.seek(e.range.lowerBound)
        editor.selection = e.isMarker || e.locked ? [] : [e.id]
        if !e.isMarker { editor.panel = .place }
    }
    private func row(_ e: Entry) -> some View {
        let selected = editor.selection.contains(e.id)
        return VStack(alignment: .leading, spacing: 4) {
            Button { visit(e) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: e.symbol)
                        Text(Timecode.string(frame: e.range.lowerBound, fps: editor.project.fps)).monospacedDigit()
                        Spacer(); Text(e.track).lineLimit(1)
                        if e.locked { Image(systemName: "lock.fill") }
                    }.font(.system(size: 10.5)).foregroundStyle(selected ? Ink.mark : Ink.dim)
                    Text(e.text).lineLimit(4).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if e.kind == "字幕", selected {
                HStack(spacing: 4) {
                    IconButton(symbol: "play.fill", name: "この発言を再生", size: 10) { editor.playback.audition(e.range) }
                    Button("文字を直す") { editor.editText() }.buttonStyle(QuietButton())
                    Button("区間を詰める…") { editor.markedTime.set(e.range); editor.pendingCut = e.range }.buttonStyle(QuietButton())
                }
            }
        }.padding(8).background(selected ? Ink.line : Ink.canvas.opacity(0.62), in: RoundedRectangle(cornerRadius: 6))
        .contextMenu {
            Button("ここへ移動") { visit(e) }
            if !e.isMarker {
                Button("範囲にする") { visit(e); editor.markedTime.set(e.range) }
                Button("この区間を再生") { visit(e); editor.playback.audition(e.range) }
            } else {
                Button("名前を付ける…") { renameMarker(e) }
            }
        }
    }
    private func renameMarker(_ e: Entry) {
        let a = NSAlert(); a.messageText = "目印の名前"
        let field = NSTextField(string: e.text); field.frame.size = CGSize(width: 260, height: 24)
        a.accessoryView = field; a.window.initialFirstResponder = field
        a.addButton(withTitle: "変更"); a.addButton(withTitle: "キャンセル")
        if a.runModal() == .alertFirstButtonReturn {
            editor.edit("目印の名前") { p in if let i = p.markers.firstIndex(where: { $0.id == e.id }) { p.markers[i].name = field.stringValue } }
        }
    }
}
