import AVFoundation
import KomaCore
import KomaRender
import PhotosUI
import SwiftUI

/// 曲や効果音の試し聞き
@MainActor @Observable final class SoundPlayer {
    static let shared = SoundPlayer()
    private(set) var playing: String?
    private(set) var preparing: String?
    var isPlaying: Bool { playing != nil || preparing != nil }
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var task: Task<Void, Never>?

    func play(_ s: MusicStyle) { toggle("music/\(s.id)", path: BuiltInAudio.music(s, duration: 24).path) }
    func play(effect id: String) { toggle("sfx/\(id)", path: "builtin:sfx/\(id)") }
    private func toggle(_ key: String, path: String) {
        if playing == key || preparing == key { return stop() }
        stop(); preparing = key
        task = Task {
            let url = await Task.detached(priority: .userInitiated) { try? BuiltInAudio.file(path) }.value
            guard !Task.isCancelled else { return }
            preparing = nil
            guard let url, let p = try? AVAudioPlayer(contentsOf: url) else { return }
            player = p; playing = key; p.volume = 0.9; p.play()
            try? await Task.sleep(for: .seconds(p.duration))
            if !Task.isCancelled, playing == key { stop() }
        }
    }
    func stop() { task?.cancel(); task = nil; player?.stop(); player = nil; playing = nil; preparing = nil }
}

struct MediaThumb: View {
    let item: MediaItem
    var time: Double?
    @State private var image: CGImage?
    var body: some View {
        Ink.canvas.overlay {
            if let image { Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill) }
            else if item.kind == .audio { Image(systemName: "waveform").foregroundStyle(Color(hex: 0x7CC08A)) }
        }.clipped()
        .task(id: "\(item.path)\(time ?? -1)") { image = await Thumbnails.shared.image(item, at: time ?? item.highlight ?? 0, pixels: 320) }
    }
}

struct LibraryView: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        @Bindable var editor = editor
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 2) {
                ForEach(LibraryTab.allCases) { t in
                    Button { editor.tab = t } label: {
                        VStack(spacing: 3) { Image(systemName: t.symbol).font(.system(size: 15)).frame(height: 18); Text(t.label).font(.system(size: 9.5)) }
                            .foregroundStyle(editor.tab == t ? Ink.mark : Ink.dim).frame(width: 58, height: 41).background(editor.tab == t ? Ink.raised : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(t.label).accessibilityAddTraits(editor.tab == t ? .isSelected : []).id(t)
                }
                    }
                }.onChange(of: editor.tab) { proxy.scrollTo(editor.tab) }
            }.padding(.top, 6).frame(width: 66).background(Ink.panel)
            Rectangle().fill(Ink.canvas).frame(width: 1)
            Group {
                switch editor.tab {
                case .media: MediaShelf()
                case .index: TimelineIndex()
                case .studio: StudioShelf()
                case .templates: TemplateShelf()
                case .titles: TitleShelf()
                case .transitions: TransitionShelf()
                case .filters: FilterShelf()
                case .effects: EffectShelf()
                case .overlays: OverlayShelf()
                case .audio: AudioShelf()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Ink.panel)
        }
    }
}

/// 分類の見出しと2列の見本
struct Shelf<Item: Identifiable, Tile: View>: View {
    let groups: [(String, [Item])]
    var columns = 2
    @ViewBuilder let tile: (Item) -> Tile
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(groups, id: \.0) { g in
                Text(g.0).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim).padding(.top, 6)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: columns), spacing: 10) { ForEach(g.1) { tile($0) } }
            }
        }.padding(.horizontal, 12).padding(.bottom, 16)
    }
}

struct SearchField: View {
    @Binding var text: String
    var prompt = "名前で絞り込む"
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Ink.faint)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 12))
            if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.faint) }.buttonStyle(.plain).accessibilityLabel("検索を消す") }
        }.padding(.horizontal, 8).frame(height: 26).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 5))
    }
}

// MARK: 素材

struct MediaShelf: View {
    @Environment(Editor.self) private var editor
    @State private var picked: Set<UUID> = []
    @State private var photos: [PhotosPickerItem] = []
    @State private var filter = "すべて"
    @State private var isTargeted = false
    @State private var hovered: UUID?
    @State private var opened: UUID?
    @State private var query = ""
    @State private var bin: String?
    @State private var smartID: UUID?
    private var smart: MediaQuery? { editor.project.smartBins?.first(where:{ $0.id == smartID }) }
    @State private var order = "読み込み順"
    private var bins: [String] { Set(editor.project.media.compactMap(\.bin)).sorted() }

