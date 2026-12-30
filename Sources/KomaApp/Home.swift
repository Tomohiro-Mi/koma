import KomaCore
import KomaRender
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 新規作成と最近のプロジェクト、素材からの自動編集。
struct HomeView: View {
    @Environment(Editor.self) private var editor
    @State private var category = "すべて"
    @State private var isTargeted = false

    private var shown: [ProjectTemplate] { ProjectTemplates.all.filter { category == "すべて" || $0.category == category } }

    var body: some View {
        HStack(spacing: 0) {
            side.frame(width: 268).background(Ink.panel)
            Rectangle().fill(Ink.canvas).frame(width: 1)
            gallery
        }
        .background(Ink.canvas).onAppear { editor.refreshRecents() }
        .dropDestination(for: URL.self) { urls, _ in
            if let p = urls.first(where: { $0.pathExtension == "koma" }) { editor.open(file: p) } else { drop(urls) }
            return true
        } isTargeted: { isTargeted = $0 }
        .overlay { if isTargeted { RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.mark, style: StrokeStyle(lineWidth: 2, dash: [8, 6])).padding(8).allowsHitTesting(false) } }
    }
    private func drop(_ urls: [URL]) { editor.sheet = .create(urls) }

    private var side: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                KomaMark().frame(width: 34, height: 26)
                Text("Koma").font(.system(size: 22, weight: .bold)).foregroundStyle(Ink.text)
            }.padding(.horizontal, 16).padding(.top, 48).padding(.bottom, 18)
            VStack(spacing: 6) {
                Button { editor.sheet = .create([]) } label: { row("plus", "新規プロジェクト") }.buttonStyle(MarkButton(wide: true))
                Button { editor.newEmpty() } label: { row("plus.rectangle", "空のタイムラインから") }.buttonStyle(QuietButton(wide: true))
                NewFolderButton()
                Button { open() } label: { row("folder", "ファイルを開く") }.buttonStyle(QuietButton(wide: true))
                Button { GuideWindow.shared.show() } label: { row("questionmark.circle", "ユーザーガイド") }.buttonStyle(QuietButton(wide: true))
                PreviewProgress()
            }.padding(.horizontal, 12)
            Text("続きから").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim).padding(.horizontal, 16).padding(.top, 22).padding(.bottom, 6)
            if editor.recents.isEmpty {
                Text("保存したプロジェクトがここに並びます。").font(.system(size: 12)).foregroundStyle(Ink.faint).padding(.horizontal, 16).fixedSize(horizontal: false, vertical: true)
            }
            SteadyScroll {
                LazyVStack(spacing: 2) { ForEach(editor.recents) { r in RecentRow(item: r) } }.padding(.horizontal, 8)
            }
            Spacer(minLength: 0)
        }
    }
    private func row(_ symbol: String, _ text: String) -> some View { HStack { Image(systemName: symbol).frame(width: 18); Text(text); Spacer() } }
    private func open() {
        let p = NSOpenPanel(); p.allowedContentTypes = [UTType(filenameExtension: "koma") ?? .data]; p.directoryURL = Editor.folder
        if let u = p.ask() { editor.open(file: u) }
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 0) {
            SteadyScroll {
                VStack(alignment: .leading, spacing: 0) {
                    StartPanel()
                    Text("素材から自動編集").font(.system(size: 17, weight: .semibold)).foregroundStyle(Ink.text)
                    Chips(options: (["すべて"] + ProjectTemplates.categories).map { ($0, $0) }, selected: category) { category = $0 }.padding(.vertical, 12)
                    TemplateGrid(templates: shown, width: 210) { t in editor.sheet = .wizard(t.id) }
                }.padding(.horizontal, 26).padding(.top, 32).padding(.bottom, 24)
            }
        }
    }
}

