import AppKit
import KomaCore
import KomaRender
import SwiftUI

extension Editor {
    static let versions: VersionStore = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["KOMA_FOLDER"] != nil { return VersionStore(folder.appendingPathComponent("前の状態", isDirectory: true)) }
        #endif
        return VersionStore(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Koma/versions", isDirectory: true))
    }()
    /// いまの状態を残す。編集の妨げにならないよう、失敗しても止めない。
    func keepVersion(force: Bool = false) { if isOpen { _ = try? Self.versions.add(project, from: url, force: force) } }

    /// 前の状態に戻す。いまの状態も残すので、行き来できる。
    func restore(_ old: Project) {
        keepVersion(force: true)
        edit("前の状態に戻す") { p in let id = p.id; p = old; p.id = id }
        selection = []; playback.seek(min(playhead, max(0, project.duration - 1)))
        sheet = project.media.contains(where: \.isMissing) ? .missing : nil
        toast = "前の状態に戻しました。取り消すと、いまの状態に戻ります"
    }
    func openCopy(_ old: Project, _ date: Date) {
        var p = old; p.id = UUID(); p.name = "\(old.name) \(date.formatted(.dateTime.month(.defaultDigits).day().hour().minute().locale(Locale(identifier: "ja_JP"))))"
        sheet = nil; open(p); toast = "別の動画として開きました。元の動画はそのまま残っています"
    }
    /// 壊れて開けないファイルのかわりに、最後に残した状態を別の名前で開く
    func rescue(_ file: URL) -> Bool {
        guard let (old, date) = Self.versions.latest(for: file) else { return false }
        var p = old; p.id = UUID(); p.name = old.name + "（復元）"
        open(p)
        toast = "「\(file.lastPathComponent)」は壊れていて開けないため、\(date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "ja_JP")))) の状態を別の動画として開きました"
        return true
    }
}

struct VersionsView: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [VersionStore.Entry] = []
    @State private var picked: VersionStore.Entry?
    @State private var shown: Project?
    @State private var failed = false
    @State private var stills: [CGImage] = []

    private var days: [(String, [VersionStore.Entry])] {
        let c = Calendar.current
        var out: [(String, [VersionStore.Entry])] = []
        for e in entries {
            let n = c.isDateInToday(e.date) ? "今日" : (c.isDateInYesterday(e.date) ? "昨日" : e.date.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "ja_JP"))))
            if out.last?.0 == n { out[out.count - 1].1.append(e) } else { out.append((n, [e])) }
        }
        return out
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("前の状態").font(.system(size: 16, weight: .bold)).padding(.horizontal, 14)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(days, id: \.0) { d in
                                Text(d.0).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.dim).padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 2)
                                ForEach(d.1) { e in
                                    Button { picked = e } label: {
                                        Text(e.date, format: .dateTime.hour().minute()).font(.system(size: 13).monospacedDigit()).foregroundStyle(picked == e ? Ink.onMark : Ink.text)
                                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).frame(height: 26).background(picked == e ? Ink.mark : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityAddTraits(picked == e ? .isSelected : [])
                                }
                            }
                        }.padding(.horizontal, 8)
                    }
                }.padding(.top, 18).frame(width: 190)
                Rectangle().fill(Ink.canvas).frame(width: 1)
                VStack(alignment: .leading, spacing: 12) {
                    if entries.isEmpty { Text("残っている状態はまだありません。編集を続けると、5 分おきにここへ残ります。").font(.system(size: 13)).foregroundStyle(Ink.dim) }
                    else if failed { Text("この状態は読み込めませんでした。別の時刻を選んでください。").font(.system(size: 13)).foregroundStyle(Ink.warn) }
                    else if let p = shown {
                        ZStack { Color.black; if let i = stills.first { Image(decorative: i, scale: 2).resizable().aspectRatio(contentMode: .fit) } else if p.duration > 0 { ProgressView().controlSize(.small) } }.frame(height: 232).clipShape(RoundedRectangle(cornerRadius: 6))
                        HStack(spacing: 8) { ForEach(0..<3, id: \.self) { k in ZStack { Color.black; if stills.count > k + 1 { Image(decorative: stills[k + 1], scale: 2).resizable().aspectRatio(contentMode: .fit) } }.frame(height: 74).clipShape(RoundedRectangle(cornerRadius: 4)) } }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.name).font(.system(size: 13, weight: .semibold))
                            let longer = change(p.seconds(p.duration) - editor.project.seconds(editor.project.duration), "長い", "短い") { Timecode.short(seconds: $0) + " " }
                            let more = change(Double(count(p) - count(editor.project)), "多い", "少ない") { "\(Int($0)) 個" }
                            Text("長さ \(Timecode.short(seconds: p.seconds(p.duration)))\(longer)、クリップ \(count(p)) 個\(more)").font(.system(size: 12)).foregroundStyle(Ink.dim)
                        }
                    }
                    Spacer(minLength: 0)
                }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }.frame(height: 436)
            Rectangle().fill(Ink.canvas).frame(height: 1)
            HStack {
                Text("1 日以内はすべて、古いものは間引いて 90 日分を残します").font(.system(size: 11)).foregroundStyle(Ink.faint)
                Spacer()
                Button("閉じる") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                Button("別の動画として開く") { if let p = shown, let e = picked { editor.openCopy(p, e.date) } }.buttonStyle(QuietButton()).disabled(shown == nil)
                Button("この状態に戻す") { if let p = shown { editor.restore(p) } }.buttonStyle(MarkButton()).keyboardShortcut(.defaultAction).disabled(shown == nil)
            }.padding(.horizontal, 16).frame(height: 52)
        }.frame(width: 700).background(Ink.panel).foregroundStyle(Ink.text)
            .onAppear { editor.playback.pause(); entries = Editor.versions.list(editor.project.id); picked = entries.first }
            .task(id: picked) { await load() }
    }
    private func count(_ p: Project) -> Int { p.tracks.reduce(0) { $0 + $1.clips.count } }
    private func change(_ d: Double, _ up: String, _ down: String, _ text: (Double) -> String) -> String { abs(d) < 0.5 ? "（いまと同じ）" : "（いまより \(text(abs(d)))\(d > 0 ? up : down)）" }
    private func load() async {
        shown = nil; failed = false; stills = []
        guard let e = picked else { return }
        guard let p = try? Editor.versions.load(e, from: editor.url) else { failed = true; return }
        shown = p
        guard p.duration > 0 else { return }
        // 確かめるための絵なので、時間のかかる仕上げは省く
        var plain = p
        for t in plain.tracks.indices { for c in plain.tracks[t].clips.indices { plain.tracks[t].clips[c].isSmooth = false; plain.tracks[t].clips[c].stabilization = nil } }
        let s = p.settings.size
        for (f, side) in [(0.35, 760.0), (0.1, 320), (0.6, 320), (0.88, 320)] {
            let k = side / max(s.width, s.height)
            guard let i = try? await Exporter.still(plain, frame: Int(Double(p.duration) * f), size: CGSize(width: (s.width * k / 2).rounded() * 2, height: (s.height * k / 2).rounded() * 2)), !Task.isCancelled else { return }
            stills.append(i)
        }
    }
}
