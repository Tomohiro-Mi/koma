import KomaCore
import KomaRender
import SwiftUI

struct StartPanel: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("編集を始める").font(.system(size: 22, weight: .bold)).foregroundStyle(Ink.text)
                Spacer()
                Text("ここに映像・写真・音声をドロップ").font(.system(size: 12)).foregroundStyle(Ink.dim)
            }
            HStack(spacing: 12) {
                starter("映像を編集", "サイズとコマ数を選択", "timeline.selection", 0xFFB224) { editor.sheet = .create([]) }
                starter("縦型ショート", "9:16 で始める", "rectangle.portrait", 0x69DBBE) { editor.newEmpty(.portrait) }
                starter("インタビュー", "本編・差し込み・声・音楽", "mic", 0x88BDFF) { editor.startTalk() }
                starter("素材から始める", "ファイルやフォルダーを選択", "folder.badge.plus", 0xBDACFF) {
                    editor.pickFiles { editor.sheet = .create($0) }
                }
            }
            StudioIntroduction()
        }.padding(.bottom, 26)
    }
    private func starter(_ name: String, _ note: String, _ symbol: String, _ hex: Int, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: symbol).font(.system(size: 20, weight: .medium)).frame(height: 26).foregroundStyle(Color(hex: hex))
                    Spacer(); Image(systemName: "arrow.up.right").font(.system(size: 12)).foregroundStyle(Ink.dim)
                }.padding(.bottom, 7)
                Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.text)
                Text(note).font(.system(size: 11)).foregroundStyle(Ink.dim).lineLimit(1).minimumScaleFactor(0.8)
            }.padding(15).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(StartButton())
    }
}

private struct StudioIntroduction: View {
    @Environment(Editor.self) private var editor
    nonisolated private static let plan = RenderPlan(StudioDemo.make())

    var body: some View {
        Button { editor.startDemo() } label: {
            HStack(spacing: 18) {
                LiveTile(key: "studio-intro-v2", size: CGSize(width: 480, height: 270), still: 1.4, length: 9, fps: 15) { t in
                    PreviewRenderer.project(Self.plan, frame: t*30, size: CGSize(width: 480, height: 270))
                }.frame(width: 200, height: 112.5).clipShape(RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 6) {
                    Text("練習プロジェクト   /   9 秒").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(hex: 0xC7B7FF))
                    Text("モーションと 3D を試す").font(.system(size: 17, weight: .semibold)).foregroundStyle(Ink.text)
                    Text("立体の色や動き、グラフの数値を変えてみましょう。自分用のコピーが開きます。")
                        .font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                Image(systemName: "arrow.right.circle.fill").font(.system(size: 24)).foregroundStyle(Ink.text)
            }.padding(10).padding(.trailing, 12).contentShape(Rectangle())
        }.buttonStyle(StartButton()).accessibilityLabel("モーションと 3D を試す")
    }
}

private struct StartButton: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.background(hover ? Ink.raised : Ink.panel, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(hover ? Ink.dim : Ink.line, lineWidth: 1))
            .opacity(c.isPressed ? 0.78 : 1).onHover { hover = $0 }
    }
}

extension Editor {
    func startDemo() {
        let demo = StudioDemo.make()
        open(demo)
        guard project.id == demo.id, let model = demo.tracks.first?.clips.first else { return }
        selection = [model.id]; panel = .place; tab = .studio; playback.seek(41)
        toast = "右側で物体の色や形を変えられます。スペースで再生します"
    }

    func startTalk() {
        var p = Project(name: "インタビュー")
        p.tracks = [Track(kind: .video, name: "本編"), Track(kind: .video, name: "差し込み"),
                    Track(kind: .video, name: "題字"), Track(kind: .audio, name: "声"), Track(kind: .audio, name: "BGM")]
        open(p)
        toast = "本編を入れたら「台本・一覧」から字幕を作れます"
    }
}

struct NewProjectView: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    let files: [URL]
    @State private var destination: URL?
    @State private var name = ""
    @State private var aspect = AspectPreset.landscape
    @State private var fps: FrameRate = 30
    @State private var magnetic = true
    @State private var arrange = true
    @FocusState private var focus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新規プロジェクト").font(.system(size: 18, weight: .bold))
            TextField("名称未設定", text: $name).textFieldStyle(.plain).padding(9)
                .background(Ink.canvas, in: RoundedRectangle(cornerRadius: 6)).focused($focus)
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill(Ink.canvas)
                    let w = Double(aspect.size.0), h = Double(aspect.size.1), k = min(110 / w, 87 / h)
                    RoundedRectangle(cornerRadius: 2).fill(Ink.mark.opacity(0.1)).overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.mark))
                        .frame(width: w * k, height: h * k)
                }.frame(width: 130, height: 106)
                VStack(alignment: .leading, spacing: 9) {
                    Chips(options: AspectPreset.allCases.map { ($0, $0.label) }, selected: aspect) { aspect = $0 }
                    Text("\(aspect.size.0) × \(aspect.size.1)　\(aspect.use)").font(.system(size: 11)).foregroundStyle(Ink.dim)
                }
            }
            HStack {
                Text("毎秒のコマ数").foregroundStyle(Ink.dim)
                Chips(options: FrameRate.choices.map { ($0, $0.description) }, selected: fps) { fps = $0 }
            }
            Toggle("メインのすき間を自動で詰める", isOn: $magnetic)
            if !files.isEmpty { Toggle("読み込んだ素材をタイムラインに並べる", isOn: $arrange) }
            HStack {
                Text("保存先").foregroundStyle(Ink.dim)
                let folder = destination ?? editor.newFolder
                Button(folder.path) {
                    if let picked = editor.askForFolder(startingAt: folder) { destination = picked }
                }.buttonStyle(QuietButton()).lineLimit(1).truncationMode(.middle).help(folder.path)
            }
            Divider()
            HStack {
                Spacer()
                Button("やめる") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                Button("作成") { create() }.keyboardShortcut(.defaultAction).buttonStyle(MarkButton())
            }
        }.padding(22).font(.system(size: 12)).toggleStyle(.checkbox).frame(width: 520)
            .background(Ink.panel).foregroundStyle(Ink.text).onAppear { focus = true }
    }
    private func create() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var p = Project(name: title.isEmpty ? "名称未設定" : title, settings: .init(width: aspect.size.0, height: aspect.size.1, fps: fps))
        p.isMagnetic = magnetic
        dismiss(); editor.open(p, destination: destination)
        guard editor.project.id == p.id, !files.isEmpty else { return }
        let shouldArrange = arrange
        editor.importMedia(files) { if shouldArrange { editor.addToTimeline($0) } }
    }
}