    private var items: [MediaItem] {
        let search = smart
        let inUse = filter == "未使用" || search?.used != nil ? used : []
        let result = editor.project.media.filter { m in
            !BuiltInAudio.isBuiltIn(m.path) && !m.isStacked &&
            (bin == nil || m.bin == bin) && m.matches(query) && (search?.accepts(m,used:inUse) ?? true)
        }.filter { m in
            switch filter {
            case "写真": m.kind == .photo
            case "動画": m.kind == .video
            case "音": m.kind == .audio
            case "お気に入り": m.isFavorite
            case "未使用": !inUse.contains(m.id)
            default: true
            }
        }
        switch order {
        case "名前順": return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case "撮影日順": return result.sorted { ($0.createdAt ?? .distantFuture) < ($1.createdAt ?? .distantFuture) }
        case "長い順": return result.sorted { $0.duration > $1.duration }
        case "評価順": return result.sorted { ($0.log?.rating ?? 0) > ($1.log?.rating ?? 0) }
        default: return result
        }
    }
    private func move(_ ids: Set<UUID>, into name: String?) {
        editor.edit("素材を分類") { p in
            for i in p.media.indices where ids.contains(p.media[i].id) { p.media[i].bin = name }
        }
        picked = []
    }
    private func newBin(_ ids: Set<UUID>) {
        let alert = NSAlert(); alert.messageText = "分類の名前"; alert.informativeText = "選んだ素材をまとめます。元のファイルは移動しません。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 248, height: 24))
        alert.accessoryView = field; alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "まとめる"); alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { move(ids, into: String(name.prefix(80))) }
    }
    private var slots: [Clip] { editor.project.tracks.filter { $0.kind == .video }.flatMap(\.clips).filter(\.isPlaceholder).sorted { $0.start < $1.start } }
    private var used: Set<UUID> { editor.project.allUsedMedia }

    var body: some View {
        let used = used
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button { editor.pickFiles { editor.importMedia($0) } } label: { Label("読み込む", systemImage: "plus") }.buttonStyle(MarkButton())
                PhotosPicker(selection: $photos, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) { Text("写真アプリ") }.buttonStyle(QuietButton())
                Spacer()
                if !editor.project.media.isEmpty {
                    IconButton(symbol:"film.stack",name:"表示・選択中の素材をテープで下見") {
                        editor.tools(.reel,reel:chosen.map(\.id))
                    }.disabled(chosen.isEmpty)
                }
            }
            if !editor.project.media.isEmpty {
                HStack(spacing: 6) {
                    SearchField(text: $query, prompt: "素材を検索")
                    Menu {
                        Button("全分類") { bin = nil; smartID = nil }
                        Button("表示・選択中の素材をテープで下見…") { editor.tools(.reel,reel:chosen.map(\.id)) }.disabled(chosen.isEmpty)
                        Button("素材台帳・条件の保存…") { editor.loggingID = picked.first; editor.tools(.mediaLog) }
                        if let rules = editor.project.smartBins, !rules.isEmpty {
                            Section("スマート分類") {
                                ForEach(rules) { rule in
                                    Button(rule.name) { smartID = rule.id; bin = nil; filter = "すべて"; query = "" }
                                }
                            }
                        }
                        ForEach(bins, id: \.self) { name in Button(name) { bin = name; smartID = nil } }
                        if !picked.isEmpty {
                            Divider()
                            Button("選択を新しい分類へ…") { newBin(picked) }
                        }
                    } label: { Label(smart?.name ?? bin ?? "分類", systemImage: smart == nil ? "folder" : "folder.badge.gearshape").lineLimit(1).font(.system(size: 11)) }
                        .menuStyle(.borderlessButton).frame(maxWidth: 84)
                    Menu {
                        Picker("並び順", selection: $order) {
                            ForEach(["読み込み順", "名前順", "撮影日順", "長い順", "評価順"], id: \.self) { Text($0) }
                        }.pickerStyle(.inline)
                    } label: { Image(systemName: "arrow.up.arrow.down").font(.system(size: 11)) }
                        .menuStyle(.borderlessButton).fixedSize().help("並び順")
                }
            }
            Chips(options: ["すべて", "写真", "動画", "音", "お気に入り", "未使用"].map { ($0, $0) }, selected: filter) { filter = $0 }
            StackRow()
            if editor.analyzing > 0 { Text("写りを調べています（残り \(editor.analyzing)）").font(.system(size: 11)).foregroundStyle(Ink.faint) }
            if items.isEmpty {
                Text(editor.project.media.isEmpty ? "写真・動画・音楽をここに落としてください。フォルダーごとでも入ります。" : "あてはまる素材はありません。").font(.system(size: 12)).foregroundStyle(Ink.dim).padding(.top, 12).fixedSize(horizontal: false, vertical: true)
                Spacer()
            } else {
                SteadyScroll {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) { ForEach(items) { cell($0, isUsed: used.contains($0.id)) } }.padding(.bottom, 12)
                }
                if (2...Multicam.limit).contains(chosen.count), chosen.allSatisfy({ $0.kind == .video }) {
                    Button { editor.openMulticam(chosen) } label: {
                        Label("マルチカムで編集（\(chosen.count) 台）", systemImage: "rectangle.split.2x2")
                    }.buttonStyle(MarkButton(wide: true)).help("共通の音で同期し、カメラを切り替えながらカットします")
                }
                HStack(spacing: 6) {
                    if picked.count == 1, let m = items.first(where: { picked.contains($0.id) }), slots.isEmpty { Button("下見する") { editor.preview(m) }.buttonStyle(MarkButton(wide: true)).help("大きく映して、使う範囲を選びます") }
                    if let slot = slots.first { Button("空き枠に入れる") { editor.fill(from: slot.id, with: Self.spread(chosen, slots.count, isWhole: picked.isEmpty)); picked = [] }.buttonStyle(MarkButton(wide: true)).help("選んだ素材（選んでいなければ全部）を、空き枠へ順番に入れます") }
                    Button(picked.isEmpty ? "すべて並べる" : "\(picked.count) 個を並べる") { editor.addToTimeline(chosen); picked = [] }.buttonStyle(QuietButton(wide: true))
                }
            }
        }
        .padding(12).frame(maxHeight: .infinity, alignment: .top)
        .dropDestination(for: URL.self) { u, _ in editor.importMedia(u); return true } isTargeted: { isTargeted = $0 }
        .overlay { if isTargeted { RoundedRectangle(cornerRadius: 6).strokeBorder(Ink.mark, style: StrokeStyle(lineWidth: 2, dash: [6, 5])).padding(4).allowsHitTesting(false) } }
        .onChange(of: filter) { picked = [] }
        .onChange(of: query) { picked = [] }
        .onChange(of: bin) { picked = [] }
        .onChange(of: bins) { if let bin, !bins.contains(bin) { self.bin = nil } }
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            let list = photos; photos = []
            Task {
                var urls: [URL] = []
                for (i, p) in list.enumerated() {
                    editor.busy = ("写真アプリから取り込んでいます（\(i + 1) / \(list.count)）", Double(i) / Double(list.count))
                    if let f = try? await p.loadTransferable(type: PickedFile.self) { urls.append(f.url) }
                }
                editor.busy = nil
                if urls.count < list.count { editor.toast = "\(list.count - urls.count) 件は取り込めませんでした" }
                if !urls.isEmpty { editor.importMedia(urls) }
            }
        }
    }
    /// 全部を入れようとして枠が足りないときは、頭から埋めずに全体から均等に選ぶ
    private static func spread(_ all: [MediaItem], _ n: Int, isWhole: Bool) -> [MediaItem] {
        let v = all.filter { $0.kind != .audio }
        return isWhole && v.count > n ? (0..<n).map { v[$0 * v.count / n] } : v
    }
    private var chosen: [MediaItem] { picked.isEmpty ? items : items.filter { picked.contains($0.id) } }

    private func cell(_ m: MediaItem, isUsed: Bool) -> some View {
        MediaThumb(item: m).aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 3) {
                    if m.kind != .photo { Text(Timecode.short(seconds: m.duration)).font(.system(size: 9, weight: .semibold).monospacedDigit()).padding(.horizontal, 3).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 2)) }
                    if let x = m.log, x.color != .none { Circle().fill(x.color.swatch).frame(width:7,height:7) }
                    if m.isFavorite { Image(systemName: "heart.fill").font(.system(size: 9)).foregroundStyle(Ink.mark) }
                }.padding(3)
            }
            .overlay(alignment: .topTrailing) {
                if m.isMissing { Image(systemName: "questionmark.circle.fill").foregroundStyle(Ink.warn).padding(3).help("ファイルが見つかりません") }
                else if isUsed { Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(.white, .black.opacity(0.55)).padding(3).help("タイムラインで使っています") }
            }
            .overlay(alignment: .bottomTrailing) {
                if let s = m.stackID {
                    Button { opened = s } label: { HStack(spacing: 2) { Image(systemName: "square.stack"); Text("\(editor.project.stack(s).count)") }.font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Ink.onMark).padding(.horizontal, 5).frame(height: 17).background(Ink.mark, in: RoundedRectangle(cornerRadius: 3)) }.buttonStyle(.plain).padding(3)
                        .help("似た写真を見比べて選び直す").accessibilityLabel("似た写真を見比べる")
                        .popover(isPresented: Binding(get: { opened == s }, set: { if !$0 { opened = nil } }), arrowEdge: .trailing) { StackPicker(stack: s) { opened = nil }.environment(editor) }
                }
            }
            .overlay(alignment: .topLeading) {
                if editor.playback.previews.contains(m) {
                    Image(systemName: "bolt.fill").font(.system(size: 9)).foregroundStyle(Ink.mark).padding(4)
                        .background(.black.opacity(0.7), in: Circle()).padding(3).help("再生用の軽量ファイルあり")
                }
            }
            .overlay(alignment: .bottom) { if m.hasUseRange, m.duration > 0 { GeometryReader { g in let r = m.useRange; Rectangle().fill(Ink.mark).frame(width: max(3, g.size.width * (r.upperBound - r.lowerBound) / m.duration), height: 3).offset(x: g.size.width * r.lowerBound / m.duration, y: g.size.height - 3) }.allowsHitTesting(false) } }
            .overlay { if hovered == m.id, !m.isMissing { Button { picked = [m.id]; editor.preview(m) } label: { Image(systemName: m.kind == .photo ? "eye.fill" : "play.fill").font(.system(size: 13)).foregroundStyle(.white).frame(width: 32, height: 32).background(.black.opacity(0.62), in: Circle()) }.buttonStyle(.plain).help("下見する").accessibilityLabel("\(m.name)を下見する") } }
            .onHover { if $0 { hovered = m.id } else if hovered == m.id { hovered = nil } }
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(picked.contains(m.id) ? Ink.mark : .clear, lineWidth: 2.5))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { editor.addToTimeline([m], at: m.kind == .audio ? nil : editor.playhead); picked = [] }
            .simultaneousGesture(TapGesture().onEnded {
                let modifiers = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
                if modifiers.contains(.command) { if picked.contains(m.id) { picked.remove(m.id) } else { picked.insert(m.id) } }
                else if modifiers.contains(.shift), let a = items.firstIndex(where: { picked.contains($0.id) }), let b = items.firstIndex(where: { $0.id == m.id }) { picked.formUnion(items[min(a, b)...max(a, b)].map(\.id)) }
                else { picked = [m.id]; if editor.source != nil { editor.preview(m) } }
            })
            .onDrag { NSItemProvider(object: Part.media(picked.contains(m.id) ? chosen.map(\.id) : [m.id]).token as NSString) }
            .help(m.name)
            .contextMenu {
                Button("下見する") { editor.preview(m) }
                Button("素材テープで下見…") { editor.tools(.reel,reel:picked.contains(m.id) ? chosen.map(\.id):[m.id]) }
                Button("素材台帳で開く…") { editor.loggingID = m.id; editor.tools(.mediaLog) }
                if m.kind == .video {
                    Button("軽量ファイルを作る…") { editor.offerProxies(picked.contains(m.id) ? chosen : [m]) }
                }
                Button("再生位置に入れる") { editor.addToTimeline([m], at: editor.playhead) }
                Button("最後に入れる") { editor.addToTimeline([m]) }
                if let c = editor.single, c.mediaID != nil || c.isPlaceholder { Button("選択中のクリップと差し替える") { editor.edit("差し替え") { $0.replaceMedia(c.id, with: m) } } }
                Divider()
                Menu("分類に移す") {
                    let ids = picked.contains(m.id) ? picked : [m.id]
                    Button("新しい分類…") { newBin(ids) }
                    ForEach(bins, id: \.self) { name in Button(name) { move(ids, into: name) } }
                    Button("分類を外す") { move(ids, into: nil) }
                }
                Button(m.isFavorite ? "お気に入りから外す" : "お気に入り") { editor.toggleFavorite(m.id) }
                Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([m.url]) }
                Divider()
                Button("素材から外す", role: .destructive) { editor.removeMedia(picked.contains(m.id) ? picked : [m.id]); picked = [] }
            }
            .accessibilityLabel(m.name)
    }
}