struct RecentRow: View {
    let item: Editor.Recent
    @Environment(Editor.self) private var editor
    @State private var hover = false
    var body: some View {
        Button { editor.open(file: item.url) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 13)).foregroundStyle(Ink.text).lineLimit(1)
                Text(item.date, format: .dateTime.month().day().hour().minute()).font(.system(size: 11)).foregroundStyle(Ink.faint)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 6)
                .background(hover ? Ink.raised : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
            .contextMenu {
                Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                Button("前の状態に戻す…") { editor.open(file: item.url); if editor.isOpen { editor.sheet = .versions } }
                Button("ゴミ箱に入れる", role: .destructive) { editor.trash(item) }
            }
    }
}

struct TemplateGrid: View {
    let templates: [ProjectTemplate]
    var width = 200.0
    var selected: String?
    let pick: (ProjectTemplate) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 16, alignment: .top)], alignment: .leading, spacing: 18) {
            ForEach(templates) { t in TemplateCard(template: t, isOn: selected == t.id) { pick(t) } }
        }
    }
}

struct TemplateCard: View {
    let template: ProjectTemplate
    let isOn: Bool
    let pick: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    Color.black
                    TemplateTile(template: template).aspectRatio(contentMode: .fit)
                }.aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(isOn ? Ink.mark : (hover ? Ink.dim : .clear), lineWidth: isOn ? 2.5 : 1))
                Text(template.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(isOn ? Ink.mark : Ink.text).lineLimit(1)
                Text(template.summary).font(.system(size: 11)).foregroundStyle(Ink.dim).lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.accessibilityLabel("\(template.name)。\(template.summary)")
    }
}

/// フィルムの一コマを切り出した印
struct KomaMark: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, hole = w * 0.09
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: h * 0.14).fill(Ink.mark)
                ForEach(0..<4, id: \.self) { i in
                    ForEach([0.06, 0.94 - 0.13], id: \.self) { y in
                        RoundedRectangle(cornerRadius: 1).fill(Ink.panel).frame(width: hole, height: h * 0.13).offset(x: w * (0.12 + 0.223 * Double(i)), y: h * y)
                    }
                }
                Path { p in p.move(to: CGPoint(x: w * 0.41, y: h * 0.32)); p.addLine(to: CGPoint(x: w * 0.64, y: h * 0.5)); p.addLine(to: CGPoint(x: w * 0.41, y: h * 0.68)); p.closeSubpath() }.fill(Ink.panel)
            }
        }.accessibilityHidden(true)
    }
}

// MARK: - テンプレートで作る

/// 作成画面を閉じても、選んだ素材を覚えておく
@MainActor @Observable final class WizardDraft {
    static let shared = WizardDraft()
    var items: [MediaItem] = []
    var loading: String?
    var failed: [String] = []
    var analyzed = 0
    /// 似た写真は、よく撮れた1枚だけを使う
    var skipsSimilar = true
    var chosen: [MediaItem] { skipsSimilar ? items : items.map { var m = $0; m.stackID = nil; m.isStackTop = nil; return m } }
    @ObservationIgnored private var runs = 0
    func stack() async {
        runs += 1; let run = runs
        let photos = items.filter { $0.kind == .photo && !$0.isMissing }
        guard photos.count > 1 else { return }
        loading = "似た写真を探しています"
        let traits = await PhotoSense.traits(photos)
        guard run == runs else { return }
        PhotoStacks.apply(&items, traits); loading = nil
    }

