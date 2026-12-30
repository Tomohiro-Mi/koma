import AppKit
import KomaCore
import KomaRender
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// 編集中のプロジェクトと、その操作
@MainActor @Observable final class Editor {
    private(set) var project = Project(name: "")
    /// 編集のたびに増える番号。表示側が、変わったかどうかを軽く知るために使う。
    private(set) var revision = 0
    private(set) var url: URL?
    var isOpen = false
    var keymap = TimelineKeymap.load()
    var loggingID: UUID?
    var reelIDs:[UUID]?
    var team: TeamSpace?
    var teamTicket: TeamSpace.Checkout?
    var teamLocal: UUID?
    func leaveTeam() { teamTicket = nil; teamLocal = nil; team = nil }
    var selection: Set<UUID> = [] { didSet { if !selection.isEmpty { pickedTransition = nil }; if isPickingColor, selection != oldValue { isPickingColor = false } } }
    /// 選んでいる切り替え（後ろ側のクリップの id）
    var pickedTransition: UUID?
    var isSnapping = true
    /// 増えるたびに、右側の文字欄へ入力を移す
    var focusText = 0
    /// 右側に出している、クリップの設定の種類
    var panel = ClipPanel.place
    var tab: LibraryTab = .media
    var showMixer = false
    var mixMeasurement: (report: MixReport, revision: Int, range: Range<Int>?)?
    var audioJob: Task<Void, Never>?
    let previewJob = PreviewJob()
    let renders = QueueDesk()
    var recentStems: URL?
    var markedTime = CutSelection()
    var pendingCut: Range<Int>?
    var searchFocus = 0
    var sheet: Sheet?
    var toast: String?
    /// 「特定の色だけ」で選んでいる色と、画面から選んでいる最中か
    var band = ColorBand.red
    var isPickingColor = false
    /// フィルターの棚で、フィルムのほうを見せるか
    var showsFilms = false { didSet { showsScopes = false } }
    var showsScopes = false
    var scopeReference: NSImage?
    var scopeSplit = 0.5
    func openScopes() {
        tab = .filters; showsScopes = true
        if let single, !single.isTitle { panel = .color }
    }
    /// 時間のかかる処理の名前と進み具合
    var busy: (text: String, progress: Double?)?
    let playback = Playback()
    let narrator = Narrator()
    let monitor = OutputMonitor()
    let remote = RemoteDesk()
    let capture = CaptureDesk()
    /// 下見している素材
    var source: SourcePreview?
    private(set) var recents: [Recent] = []
    /// 直近に使ったテンプレート（同じ素材で作り直すとき用）
    @ObservationIgnored var lastBuild: (template: ProjectTemplate, options: TemplateOptions, items: [MediaItem])?

    enum Sheet: Identifiable { case tools(EditTool?), create([URL]), collect, variants(VariantTable), beat(UUID?), multicam(Multicam), proxies([MediaItem]), export, delivery, wizard(String?), missing, versions; var id: String { switch self { case .tools: "tools"; case .create: "create"; case .collect: "collect"; case .variants: "variants"; case .beat: "beat"; case .multicam: "multicam"; case .proxies: "proxies"; case .export: "export"; case .delivery: "delivery"; case .versions: "versions"; case .wizard: "wizard"; case .missing: "missing" } } }
    struct Recent: Identifiable, Equatable { let url: URL; let name: String; let date: Date; var id: String { url.path } }

    // MARK: 取り消し

    private struct Step { let name: String; let project: Project; let selection: Set<UUID> }
    private var undoStack: [Step] = []
    private var redoStack: [Step] = []
    @ObservationIgnored private var lastEdit: (name: String, at: Date)?
    var undoName: String? { undoStack.last?.name }
    var redoName: String? { redoStack.last?.name }

    /// すべての変更はここを通る。merging が同じ操作は、続けて行うあいだ1回分にまとめる。
    func edit(_ name: String, merging: Bool = false, _ body: (inout Project) -> Void) {
        guard !narrator.isBusy else { toast = "録音を終えてから操作してください"; return }
        var next = project
        body(&next)
        guard next != project else { return }
        if next.sequenceBank != nil || next.tracks.contains(where:{ $0.clips.contains(where:{ $0.sequenceID != nil }) }) {
            do { try next.checkSequenceLinks() } catch { toast = error.localizedDescription; return }
        }
        let now = Date()
        if !(merging && lastEdit?.name == name && now.timeIntervalSince(lastEdit!.at) < 0.9) {
            undoStack.append(Step(name: name, project: project, selection: selection))
            if undoStack.count > 200 { undoStack.removeFirst() }
        }
        lastEdit = (name, now); redoStack.removeAll()
        project = next; revision += 1
        changed()
    }
    func undo() { guard !narrator.isBusy, let s = undoStack.popLast() else { return }; redoStack.append(Step(name: s.name, project: project, selection: selection)); restore(s) }
    func redo() { guard !narrator.isBusy, let s = redoStack.popLast() else { return }; undoStack.append(Step(name: s.name, project: project, selection: selection)); restore(s) }
    private func restore(_ s: Step) { lastEdit = nil; let id = project.id; project = s.project; project.id = id; revision += 1; selection = s.selection; pickedTransition = nil; changed() }

    private func changed() {
        let ids = Set(project.tracks.lazy.flatMap(\.clips).map(\.id))
        if !selection.isSubset(of: ids) { selection.formIntersection(ids) }
        if let t = pickedTransition, project.clip(t)?.transition == nil { pickedTransition = nil }
        playback.show(project)
        scheduleSave()
    }

    // MARK: 開く・保存