// MARK: 部品

struct TemplateShelf: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        SteadyScroll {
            VStack(alignment: .leading, spacing: 10) {
                Text("選ぶと、いまの素材で作り直せます。").font(.system(size: 12)).foregroundStyle(Ink.dim)
                ForEach(ProjectTemplates.categories, id: \.self) { c in
                    Text(c).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim).padding(.top, 6)
                    TemplateGrid(templates: ProjectTemplates.all.filter { $0.category == c }, width: 116) { t in WizardDraft.shared.items = []; editor.sheet = .wizard(t.id) }
                }
            }.padding(12)
        }
    }
}

struct TitleShelf: View {
    @State private var query = ""
    private var groups: [(String, [TitlePreset])] {
        var order: [String] = [], map: [String: [TitlePreset]] = [:]
        for t in TitlePresets.all where query.isEmpty || t.label.contains(query) || t.category.contains(query) { if map[t.category] == nil { order.append(t.category) }; map[t.category, default: []].append(t) }
        return order.map { ($0, map[$0]!) }
    }
    var body: some View {
        VStack(spacing: 6) {
            SearchField(text: $query).padding(.horizontal, 12).padding(.top, 12)
            SteadyScroll {
                Shelf(groups: groups) { t in
                    PartTile(part: .title(t.id), label: t.label) { LiveTile(key: "title/\(t.id)", still: t.seconds * 0.7, length: t.seconds) { PreviewRenderer.title(t.spec, time: $0, duration: t.seconds, size: CGSize(width: 224, height: 126)) } }
                }
            }
        }
    }
}