    func load(_ urls: [URL]) {
        Task {
            loading = "素材を読み込んでいます"
            let r = await MediaImporter.load(urls) { n, t in Task { @MainActor in self.loading = "素材を読み込んでいます（\(n) / \(t)）" } }
            let known = Set(items.map(\.path)), fresh = r.items.filter { !known.contains($0.path) && $0.kind != .audio }
            items += fresh; failed = r.failed
            loading = "写りのよいものを調べています"
            analyzed = 0
            await Analyzer.analyze(fresh) { m in Task { @MainActor in
                self.analyzed += 1
                if let i = self.items.firstIndex(where: { $0.id == m.id }) { self.items[i] = m }
                self.loading = self.analyzed < fresh.count ? "写りのよいものを調べています（\(self.analyzed) / \(fresh.count)）" : self.loading
            } }
            while analyzed < fresh.count { try? await Task.sleep(for: .milliseconds(20)) }
            loading = nil
            await stack()
        }
    }
    /// 写真アプリから受け取ったものは、消えないように手元へ写しておく
    func load(_ picked: [PhotosPickerItem]) {
        Task {
            var urls: [URL] = []
            for (i, p) in picked.enumerated() {
                loading = "写真アプリから取り込んでいます（\(i + 1) / \(picked.count)）"
                if let f = try? await p.loadTransferable(type: PickedFile.self) { urls.append(f.url) } else { failed.append("\(i + 1) 枚目") }
            }
            loading = nil
            if !urls.isEmpty { load(urls) }
        }
    }
}

struct PickedFile: Transferable {
    let url: URL
    static let folder: URL = {
        let u = Editor.pickedFolder
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static func keep(_ file: URL) throws -> PickedFile {
        var to = folder.appendingPathComponent(file.lastPathComponent), n = 2
        let size = { (u: URL) in (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int }
        while FileManager.default.fileExists(atPath: to.path) {
            // 前に取り込んだ同じ写真なら、それを使う
            if size(to) == size(file) { return PickedFile(url: to) }
            to = folder.appendingPathComponent("\(file.deletingPathExtension().lastPathComponent)-\(n).\(file.pathExtension)"); n += 1
        }
        try FileManager.default.copyItem(at: file, to: to)
        return PickedFile(url: to)
    }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try keep($0.file) }
        FileRepresentation(importedContentType: .image) { try keep($0.file) }
    }
}
extension Editor {
    nonisolated static var pickedFolder: URL { FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Koma/写真アプリから", isDirectory: true) }
}

private struct NewFolderButton: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        Button { editor.chooseNewFolder() } label: {
            Label("保存先：" + editor.newFolder.lastPathComponent, systemImage: "folder")
                .lineLimit(1).truncationMode(.middle).font(.system(size: 12))
        }.buttonStyle(QuietButton()).help(editor.newFolder.path)
    }
}