    static let folder: URL = {
        var u = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Koma", isDirectory: true)
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["KOMA_FOLDER"] { u = URL(fileURLWithPath: p, isDirectory: true) }
        #endif
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var savedRevision: ProjectRevision?
    private(set) var hasUnsaved = false

    private(set) var saveFailed = false
    var newFolder = Editor.folder

    func chooseNewFolder() {
        if let selected = askForFolder(startingAt: newFolder) { newFolder = selected }
    }

    func askForFolder(startingAt folder: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "保存先に指定"
        return panel.ask()
    }

    func open(_ p: Project, url: URL? = nil, destination: URL? = nil) {
        guard !capture.busy else { toast = "収録を終えてから開いてください"; return }
        guard saveNow() else { return }
        keepVersion(force: true); narrator.close(self); closePreview()
        leaveTeam()
        project = p; self.url = url ?? Self.free(p.name, in: destination ?? newFolder)
        savedRevision = url.flatMap { try? ProjectRevision.read($0) }
        if url == nil { newFolder = Self.folder }
        undoStack = []; redoStack = []; lastEdit = nil; selection = []; pickedTransition = nil; isOpen = true; tab = .media; showMixer = false; scopeReference = nil; showsScopes = false; mixMeasurement = nil; recentStems = nil; markedTime = CutSelection(); pendingCut = nil; playback.pause()
        revision += 1
        playback.seek(0); playback.show(p)
        if url == nil { hasUnsaved = true; saveNow() }
        if project.media.contains(where: \.isMissing) { sheet = .missing }
        analyzeNew(project.media)
    }

    func open(file: URL) {
        do { open(try ProjectFile.load(file), url: file); keepVersion(force: true) } catch {
            if case ProjectFile.LoadError.unreadable = error, rescue(file) { return }
            toast = "「\(file.lastPathComponent)」を開けませんでした。\(error.localizedDescription)"; refreshRecents()
        }
    }

    func closeProject() { guard !capture.busy, saveNow() else { return }; leaveTeam(); narrator.close(self); closePreview(); keepVersion(force: true); playback.close(); isOpen = false; selection = []; isPickingColor = false; refreshRecents() }

    /// 同じ名前のファイルがあれば番号を付ける（既存のものは上書きしない）
    static func free(_ name: String, in folder: URL) -> URL {
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let base = clean.isEmpty ? "名称未設定" : clean
        var u = folder.appendingPathComponent(base + ".koma"), n = 2
        while FileManager.default.fileExists(atPath: u.path) { u = folder.appendingPathComponent("\(base) \(n).koma"); n += 1 }
        return u
    }

    private func scheduleSave() {
        hasUnsaved = true; saveTask?.cancel()
        saveTask = Task { [weak self] in try? await Task.sleep(for: .seconds(1.5)); if !Task.isCancelled { self?.saveNow() } }
    }
    @discardableResult
    func saveNow() -> Bool {
        saveTask?.cancel()
        guard isOpen, hasUnsaved, let url else { return true }
        do {
            savedRevision = try ProjectRevision.save(project,to:url,expecting:savedRevision)
            hasUnsaved = false
            saveFailed = false
            Self.remember(url)
            keepVersion()
            return true
        } catch {
            saveFailed = true
            toast = "保存できませんでした。自動保存先を変更できます。\(error.localizedDescription)"
            return false
        }
    }

    func chooseSaveDestination() {
        guard isOpen, let url else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "koma") ?? .data]
        panel.nameFieldStringValue = url.lastPathComponent
        panel.directoryURL = url.deletingLastPathComponent()
        panel.canCreateDirectories = true
        panel.message = "今後の編集は選んだファイルに自動保存します。元のファイルは残ります。"
        guard let destination = panel.ask() else { return }
        changeSaveDestination(to: destination)
    }

    func changeSaveDestination(to destination: URL) {
        guard isOpen, let url else { return }
        var next = project
        // 元ファイルと復元履歴を分ける。書き込みに失敗したら保留中の自動保存も維持する。
        if destination.standardizedFileURL != url.standardizedFileURL { next.id = UUID() }
        do {
            if destination.standardizedFileURL == url.standardizedFileURL {
                savedRevision = try ProjectRevision.save(next,to:destination,expecting:savedRevision)
            } else {
                try ProjectFile.save(next,to:destination)
                savedRevision = try ProjectRevision.read(destination)
            }
            saveTask?.cancel()
            project = next
            self.url = destination
            hasUnsaved = false
            saveFailed = false
            Self.remember(destination)
            keepVersion(force: true)
            toast = "「\(destination.lastPathComponent)」に自動保存します"
        } catch {
            toast = "自動保存先を変更できませんでした。\(error.localizedDescription)"
        }
    }

    func saveCopy() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = project.name + ".koma"; panel.directoryURL = Self.folder
        guard let u = panel.ask() else { return }
        // 写しは別の動画として扱い、前の状態の記録が混ざらないようにする
        var copy = project; copy.id = UUID()
        do { try ProjectFile.save(copy, to: u); toast = "「\(u.lastPathComponent)」に書き出しました" } catch { toast = "保存できませんでした。\(error.localizedDescription)" }
    }
    func rename(_ name: String) { let n = name.trimmingCharacters(in: .whitespacesAndNewlines); if !n.isEmpty { edit("名前の変更") { $0.name = n } } }

    private static func remember(_ u: URL) {
        guard ProcessInfo.processInfo.environment["KOMA_FOLDER"] == nil else { return }
        var list = UserDefaults.standard.stringArray(forKey: "recents") ?? []
        list.removeAll { $0 == u.path }; list.insert(u.path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(40)), forKey: "recents")
    }
    func refreshRecents() {
        let inFolder = ((try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "koma" }
        var seen: Set<String> = []
        let other = ProcessInfo.processInfo.environment["KOMA_FOLDER"] != nil ? [] : (UserDefaults.standard.stringArray(forKey: "recents") ?? [])
        recents = (inFolder + other.map { URL(fileURLWithPath: $0) }).compactMap { u in
            guard seen.insert(u.standardizedFileURL.path).inserted, let d = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date else { return nil }
            return Recent(url: u, name: u.deletingPathExtension().lastPathComponent, date: d)
        }.sorted { $0.date > $1.date }
    }
    func trash(_ r: Recent) { do { try FileManager.default.trashItem(at: r.url, resultingItemURL: nil) } catch { toast = "ゴミ箱に入れられませんでした。\(error.localizedDescription)" }; refreshRecents() }

    // MARK: 素材

    func pickFiles(_ done: @escaping @MainActor ([URL]) -> Void) {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = true; panel.canChooseDirectories = true; panel.canChooseFiles = true
        panel.allowedContentTypes = MediaImporter.types; panel.prompt = "読み込む"; panel.message = "写真・動画・音楽を選びます。フォルダーごと選ぶこともできます。"
        let urls = panel.askAll(); if !urls.isEmpty { done(urls) }
    }

    /// 読み込んで素材に加える。すでにあるファイルは同じものを使う。
    func importMedia(_ urls: [URL], then: (@MainActor ([MediaItem]) -> Void)? = nil) {
        Task {
            busy = ("素材を読み込んでいます", 0)
            let r = await MediaImporter.load(urls) { n, total in Task { @MainActor in self.busy = ("素材を読み込んでいます（\(n) / \(total)）", Double(n) / Double(max(1, total))) } }
            try? await Task.sleep(for: .milliseconds(50))
            busy = nil
            let known = Dictionary(project.media.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            let fresh = r.items.filter { known[$0.path] == nil }
            if !fresh.isEmpty { edit("素材の読み込み") { $0.media += fresh } }
            if !r.failed.isEmpty { toast = "読み込めなかったファイルが \(r.failed.count) 件あります（\(r.failed.prefix(3).joined(separator: "、"))）" } else if r.items.isEmpty { toast = "読み込める写真・動画・音楽がありませんでした" }
            then?(r.items.map { known[$0.path] ?? $0 })
            analyzeNew(fresh)
            makeAutomaticProxies(fresh)
        }
    }

    private(set) var analyzing = 0
    /// 写りや拍を裏で調べる。取り消しの対象にはしない。
    func analyzeNew(_ items: [MediaItem]) {
        let targets = items.filter { !$0.isMissing && ($0.kind == .audio ? $0.beatMap == nil && !BuiltInAudio.isBuiltIn($0.path) : $0.score == nil) }
        guard !targets.isEmpty else { return }
        analyzing += targets.count
        Task {
            await Analyzer.analyze(targets) { m in Task { @MainActor in self.learned(m) } }
        }
    }
    private func learned(_ m: MediaItem) {
        analyzing = max(0, analyzing - 1)
        guard let i = project.media.firstIndex(where: { $0.id == m.id && $0.path == m.path }) else { return }
        project.media[i].score = m.score; project.media[i].isUtility = m.isUtility; project.media[i].highlight = m.highlight
        project.media[i].focusX = m.focusX; project.media[i].focusY = m.focusY
        if project.media[i].beatMap == nil { project.media[i].beatMap = m.beatMap }
        scheduleSave(); revision += 1
        // まとめてある所へ写真を足したときは、新しい分も組に入れる
        if analyzing == 0, project.hasStacks, project.media.contains(where: { $0.kind == .photo && !stacked.contains($0.id) }) { groupSimilar(quietly: true) }
        if analyzing == 0 { stacked = Set(project.media.map(\.id)) }
    }
    /// 似た写真を調べ終えた範囲
    @ObservationIgnored private var stacked: Set<UUID> = []

    func removeMedia(_ ids: Set<UUID>) {
        do { try apply("素材の削除") { try $0.removeSources(ids) } }
        catch { toast = error.localizedDescription }
    }

    // MARK: 追加

    var playhead: Int { playback.frame }
    func frames(_ s: Double) -> Int { max(1, project.frames(s)) }

    /// 素材をクリップにする。写真は 3 秒、長い動画は見どころを中心に取る。
    func clip(for m: MediaItem, at start: Int) -> Clip {
        var c = Clip(content: .media(m.id), start: start, duration: frames(m.kind == .photo ? 3 : m.duration), name: m.name)
        if m.kind != .photo, m.hasUseRange { let r = m.useRange; c.sourceStart = r.lowerBound; c.duration = max(1, Int(((r.upperBound - r.lowerBound) * Double(project.fps) + 0.001).rounded(.down))) }
        c.focusX = m.focusX ?? 0.5; c.focusY = m.focusY ?? 0.5
        if m.kind == .photo { c.motion = [.zoomIn, .zoomOut, .panLeft, .panRight][abs(m.id.hashValue) % 4]; c.motionAmount = 0.35 }
        let canvas = project.settings.aspect, a = m.aspect
        if m.kind != .audio, a / canvas < 0.62 || a / canvas > 1.75 { c.fit = .blurFill }
        if m.kind == .audio { c.audio.role = BuiltInAudio.isBuiltIn(m.path) && m.path.contains("sfx") ? .effect : (m.duration > 20 ? .music : .effect) }
        return c
    }

    func addToTimeline(_ items: [MediaItem], at frame: Int? = nil, track: Int? = nil, above: Bool = false) {
        guard !items.isEmpty else { return }
        var made: Set<UUID> = []
        edit("素材の追加") { p in
            for m in items where !p.media.contains(where: { $0.id == m.id }) { p.media.append(m) }
            let visual = items.filter { $0.kind != .audio }.map { clip(for: $0, at: frame ?? (p.mainTrack?.clips.last?.end ?? 0)) }
            let audio = items.filter { $0.kind == .audio }
            if !visual.isEmpty {
                if above { var at = frame ?? 0; for var c in visual { c.start = at; p.place(c, onTrack: nil); at += c.duration } }
                else if track == nil || track == p.mainIndex { p.insertInMain(visual, at: frame ?? (p.mainTrack?.clips.last?.end ?? 0)) }
                else { var at = frame ?? 0; for var c in visual { c.start = at; p.place(c, onTrack: track); at += c.duration } }
                made.formUnion(visual.map(\.id))
            }
            var at = frame ?? (audio.first.map { $0.duration > 20 } == true ? 0 : playhead)
            for m in audio { var c = clip(for: m, at: at); c.start = at; let t = track.flatMap { p.tracks.indices.contains($0) && p.tracks[$0].kind == .audio ? $0 : nil }; made.insert(p.place(c, onTrack: t ?? p.freeTrack(.audio, for: c.range))); at += c.duration }
        }
        selection = made
    }

    func add(_ part: Part, at frame: Int? = nil, track: Int? = nil) {
        let at = frame ?? playhead
        switch part {
        case .graphic(let kind):
            let c = GraphicSpec(kind).clip(start: at, duration: frames(4), fps: project.fps)
            put(c, "図形の追加", track)
            if frame == nil { playback.seek(c.start + min(c.duration - 1, frames(1.2))) }
        case .model(let kind):
            guard kind != .obj else { return }
            addModel(Model3D(kind), at: at, track: track)
        case .title(let id):
            guard let t = TitlePresets.preset(id) else { return }
            put(Clip(content: .title(t.spec), start: at, duration: frames(t.seconds), name: t.label), "題字の追加", track)
        case .overlay(let id):
            guard let e = Catalog.overlay(id) else { return }
            put(Clip(content: .overlay(OverlaySpec(id, amount: e.value)), start: at, duration: selectedSpan?.count ?? frames(5), name: e.label), "飾りの追加", track, start: frame == nil ? selectedSpan?.lowerBound : nil)
        case .background(let b): put(Clip(content: .background(b), start: at, duration: frames(3), name: b.style.label), "背景の追加", track ?? project.mainIndex)
        case .adjustment: put(Clip(content: .adjustment, start: at, duration: selectedSpan?.count ?? frames(5), name: "調整レイヤー"), "調整レイヤーの追加", track, start: frame == nil ? selectedSpan?.lowerBound : nil)
        case .filter(let id): applyFilter(id, to: target(frame, track))
        case .film(let id): applyFilm(id, to: target(frame, track))
        case .effect(let id): applyEffect(id, to: target(frame, track))
        case .transition(let id): applyTransition(id, near: frame, track: track)
        case .sound(let id):
            guard let m = BuiltInAudio.effect(id) else { return }
            let item = project.media.first { $0.path == m.path } ?? m
            addToTimeline([item], at: at, track: track)
        case .music(let id): addMusic(id)
        case .media(let ids): addToTimeline(ids.compactMap { project.media($0) }, at: frame, track: track)
        }
    }
    func addModel(_ model: Model3D, at: Int, track: Int? = nil) {
        if let reason = Studio3D.shared.failure { toast = reason; return }
        addScene(Scene3D(model),at:at,track:track)
    }
    func addScene(_ scene:Scene3D, at:Int, track:Int? = nil, seconds:Double = 5, orbit:Bool = true) {
        if let reason = Studio3D.shared.failure { toast = reason; return }
        var c = scene.clip(start:at,duration:frames(seconds))
        if !orbit { c.keyframes[AnimProperty.orbit.rawValue] = nil }
        put(c, "3D シーンの追加", track)
    }

    private func put(_ c: Clip, _ name: String, _ track: Int?, start: Int? = nil) {
        var c = c; if let start { c.start = start }
        let destination = track.flatMap { project.tracks.indices.contains($0) && project.tracks[$0].kind == .video && !project.tracks[$0].isLocked ? $0 : nil }
        edit(name) { $0.place(c, onTrack: destination) }
        selection = [c.id]
        // 調整レイヤーは色をかけるために置くので、色の欄から見せる
        if case .adjustment = c.content { panel = .color } else { panel = .place }
    }
    private var selectedSpan: Range<Int>? {
        let c = selectedClips.filter { !$0.isTitle }
        guard let a = c.map(\.start).min(), let b = c.map(\.end).max() else { return nil }
        return a..<b
    }
    /// 落とした位置のクリップ、なければ選択中、なければ再生位置のメイン
    private func target(_ frame: Int?, _ track: Int?) -> Set<UUID> {
        if let frame, let track, project.tracks.indices.contains(track), let c = project.tracks[track].clip(at: frame) { return selection.contains(c.id) ? selection : [c.id] }
        let v = selection.intersection(project.tracks.filter { $0.kind == .video }.flatMap(\.clips).map(\.id))
        if !v.isEmpty { return v }
        return (project.mainTrack?.clip(at: playhead)?.id).map { [$0] } ?? []
    }

    func applyFilter(_ id: String?, to ids: Set<UUID>) {
        guard !ids.isEmpty else { toast = "フィルターをかけるクリップを選んでください"; return }
        edit("フィルター") { $0.update(ids) { $0.filterID = id; if $0.filterAmount == 0 { $0.filterAmount = 1 } } }
        selection = ids; panel = .color
    }
    func applyFilm(_ id: String?, to ids: Set<UUID>) {
        guard !ids.isEmpty else { toast = "フィルムをかけるクリップを選んでください"; return }
        let look = Films.stock(id).map(FilmLook.init)
        edit(look == nil ? "フィルムを外す" : "フィルム") { $0.update(ids) { $0.film = look } }
        selection = ids; panel = .color
    }
    func applyEffect(_ id: String, to ids: Set<UUID>) {
        guard !ids.isEmpty else { toast = "エフェクトをかけるクリップを選んでください"; return }
        let v = Catalog.effect(id)?.value ?? 0.5
        edit("エフェクト") { $0.update(ids) { c in if !c.effects.contains(where: { $0.type == id }) { c.effects.append(EffectInstance(type: id, amount: v)) } } }
        selection = ids; panel = .effect
    }
    /// 選んだクリップの頭、なければ再生位置にいちばん近い切れ目に入れる
    func applyTransition(_ id: String, near frame: Int? = nil, track: Int? = nil) {
        let t = track.flatMap { project.tracks.indices.contains($0) && project.tracks[$0].kind == .video ? $0 : nil }
        var ids: [UUID] = []
        if let picked = pickedTransition { ids = [picked] }
        else if frame == nil, !selection.isEmpty { ids = selection.filter { project.previousAdjacent($0) != nil }.map { $0 } }
        if ids.isEmpty {
            let lane = t ?? project.mainIndex ?? 0, at = frame ?? playhead
            if let c = project.tracks[lane].clips.dropFirst().min(by: { abs($0.start - at) < abs($1.start - at) }) { ids = [c.id] }
        }
        guard !ids.isEmpty else { toast = "切り替えは、クリップが2つ以上並んでいる所に入れられます"; return }
        let d = frames(Catalog.transition(id)?.value ?? 0.5)
        edit("切り替え") { p in for i in ids { p.update(i) { $0.transition = TransitionSpec(type: id, duration: $0.transition?.duration ?? d) } } }
        if ids.count == 1 { selection = []; pickedTransition = ids[0]; if let c = project.clip(ids[0]) { preview(around: c.start, d) } }
    }
    /// 変えた所を少し手前から見せる
    func preview(around f: Int, _ d: Int) { if !playback.isPlaying { playback.seek(f) } }

    func addMusic(_ id: String) {
        guard let style = Music.style(id) else { return }
        let seconds = max(12, project.seconds(max(project.mainTrack?.clips.last?.end ?? 0, project.fps * 12)))
        let m = BuiltInAudio.music(style, duration: seconds)
        edit("BGM の追加") { p in
            // プリセット BGM だけを入れ替え、ユーザーが打ち込んだパターンは残す。
            let old = Set(p.audioTracks.flatMap(\.clips).filter { c in c.audio.role == .music && (p.mediaItem(for: c).map { $0.path.hasPrefix("builtin:music/") } ?? false) }.map(\.id))
            p.delete(old)
            p.media.append(m)
            var c = Clip(content: .media(m.id), start: 0, duration: p.frames(m.duration), name: m.name); c.audio.role = .music; c.audio.volume = 0.8
            p.place(c, onTrack: p.freeTrack(.audio, for: c.range))
        }
        toast = "BGM「\(style.name)」を映像の長さに合わせて作りました"
    }

    // MARK: 編集

    /// 選んだクリップ。画面の各所から何度も呼ばれるので、編集か選択が変わるまで覚えておく。
    var selectedClips: [Clip] { chosen.clips }
    /// 選んだものがすべて音のトラックにあるか
    var isAudioSelected: Bool { chosen.isAudio }
    private var chosen: Chosen {
        let key = (revision, selection)
        if let c = chosenCache, c.revision == key.0, c.selection == key.1 { return c }
        var clips: [Clip] = [], isAudio = true
        if !key.1.isEmpty { for t in project.tracks { for c in t.clips where key.1.contains(c.id) { clips.append(c); if t.kind != .audio { isAudio = false } } } }
        let made = Chosen(revision: key.0, selection: key.1, clips: clips.sorted { $0.start < $1.start }, isAudio: isAudio && !clips.isEmpty)
        chosenCache = made
        return made
    }
    private struct Chosen { let revision: Int; let selection: Set<UUID>; let clips: [Clip]; let isAudio: Bool }
    @ObservationIgnored private var chosenCache: Chosen?
    var single: Clip? { selection.count == 1 ? selectedClips.first : nil }

    /// 右側の文字欄で題字を直し始める
    func editText() {
        let isHidden = panel != .place
        panel = .place
        // 欄が出てから入力を移す
        if isHidden { Task { try? await Task.sleep(for: .milliseconds(60)); focusText += 1 } } else { focusText += 1 }
    }

    /// 選択中のクリップすべてに同じ変更をかける
    func change(_ name: String, merging: Bool = true, _ body: (inout Clip) -> Void) { let ids = selection; edit(name, merging: merging) { $0.update(ids, body) } }

    func bind<T>(_ name: String, _ path: WritableKeyPath<Clip, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { self.selectedClips.first?[keyPath: path] ?? fallback }, set: { v in self.change(name) { $0[keyPath: path] = v } })
    }
    /// キーフレームに対応した値。複数選択では、動かした分だけをそれぞれに足す。
    func bind(_ property: AnimProperty) -> Binding<Double> {
        Binding(get: { guard let c = self.selectedClips.first else { return 0 }; return c.value(property, atLocal: Double(self.playhead - c.start)) }, set: { v in
            guard let first = self.selectedClips.first else { return }
            let local = { (c: Clip) in min(max(0, self.playhead - c.start), c.duration) }
            let delta = v - first.value(property, atLocal: Double(local(first))), many = self.selection.count > 1 && (property == .x || property == .y)
            self.change(property.label) { c in let l = local(c); c.set(property, many ? c.value(property, atLocal: Double(l)) + delta : v, atLocal: l) }
        })
    }
    func keyState(_ property: AnimProperty) -> ValueRow.KeyState? {
        guard let c = single else { return nil }
        let local = min(max(0, playhead - c.start), c.duration)
        let here = c.keyframes[property.rawValue]?.contains { $0.time == local } ?? false
        return .init(isOn: c.hasKeyframes(property), isHere: here) { self.change("キーフレーム", merging: false) { if here { $0.removeKeyframe(property, at: local) } else { $0.setKeyframe(property, at: local, value: $0.value(property, atLocal: Double(local))) } } }
    }
    func jumpKeyframe(_ direction: Int) {
        guard let c = single else { return }
        let times = c.keyTimes.map { $0 + c.start }.sorted()
        if let t = direction > 0 ? times.first(where: { $0 > playhead }) : times.last(where: { $0 < playhead }) { playback.seek(t) }
    }

    /// 選択中（なければメイン）のクリップを再生位置で切る。all なら、重なっている全トラックを切る。
    func split(all: Bool = false) {
        let at = playhead, here = project.tracks.filter { !$0.isLocked }.flatMap(\.clips).filter { $0.start < at && at < $0.end }
        let chosen = project.expandingGroups(selection), main = Set(project.mainTrack?.clips.map(\.id) ?? [])
        var hit = here.filter { all || chosen.contains($0.id) }.map(\.id)
        if hit.isEmpty { hit = here.filter { main.contains($0.id) }.map(\.id) }
        if hit.isEmpty { hit = here.map(\.id) }
        guard !hit.isEmpty else { toast = "再生位置にクリップがありません"; return }
        var made: Set<UUID> = []
        edit("分割") { p in for id in hit { if let n = p.split(id, at: at) { made.insert(n) } } }
        selection = made
    }
    /// 再生位置のコマで絵を止める
    func freeze() {
        let at = playhead
        let chosen = selectedClips.filter { $0.range.contains(at) } + (project.mainTrack?.clip(at: at).map { [$0] } ?? [])
        guard let c = chosen.first(where: { project.mediaItem(for: $0)?.kind == .video }) else { toast = "止めたいコマに再生位置を合わせてください。動画のクリップで使えます"; return }
        guard !c.isFrozen else { toast = "ここはもう静止しています。長さは端を動かして変えられます"; return }
        var made: UUID?
        edit("静止") { made = $0.freeze(c.id, at: at) }
        guard let made else { toast = "このトラックは鍵がかかっています"; return }
        selection = [made]
        toast = "このコマで 2 秒止めました。長さは端を動かして変えられます"
    }
    func setStabilized(_ on: Bool) {
        let fps = project.fps
        change("手ぶれ補正", merging: false) { c in c.stabilization = on ? c.stabilization ?? Stabilization(from: c.sourceStart, to: c.sourceStart + c.sourceLength(fps: fps)) : nil }
    }
    func deleteSelection(ripple: Bool = false) {
        if let t = pickedTransition { edit("切り替えの削除") { $0.update(t) { $0.transition = nil } }; pickedTransition = nil; return }
        guard !selection.isEmpty else { return }
        let ids = project.expandingGroups(selection)
        edit("削除") { $0.delete(ids, ripple: ripple); $0.pruneEmptyTracks() }
    }
    /// 再生位置より前（または後）を切り落とす
    func trimToPlayhead(_ edge: TrimEdge) {
        let at = playhead
        let ids = selection.isEmpty ? (project.mainTrack?.clip(at: at)).map { [$0.id] } ?? [] : Array(selection)
        edit(edge == .leading ? "頭を切り落とす" : "後ろを切り落とす") { p in for id in ids { if let c = p.clip(id), c.start < at, at < c.end { p.trim(id, edge: edge, to: at) } } }
        if edge == .leading, let first = ids.first, let c = project.clip(first) { playback.seek(c.start) }
    }
    func duplicate() { var made: Set<UUID> = []; edit("複製") { made = $0.duplicate(selection) }; if !made.isEmpty { selection = made } }

    @ObservationIgnored private var clipboard: [ClipboardItem] = []
    @ObservationIgnored private(set) var styleBoard:Clip?
    @ObservationIgnored private(set) var styleFPS:FrameRate?
    var canPaste: Bool { !clipboard.isEmpty }
    var canPasteStyle: Bool { styleBoard != nil }
    func copy() { clipboard = project.expandingGroups(selection).compactMap { id in project.locate(id).map { ClipboardItem(clip: project.tracks[$0.track].clips[$0.clip], track: $0.track) } }; if let c = single { styleBoard = c;styleFPS = project.fps } }
    func cut() { copy(); deleteSelection() }
    func paste() { var made: Set<UUID> = []; edit("貼り付け") { made = $0.paste(clipboard, at: playhead) }; if !made.isEmpty { selection = made } }
    /// 見た目だけを移す
    func pasteStyle() {
        guard let s = styleBoard else { return }
        change("見た目の貼り付け", merging: false) { c in
            c.color = s.color; c.filterID = s.filterID; c.filterAmount = s.filterAmount; c.lutPath = s.lutPath; c.lutAmount = s.lutAmount; c.film = s.film
            c.effects = s.effects.map { var e = $0; e.id = UUID(); return e }
            c.opacity = s.opacity; c.blend = s.blend; c.cornerRadius = s.cornerRadius; c.borderWidth = s.borderWidth; c.borderColor = s.borderColor; c.shadow = s.shadow
            c.animIn = s.animIn; c.animOut = s.animOut; c.animLoop = s.animLoop
            if let from = s.title, var to = c.title {
                // 文字はそのままに、書体と色だけをそろえる
                let texts = to.texts, src = from.elements.filter { $0.kind == .text }
                guard !src.isEmpty else { return }
                var i = 0
                for k in to.elements.indices where to.elements[k].kind == .text { let f = src[min(i, src.count - 1)]; to.elements[k].font = f.font; to.elements[k].color = f.color; to.elements[k].color2 = f.color2; to.elements[k].strokes = f.strokes; to.elements[k].plate = f.plate; i += 1 }
                to.texts = texts; c.title = to
            }
        }
    }
    func group(_ on: Bool) { let id = on ? UUID() : nil; change(on ? "グループ化" : "グループ解除", merging: false) { $0.groupID = id } }
    func selectAll() { selection = Set(project.tracks.filter { !$0.isLocked }.flatMap(\.clips).map(\.id)) }
    func nudge(_ d: Int) { guard !selection.isEmpty else { playback.seek(playhead + d); return }; edit("移動", merging: true) { $0.move($0.expandingGroups(selection), by: d, trackDelta: 0) } }
    func jumpCut(_ direction: Int) {
        let edges = Set(project.tracks.flatMap(\.clips).flatMap { [$0.start, $0.end] } + [0]).sorted()
        if let e = direction > 0 ? edges.first(where: { $0 > playhead }) : edges.last(where: { $0 < playhead }) { playback.seek(e) }
    }
    func toggleMarker() { edit("マーカー") { p in if let i = p.markers.firstIndex(where: { $0.frame == playhead && $0.kind != .beat }) { p.markers.remove(at: i) } else { p.markers.append(Marker(frame: playhead)); p.markers.sort { $0.frame < $1.frame } } } }

    // MARK: 時間のかかる操作

    /// 声のない所を切り落とす
    func cutSilence() {
        guard let c = single, let m = project.mediaItem(for: c), m.hasAudio else { toast = "声の入ったクリップを1つ選んでください"; return }
        Task {
            busy = ("無音を探しています", nil)
            let r = await Analyzer.voicedRanges(m)
            busy = nil
            let lo = c.sourceStart, hi = c.sourceStart + c.sourceLength(fps: project.fps)
            let keep = (r ?? []).compactMap { x -> ClosedRange<Double>? in let a = max(lo, x.lowerBound), b = min(hi, x.upperBound); return b - a > 0.15 ? a...b : nil }
            guard !keep.isEmpty else { toast = "声の入った部分が見つかりませんでした"; return }
            let before = project.duration
            edit("無音カット") { $0.keepSourceRanges(c.id, keep) }
            toast = "無音を \(String(format: "%.1f", project.seconds(before - project.duration))) 秒詰めました"
        }
    }

    func detachAudio() {
        let ids = selection
        var made: Set<UUID> = []
        edit("音の切り離し") { p in for i in ids { if let a = p.detachAudio(i) { made.insert(a) } } }
        if made.isEmpty { toast = "切り離せる音がありません。音のある動画を選び、消音になっていないか確かめてください" } else { selection = made }
    }

    /// クリップごとの音量差をそろえる。ids が空なら、BGM と効果音を除く全部。
    func matchLevels(_ ids: Set<UUID> = []) {
        guard busy == nil else { return }
        let all = project.tracks.filter { !$0.isMuted }.flatMap(\.clips).filter { c in c.isEnabled && !c.audio.isMuted && project.mediaItem(for: c)?.hasAudio == true }
        let targets = ids.isEmpty ? all.filter { $0.audio.role == .original || $0.audio.role == .voice } : all.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { toast = "音の入ったクリップがありません"; return }
        busy = ("音の大きさを測っています", 0)
        let p = project
        Task {
            let found = await LevelMatcher.match(p, ids: Set(targets.map(\.id))) { v in Task { @MainActor in if self.busy != nil { self.busy?.progress = v } } }
            busy = nil
            guard !found.isEmpty else { toast = "音が小さすぎるか、逆再生などで音の出ないクリップです"; return }
            edit("音量差をそろえる") { p in for (id, g) in found { p.update(id) { $0.audio.level = g } } }
            toast = "\(found.count) 個のクリップの音量差をそろえました"
        }
    }

    /// 色をそろえる。基準を渡せばその見た目に、渡さなければ全体のまんなかに寄せる。ids が空ならメイン全体。
    func matchColors(_ ids: Set<UUID> = [], to reference: UUID? = nil) {
        guard busy == nil else { return }
        let ids = reference.map { ids.subtracting([$0]) } ?? ids
        busy = ("色を調べています", 0)
        Task {
            let found = await ColorSampler.match(project, ids: ids, reference: reference) { p in Task { @MainActor in if self.busy != nil { self.busy?.progress = p } } }
            busy = nil
            guard !found.isEmpty else { toast = reference == nil ? "色をそろえるには、写真か動画が2つ以上いります" : "色を合わせられる写真や動画がありません"; return }
            let real = found.filter { !$0.value.isNegligible }
            edit("色合わせ") { p in for (id, _) in found { p.update(id) { $0.colorMatch = real[id] } } }
            toast = real.isEmpty ? "もう色がそろっているので、変えていません" : "\(real.count) 個のクリップの色をそろえました。強さは右側の「色合わせ」で変えられます"
        }
    }
    private func matched(_ ids: Set<UUID>) -> [UUID] { (ids.isEmpty ? project.mainTrack?.clips ?? [] : project.tracks.flatMap(\.clips).filter { ids.contains($0.id) }).filter { $0.colorMatch != nil }.map(\.id) }
    func hasMatch(_ ids: Set<UUID>) -> Bool { ids.isEmpty ? project.mainTrack?.clips.contains { $0.colorMatch != nil } ?? false : selectedClips.contains { $0.colorMatch != nil } }
    func removeMatch(_ ids: Set<UUID>) { let list = matched(ids); edit("色合わせを外す") { $0.update(Set(list)) { $0.colorMatch = nil } } }

    /// 画面から色を選び始める
    func startPicking() {
        guard let c = selectedClips.first else { return }
        playback.pause()
        if !(c.start..<c.end).contains(playhead) { playback.seek(c.start + c.duration / 2) }
        isPickingColor = true
        toast = "変えたい色を、画面の上でクリックしてください"
    }
    /// 画面の1点（左上が 0,0、右下が 1,1）の色から、調整する色の範囲を選ぶ
    func pickBand(at u: CGPoint) {
        isPickingColor = false
        guard (0...1).contains(u.x), (0...1).contains(u.y), let c = selectedClips.first, let l = project.locate(c.id) else { return }
        // 上に載っている題字や飾りを除き、色ごとの調整をかける前の色を見る
        var p = project
        for i in p.tracks.indices where i > l.track { p.tracks[i].isHidden = true }
        p.update(selection) { $0.color.bands = ColorBands(); $0.color.hue = 0; $0.color.fade = 0; $0.film = nil; $0.lutPath = nil }
        let s = p.settings.size, k = 480 / max(s.width, s.height), frame = playhead
        Task {
            guard let image = try? await Exporter.still(p, frame: frame, size: CGSize(width: (s.width * k / 2).rounded() * 2, height: (s.height * k / 2).rounded() * 2)), let color = ColorSampler.color(in: image, at: u) else { return }
            if let b = ColorBand.nearest(color) { band = b; toast = "「\(b.label)」を選びました" } else { toast = "色味がほとんどない所です。色のはっきりした所を選んでください" }
        }
    }

    /// 話し声を字幕にする
    func transcribe(preset: String = "caption") {
        // 選んでいるときは役割を問わず聞き取り、選んでいないときは BGM と効果音を除く
        let isChosen = !selection.isEmpty, pool = isChosen ? selectedClips : project.tracks.flatMap(\.clips)
        let targets = pool.filter { c in (isChosen || c.audio.role != .music && c.audio.role != .effect) && !c.isReversed && (project.mediaItem(for: c)?.hasAudio ?? false) }
        guard !targets.isEmpty else { toast = "声の入ったクリップがありません"; return }
        Task {
            var cues: [SubtitleCue] = [], cache: [UUID: [SubtitleCue]] = [:]
            do {
                for (i, c) in targets.enumerated() {
                    guard let m = project.mediaItem(for: c) else { continue }
                    let part = Double(i) / Double(targets.count)
                    busy = ("音声を読み取っています", part)
                    let found: [SubtitleCue]
                    if let hit = cache[m.id] { found = hit } else { found = try await Transcriber.transcribe(m) { s in Task { @MainActor in self.busy = (s, part) } }; cache[m.id] = found }
                    let lo = c.sourceStart, hi = lo + c.sourceLength(fps: project.fps), base = project.seconds(c.start)
                    for q in found where q.end > lo && q.start < hi { cues.append(SubtitleCue(start: base + (max(lo, q.start) - lo) / c.speed, end: base + (min(hi, q.end) - lo) / c.speed, text: q.text)) }
                }
                try? await Task.sleep(for: .milliseconds(60)); busy = nil
                if cues.isEmpty { toast = "話し声は見つかりませんでした" } else { edit("自動字幕") { $0.addSubtitles(cues, preset: preset) }; toast = "字幕を \(cues.count) 個置きました。文字は右側で直せます" }
            } catch { busy = nil; toast = "字幕を作れませんでした。\(error.localizedDescription)" }
        }
    }

    /// テンプレートから組み立てる
    func build(_ t: ProjectTemplate, _ o: TemplateOptions, _ all: [MediaItem], replacing: Bool) {
        lastBuild = (t, o, all)
        // 似た写真は代表だけを使い、残りは素材の棚にしまっておく
        let items = all.filter { !$0.isStacked }
        Task {
            busy = ("タイムラインを組み立てています", nil)
            let made = await Task.detached(priority: .userInitiated) { () -> Project in
                var p = TemplateBuilder.build(t, items: items, options: o) { BuiltInAudio.music($0, duration: $1) }
                BuiltInAudio.fillEffects(&p)
                return p
            }.value
            busy = nil; sheet = nil
            if replacing, isOpen {
                keepVersion(force: true)
                edit("テンプレートで作り直し") { p in
                    let extra = p.media.filter { m in !made.media.contains { $0.id == m.id } && !BuiltInAudio.isBuiltIn(m.path) }
                    p.settings = made.settings; p.tracks = made.tracks; p.markers = made.markers; p.media = made.media + extra
                    let shown = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    for i in p.media.indices { if let m = shown[p.media[i].id] { p.media[i].stackID = m.stackID; p.media[i].isStackTop = m.isStackTop } }
                    p.media += all.filter { m in !p.media.contains { $0.id == m.id } }
                }
                selection = []; playback.seek(0)
            } else {
                open(made)
                let extra = all.filter { m in !made.media.contains { $0.id == m.id } }
                if !extra.isEmpty { project.media += extra; hasUnsaved = true; saveNow() }
            }
        }
    }
    func newEmpty(_ a: AspectPreset = .landscape) {
        let f = DateFormatter(); f.dateFormat = "M月d日の動画"
        let s = a.size
        open(Project(name: f.string(from: Date()), settings: ProjectSettings(width: s.0, height: s.1, fps: 30)))
    }
}