struct TransitionShelf: View {
    @Environment(Editor.self) private var editor
    @State private var query = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SearchField(text: $query).padding(.horizontal, 12).padding(.top, 12)
            Text("クリックで再生位置に近い切れ目に入ります。").font(.system(size: 11)).foregroundStyle(Ink.faint).padding(.horizontal, 12)
            SteadyScroll {
                Shelf(groups: Catalog.grouped(Catalog.transitions.filter { query.isEmpty || $0.label.contains(query) || $0.category.contains(query) }).map { ($0.category, $0.entries) }) { t in
                    PartTile(part: .transition(t.id), label: t.label, isOn: editor.pickedTransition.flatMap { editor.project.clip($0)?.transition?.type } == t.id) {
                        LiveTile(key: "tr/\(t.id)", still: 0.75, length: 1.6, fps: 20) { PreviewRenderer.transition(t.id, progress: (($0 - 0.3) / 1).clamped(to: 0...1), size: CGSize(width: 224, height: 126), from: 3, to: 7) }
                    }
                }
            }
        }
    }
}

struct FilterShelf: View {
    @Environment(Editor.self) private var editor
    private static func grouped<T>(_ list: [T], _ name: (T) -> String) -> [(String, [T])] {
        var order: [String] = [], map: [String: [T]] = [:]
        for f in list { if map[name(f)] == nil { order.append(name(f)) }; map[name(f), default: []].append(f) }
        return order.map { ($0, map[$0]!) }
    }
    private static let filters = grouped(Filters.all) { $0.category }, films = grouped(Films.all) { $0.group }
    nonisolated private static let size = CGSize(width: 224, height: 126)
    /// 選んでいるクリップの絵で見本を出す
    private var sample: MediaItem? { (editor.single ?? editor.project.mainTrack?.clip(at: editor.playhead)).flatMap { editor.project.mediaItem(for: $0) }.flatMap { $0.kind == .photo ? $0 : nil } }
    /// 見本の枠に合わせた写真
    nonisolated private static func base(_ m: MediaItem?) -> CIImage? {
        m.flatMap { ImageStore.shared.image($0.path, maxPixel: 256) }.map { i in
            let k = max(size.width / i.extent.width, size.height / i.extent.height)
            return i.transformed(by: CGAffineTransform(scaleX: k, y: k)).transformed(by: CGAffineTransform(translationX: (size.width - i.extent.width * k) / 2, y: (size.height - i.extent.height * k) / 2)).cropped(to: CGRect(origin: .zero, size: size))
        }
    }
    var body: some View {
        let m = sample, c = editor.selectedClips.first
        VStack(spacing: 0) {
            Chips(options: [(0,"フィルター"), (1,"フィルム"), (2,"スコープ")],
                  selected: editor.showsScopes ? 2 : (editor.showsFilms ? 1 : 0)) { pick in
                if pick == 2 { editor.openScopes() }
                else { editor.showsFilms = pick == 1 }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.top, 12)
            if editor.showsScopes { ScopeShelf() }
            else { filterContent(m, c) }
        }
    }