struct WizardView: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var draft = WizardDraft.shared
    @State private var template: ProjectTemplate
    @State private var options: TemplateOptions
    @State private var category: String
    @State private var picked: [PhotosPickerItem] = []
    @State private var player = SoundPlayer.shared
    private let replacing: Bool

    init(start: String?, editor: Editor) {
        let last = editor.lastBuild
        let t = start.flatMap(ProjectTemplates.template) ?? last?.template ?? ProjectTemplates.all[0]
        _template = State(initialValue: t)
        var o = TemplateOptions(template: t)
        if let l = last, editor.isOpen { o.title = l.options.title; o.year = l.options.year }
        _options = State(initialValue: o)
        _category = State(initialValue: t.category)
        replacing = editor.isOpen
    }
    private func choose(_ t: ProjectTemplate) {
        // 自分で直した題名や縦横は、テンプレートを替えても引き継ぐ
        let old = TemplateOptions(template: template, year: options.year)
        var new = TemplateOptions(template: t, year: options.year)
        if options.title != old.title { new.title = options.title }
        if options.subtitle != old.subtitle { new.subtitle = options.subtitle }
        if options.ending != old.ending { new.ending = options.ending }
        if options.aspect != old.aspect { new.aspect = options.aspect }
        if options.music != old.music { new.music = options.music }
        template = t; options = new
    }
    private var items: [MediaItem] { draft.items }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Chips(options: ProjectTemplates.categories.map { ($0, $0) }, selected: category) { category = $0 }
                    ScrollViewReader { proxy in
                        SteadyScroll { TemplateGrid(templates: ProjectTemplates.all.filter { $0.category == category }, width: 168, selected: template.id, pick: choose).padding(3) }
                            .onAppear { proxy.scrollTo(template.id, anchor: .center) }
                    }
                }.padding(16).frame(width: 412)
                Rectangle().fill(Ink.canvas).frame(width: 1)
                SteadyScroll { settings.padding(18) }.frame(width: 440)
            }
            Rectangle().fill(Ink.canvas).frame(height: 1)
            footer
        }
        .frame(width: 853, height: 640).background(Ink.panel).foregroundStyle(Ink.text)
        .dropDestination(for: URL.self) { u, _ in draft.load(u); return true }
        .onChange(of: picked) { if !picked.isEmpty { draft.load(picked); picked = [] } }
        .onAppear { if replacing, draft.items.isEmpty { draft.items = editor.project.media.filter { $0.kind != .audio && !$0.isMissing }; if !editor.project.hasStacks { Task { await draft.stack() } } } }
        .onDisappear { player.stop() }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            TemplateTile(template: template, theme: options.themeID, aspect: options.aspect, long: 480).aspectRatio(contentMode: .fit).frame(maxWidth: .infinity).frame(height: 217)
                .background(.black).clipShape(RoundedRectangle(cornerRadius: 6))
            materials
            Divider().overlay(Ink.line)
            VStack(alignment: .leading, spacing: 8) {
                field("題名", $options.title)
                field("添える言葉", $options.subtitle)
                field("最後の言葉", $options.ending)
            }
            VStack(alignment: .leading, spacing: 8) {
                line("縦横") { Chips(options: AspectPreset.allCases.map { ($0, $0.label) }, selected: options.aspect) { options.aspect = $0 } }
                line("見た目") { Chips(options: Themes.all.map { ($0.id, $0.name) }, selected: options.themeID) { options.themeID = $0 } }
                line("テンポ") { Chips(options: TemplateOptions.Pace.allCases.map { ($0, $0.label) }, selected: options.pace) { options.pace = $0 } }
                line("長さ") {
                    VStack(alignment: .leading, spacing: 6) {
                        Chips(options: [(0, "おまかせ"), (15, "15秒"), (30, "30秒"), (60, "1分"), (90, "1分半"), (180, "3分"), (300, "5分")], selected: options.targetSeconds) { options.targetSeconds = $0 }
                        if let n = estimate { Text(n).font(.system(size: 11)).foregroundStyle(Ink.faint) }
                    }
                }
                line("BGM") { music }
                if template.usesYear {
                    line("年") {
                        Stepper(value: Binding(get: { options.year }, set: { y in
                            let old = TemplateOptions(template: template, year: options.year)
                            let fresh = TemplateOptions(template: template, year: y)
                            if options.title == old.title { options.title = fresh.title }
                            if options.subtitle == old.subtitle { options.subtitle = fresh.subtitle }
                            if options.ending == old.ending { options.ending = fresh.ending }
                            options.year = y
                        }), in: 1990...2100) { Text(verbatim: "\(options.year)年").font(.system(size: 12).monospacedDigit()) }.controlSize(.small)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Toggle("写りのよいものを優先して選ぶ", isOn: $options.picksBest)
                Toggle("似た写真は、よく撮れた 1 枚だけを使う", isOn: $draft.skipsSimilar)
                Toggle("撮影日を入れる", isOn: $options.showsDates)
                Toggle("効果音を入れる", isOn: $options.usesSoundEffects)
                Toggle("動画の元の音も残す", isOn: Binding(get: { options.originalVolume > 0 }, set: { options.originalVolume = $0 ? 0.6 : 0 }))
            }.toggleStyle(.checkbox).font(.system(size: 12))
        }
    }
    private var estimate: String? {
        guard options.targetSeconds > 0, !items.isEmpty else { return nil }
        return "素材が多いときは、この長さに収まるように選びます"
    }

    private var materials: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("ファイルを選ぶ") { editor.pickFiles { draft.load($0) } }.buttonStyle(QuietButton())
                PhotosPicker(selection: $picked, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) { Text("写真アプリから") }.buttonStyle(QuietButton())
                Spacer()
                if !items.isEmpty { Button("空にする") { draft.items = []; draft.failed = [] }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Ink.dim) }
            }
            if let l = draft.loading { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(l).font(.system(size: 11)).foregroundStyle(Ink.dim) } }
            if items.isEmpty {
                Text("写真や動画はここに落としても入ります。なしで作ると、あとから差し替えられる空き枠が並びます。").font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            } else {
                let photos = items.filter { $0.kind == .photo }.count, movies = items.count - photos
                Text([photos > 0 ? "写真 \(photos) 枚" : nil, movies > 0 ? "動画 \(movies) 本" : nil].compactMap { $0 }.joined(separator: "、")).font(.system(size: 12))
                let same = draft.chosen.filter(\.isStacked).count
                if same > 0 { Text("似た写真 \(same) 枚は使わず、素材の棚にしまっておきます").font(.system(size: 11)).foregroundStyle(Ink.dim) }
                ScrollView(.horizontal) { LazyHStack(spacing: 4) { ForEach(draft.chosen.filter { !$0.isStacked }) { m in MediaThumb(item: m).frame(width: 54, height: 40).clipShape(RoundedRectangle(cornerRadius: 3)) } }.frame(height: 40) }.scrollIndicators(.never)
            }
            if !draft.failed.isEmpty { Text("読み込めなかったファイル: \(draft.failed.prefix(4).joined(separator: "、"))\(draft.failed.count > 4 ? " ほか" : "")").font(.system(size: 11)).foregroundStyle(Ink.warn) }
        }
    }

    private var music: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chips(options: [("", "なし")] + Music.styles.map { ($0.id, $0.name) }, selected: musicID ?? "-") { id in
                options.music = id.isEmpty ? .none : .builtIn(id)
                if let s = Music.style(id) { player.play(s) } else { player.stop() }
            }
            HStack(spacing: 8) {
                Button("手持ちの曲を使う") { pickMusic() }.buttonStyle(QuietButton())
                if case .file(let m) = options.music { Text(m.name).font(.system(size: 11)).foregroundStyle(Ink.mark).lineLimit(1) }
                else if let s = Music.style(musicID) { Text(s.mood).font(.system(size: 11)).foregroundStyle(Ink.dim) }
                if player.isPlaying { Button("止める") { player.stop() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Ink.mark) }
            }
        }
    }
    private var musicID: String? { switch options.music { case .builtIn(let s): s; case .none: ""; case .file: nil } }
    private func pickMusic() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.audio]; p.message = "BGM にする曲を選びます"
        guard let u = p.ask() else { return }
        player.stop()
        Task {
            draft.loading = "曲のテンポを調べています"
            if let m = await MediaImporter.item(u) { options.music = .file(await Analyzer.analyze(m)) } else { draft.failed = [u.lastPathComponent] }
            draft.loading = nil
        }
    }

    private func field(_ name: String, _ text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 12)).foregroundStyle(Ink.dim).frame(width: 70, alignment: .leading)
            TextField(name, text: text).textFieldStyle(.plain).font(.system(size: 13)).padding(.horizontal, 8).frame(height: 26).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 4))
        }
    }
    private func line<C: View>(_ name: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(alignment: .top, spacing: 8) { Text(name).font(.system(size: 12)).foregroundStyle(Ink.dim).frame(width: 70, alignment: .leading).padding(.top, 4); c() }
    }

    private var footer: some View {
        HStack {
            if !replacing { NewFolderButton().frame(maxWidth: 360, alignment: .leading) }
            if replacing { Text("いまのタイムラインを置き換えます。取り消しで元に戻せます。").font(.system(size: 11)).foregroundStyle(Ink.dim) }
            Spacer()
            Button("やめる") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
            Button(items.isEmpty ? "空き枠で作る" : "この内容で作る") { player.stop(); editor.build(template, options, draft.chosen, replacing: replacing) }.buttonStyle(MarkButton()).keyboardShortcut(.defaultAction).disabled(draft.loading?.hasPrefix("素材を") ?? false)
        }.padding(.horizontal, 16).frame(height: 52)
    }
}