/// 左の棚からタイムラインへ渡す部品
enum Part: Equatable {
    case media([UUID]), graphic(GraphicSpec.Kind), model(Model3D.Kind), title(String), transition(String), filter(String), film(String), effect(String), overlay(String), background(BackgroundSpec), adjustment, sound(String), music(String)

    static let prefix = "koma-part:"
    /// ドラッグ中に受け渡す文字列
    var token: String {
        let body = switch self {
        case .media(let ids): "media|" + ids.map(\.uuidString).joined(separator: ",")
        case .graphic(let g): "graphic|" + g.rawValue
        case .model(let g): "model|" + g.rawValue
        case .title(let s): "title|" + s
        case .transition(let s): "transition|" + s
        case .filter(let s): "filter|" + s
        case .film(let s): "film|" + s
        case .effect(let s): "effect|" + s
        case .overlay(let s): "overlay|" + s
        case .sound(let s): "sound|" + s
        case .music(let s): "music|" + s
        case .adjustment: "adjustment|"
        case .background(let b): "background|" + ((try? JSONEncoder().encode(b)).map { $0.base64EncodedString() } ?? "")
        }
        return Self.prefix + body
    }
    init?(token: String) {
        guard token.hasPrefix(Self.prefix) else { return nil }
        let p = token.dropFirst(Self.prefix.count).split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard p.count == 2 else { return nil }
        switch p[0] {
        case "media": self = .media(p[1].split(separator: ",").compactMap { UUID(uuidString: String($0)) })
        case "graphic": guard let kind = GraphicSpec.Kind(rawValue: p[1]) else { return nil }; self = .graphic(kind)
        case "model": guard let kind = Model3D.Kind(rawValue: p[1]), kind != .obj else { return nil }; self = .model(kind)
        case "title": self = .title(p[1])
        case "transition": self = .transition(p[1])
        case "filter": self = .filter(p[1])
        case "film": self = .film(p[1])
        case "effect": self = .effect(p[1])
        case "overlay": self = .overlay(p[1])
        case "sound": self = .sound(p[1])
        case "music": self = .music(p[1])
        case "adjustment": self = .adjustment
        case "background": guard let d = Data(base64Encoded: p[1]), let b = try? JSONDecoder().decode(BackgroundSpec.self, from: d) else { return nil }; self = .background(b)
        default: return nil
        }
    }
}