    private func filterContent(_ m: MediaItem?, _ c: Clip?) -> some View {
        SteadyScroll {
                if editor.showsFilms {
                    HStack { Button("フィルムなし") { editor.applyFilm(nil, to: editor.selection) }.buttonStyle(QuietButton()).disabled(editor.selection.isEmpty); Spacer() }.padding(12)
                    Shelf(groups: Self.films) { f in
                        PartTile(part: .film(f.id), label: f.label, isOn: c?.film?.stock == f.id) {
                            LiveTile(key: "film/\(f.id)/\(m?.path ?? "")", size: Self.size, still: 0, length: 1.5, fps: 12) { PreviewRenderer.film(f.id, time: $0, size: Self.size, base: Self.base(m)) }
                        }.help(f.note)
                    }
                } else {
                    HStack {
                        Button("フィルターなし") { editor.applyFilter(nil, to: editor.selection) }.buttonStyle(QuietButton()).disabled(editor.selection.isEmpty)
                        Button("LUT を読み込む") { pickLUT() }.buttonStyle(QuietButton()).disabled(editor.selection.isEmpty)
                        Spacer()
                    }.padding(12)
                    Shelf(groups: Self.filters) { f in
                        PartTile(part: .filter(f.id), label: f.label, isOn: c?.filterID == f.id) {
                            LiveTile(key: "filter/\(f.id)/\(m?.path ?? "")", size: Self.size, still: 0, length: 0.1, fps: 4) { _ in PreviewRenderer.filter(f.id, size: Self.size, base: Self.base(m)) }
                        }
                    }
                }
        }.id(editor.showsFilms)
    }
    private func pickLUT() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.init(filenameExtension: "cube") ?? .data]; p.message = "色の変換表（.cube）を選びます"
        guard let u = p.ask() else { return }
        guard LUTStore.shared.table(u.path, reload: true) != nil else { editor.toast = "この LUT は読み込めません。3D 形式の .cube を選んでください"; return }
        editor.change("LUT", merging: false) { $0.lutPath = u.path; $0.lutAmount = 1 }; editor.panel = .color
    }
}

struct EffectShelf: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        SteadyScroll {
            HStack { Button("調整レイヤーを置く") { editor.add(.adjustment) }.buttonStyle(QuietButton()).help("下にあるクリップすべてに、まとめて色やエフェクトをかけるクリップです"); Spacer() }.padding(12)
            Shelf(groups: Catalog.grouped(Catalog.effects).map { ($0.category, $0.entries) }) { e in
                PartTile(part: .effect(e.id), label: e.label, isOn: editor.selectedClips.first?.effects.contains { $0.type == e.id } ?? false) {
                    LiveTile(key: "fx/\(e.id)", still: 1.07, length: 2) { PreviewRenderer.effect(e.id, time: $0, size: CGSize(width: 224, height: 126)) }
                }
            }
        }
    }
}

struct OverlayShelf: View {
    struct Back: Identifiable { let id: String; let label: String; let spec: BackgroundSpec }
    private static func back(_ name: String, _ style: BackgroundSpec.Style, _ a: String, _ b: String, _ angle: Double = 90) -> Back { Back(id: name, label: name, spec: BackgroundSpec(style, RGBA(hex: a), RGBA(hex: b), angle: angle)) }
    static let backs: [Back] = [
        back("黒", .solid, "#000000", "#000000"), back("白", .solid, "#FFFFFF", "#FFFFFF"), back("朝焼け", .linear, "#FFB199", "#5B6CFF"), back("夜空", .linear, "#0B1026", "#3B3B98"),
        back("ソーダ", .linear, "#A1FFCE", "#4CC3FF", 45), back("いちご", .radial, "#FFE3EC", "#FF7FAE"), back("ゆらぐ夕暮れ", .mesh, "#FF7A59", "#6C5CE7"), back("ゆらぐ海", .mesh, "#1CD8D2", "#0F4C81"),
        back("ストライプ", .stripes, "#FFD84D", "#FFC22E", 45), back("水玉", .dots, "#FFE27A", "#FFC22E"), back("和紙", .paper, "#F2EADA", "#D9CDB4"), back("方眼", .grid, "#FBFAF5", "#C9D7E8"),
        back("放射", .rays, "#FF5D52", "#FF8A5C"), back("ざらつき", .noise, "#1B1C1E", "#34363B"),
    ]
    var body: some View {
        SteadyScroll {
            Shelf(groups: Catalog.grouped(Catalog.overlays).map { ($0.category, $0.entries) }) { o in
                PartTile(part: .overlay(o.id), label: o.label) { LiveTile(key: "ov/\(o.id)", still: 2.4, length: 4) { PreviewRenderer.overlay(o.id, time: $0, size: CGSize(width: 224, height: 126)) } }
            }.padding(.top, 6)
            Shelf(groups: [("背景", Self.backs)], columns: 3) { b in
                PartTile(part: .background(b.spec), label: b.label) { LiveTile(key: "bg/\(b.id)", size: CGSize(width: 160, height: 90), still: 1, length: 4) { FrameRenderer.shared.background(b.spec, size: CGSize(width: 160, height: 90), time: $0) } }
            }
        }
    }
}