enum LibraryTab: String, CaseIterable, Identifiable {
    case media, index, titles, studio, audio, transitions, filters, effects, overlays, templates
    var id: String { rawValue }
    var label: String {
        switch self {
        case .media: "素材"
        case .index: "台本・一覧"
        case .templates: "テンプレ"
        case .titles: "題字"
        case .studio: "図形・3D"
        case .transitions: "切り替え"
        case .filters: "フィルター"
        case .effects: "エフェクト"
        case .overlays: "飾り"
        case .audio: "音"
        }
    }
    var symbol: String {
        switch self {
        case .media: "photo.on.rectangle"
        case .index: "text.magnifyingglass"
        case .templates: "wand.and.stars"
        case .titles: "textformat"
        case .studio: "cube.transparent"
        case .transitions: "rectangle.righthalf.inset.filled.arrow.right"
        case .filters: "camera.filters"
        case .effects: "sparkles"
        case .overlays: "square.stack.3d.up"
        case .audio: "music.note"
        }
    }
}

/// 右側の、クリップの設定の分け方
enum ClipPanel: String, CaseIterable, Identifiable {
    case place, color, effect, sound
    var id: String { rawValue }
    var label: String { switch self { case .place: "配置"; case .color: "色"; case .effect: "効果"; case .sound: "音" } }
}