struct AudioShelf: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Chips(options: [(false, "音楽・効果音"), (true, "ミキサー")], selected: editor.showMixer) { editor.showMixer = $0 }
                Spacer(minLength: 0)
            }.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
            if editor.showMixer { MixerShelf() } else { SoundShelf() }
        }
    }
}

private struct SoundShelf: View {
    @Environment(Editor.self) private var editor
    @State private var player = SoundPlayer.shared
    var body: some View {
        SteadyScroll {
            VStack(alignment: .leading, spacing: 4) {
                Button { editor.tools(.midi) } label: { Label("MIDI・ピアノロール…",systemImage:"pianokeys") }.buttonStyle(QuietButton(wide:true)).padding(.bottom,6)
                Button { editor.openBeat() } label: { Label("ビートを作る…", systemImage: "pianokeys") }.buttonStyle(QuietButton(wide: true)).padding(.bottom, 8)
                Text("BGM").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim)
                Text("映像の長さに合わせて作られ、最後まできれいに終わります。権利を気にせず使えます。").font(.system(size: 11)).foregroundStyle(Ink.faint).fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
                ForEach(Music.styles) { s in row("music/\(s.id)", s.name, "\(s.mood)、\(Int(s.bpm)) BPM", .music(s.id)) { player.play(s) } }
                ForEach(Catalog.grouped(SoundEffects.all), id: \.category) { g in
                    Text("効果音 \(g.category)").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim).padding(.top, 12)
                    ForEach(g.entries) { e in row("sfx/\(e.id)", e.label, "\(String(format: "%.1f", e.value)) 秒", .sound(e.id)) { player.play(effect: e.id) } }
                }
            }.padding(12)
        }.onDisappear { player.stop() }
    }
    private func row(_ key: String, _ name: String, _ note: String, _ part: Part, play: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Button(action: play) {
                ZStack { Circle().fill(Ink.raised); if player.preparing == key { ProgressView().controlSize(.mini) } else { Image(systemName: player.playing == key ? "stop.fill" : "play.fill").font(.system(size: 9)).foregroundStyle(player.playing == key ? Ink.mark : Ink.text) } }.frame(width: 24, height: 24)
            }.buttonStyle(.plain).accessibilityLabel("\(name)を試し聞き")
            VStack(alignment: .leading, spacing: 1) { Text(name).font(.system(size: 12)); Text(note).font(.system(size: 10)).foregroundStyle(Ink.faint) }
            Spacer()
            IconButton(symbol: "plus", name: "\(name)を追加", size: 11) { player.stop(); editor.add(part) }
        }.padding(.vertical, 3).contentShape(Rectangle()).onDrag { NSItemProvider(object: part.token as NSString) }
    }
}
