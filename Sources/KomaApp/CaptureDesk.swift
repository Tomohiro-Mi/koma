import Foundation
import Observation
import KomaCore
import KomaRender

/// One live take belongs to the editor, not to the lifetime of a sheet.
/// Each writer must finish before the media library sees its output.
@MainActor @Observable final class CaptureDesk {
    enum Phase: Equatable { case idle, permissions, countdown(Int), starting, recording, finishing }
    enum Kind: String, Sendable { case camera = "カメラ", screen = "画面" }
    private struct TrackInfo {
        var url: URL
        var title: String
        var began: Date?
        var done = false
        var issue: String?
    }
    private(set) var phase = Phase.idle
    private(set) var firstStart: Date?
    private(set) var marks: [Date] = []
    private(set) var directory: URL?
    var takes: [SessionTake] = []
    var status = ""
    var warning = ""
    var busy: Bool { phase != .idle }
    private var camera: CameraSource?
    private var screen: ScreenSource?
    private var tracks: [Kind:TrackInfo] = [:]
    private var token: UUID?
    private var projectID: UUID?
    @ObservationIgnored private weak var editor: Editor?
    @ObservationIgnored private var task: Task<Void,Never>?
    @ObservationIgnored private var watchdog: Task<Void,Never>?
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var finalizing = false
    func enter(_ editor: Editor) {
        if projectID != editor.project.id && !busy {
            takes = []; marks = []; firstStart = nil; directory = nil; status = ""; warning = ""
            projectID = editor.project.id
        }
        self.editor = editor
    }
    static var base: URL { Editor.folder.appendingPathComponent("収録",isDirectory:true) }
    func add(_ values: [SessionTake]) {
        guard let editor,projectID == editor.project.id else { return }
        var added = [MediaItem]()
        for var t in values where !takes.contains(where:{ $0.item.path == t.item.path }) {
            if let known = editor.project.media.first(where:{ $0.path == t.item.path }) {
                t.item = known; t.id = known.id
            } else { added.append(t.item) }
            takes.append(t)
        }
        if !added.isEmpty {
            editor.edit("収録した素材を登録") { $0.media += added }
            editor.makeAutomaticProxies(added)
        }
    }
    func begin(_ choice:CaptureChoice,editor:Editor) {
        guard !busy else { return }
        enter(editor)
        let id = UUID()
        token = id; closing = false; finalizing = false; tracks = [:]
        firstStart = nil; marks = []; warning = ""; status = ""
        phase = .permissions
        task = Task {
            do {
                #if DEBUG
                let fake = ProcessInfo.processInfo.environment["KOMA_TEST_CAPTURE"]
                #else
                let fake: String? = nil
                #endif
                if fake == nil { try await choice.permission() }
                try Task.checkCancellation()
                for n in (0...max(0,choice.delay)).reversed() where n > 0 {
                    phase = .countdown(n)
                    try await Task.sleep(for:.seconds(1))
                }
                try Task.checkCancellation()
                guard token == id,!closing else { throw CancellationError() }
                phase = .starting
                let parent = choice.folder ?? Self.base
                if choice.folder == nil { try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:true) }
                let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd-HHmmss"
                let take = "Take "+formatter.string(from:Date())+"-"+id.uuidString.prefix(6)
                let dir = parent.appendingPathComponent(take,isDirectory:true)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
                directory = dir
                let name = String(choice.person.trimmingCharacters(in:.whitespacesAndNewlines).prefix(90))
                func label(_ kind:Kind) -> String { name.isEmpty ? kind.rawValue : name + "・" + kind.rawValue }
                if choice.mode.hasScreen {
                    let ext = fake == nil ? ScreenSource.suffix : "mov"
                    tracks[.screen] = .init(url:dir.appendingPathComponent("Screen."+ext),title:label(.screen))
                }
                if choice.mode.hasCamera {
                    tracks[.camera] = .init(url:dir.appendingPathComponent("Camera.mov"),title:label(.camera))
                }
                guard !closing else { throw CancellationError() }
                #if DEBUG
                if let fake {
                    // Explicit debug fixture for the native lifecycle test. Never consult devices.
                    let source = URL(fileURLWithPath:fake)
                    let start = Date()
                    for kind in [Kind.screen,.camera] {
                        guard let info = tracks[kind] else { continue }
                        try FileManager.default.copyItem(at:source,to:info.url)
                        event(.started(start.addingTimeInterval(kind == .camera && choice.mode.hasScreen ? 0.2 : 0)),kind,id)
                    }
                    return
                }
                #endif
                if let info = tracks[.camera] {
                    let backend = CameraSource(listener(.camera,id))
                    camera = backend
                    try await backend.start(choice,to:info.url)
                }
                try Task.checkCancellation()
                guard !closing else { throw CancellationError() }
                if let info = tracks[.screen] {
                    let backend = try ScreenSource(choice,file:info.url,listener:listener(.screen,id))
                    screen = backend
                    try await backend.start()
                }
                if closing { requestStop() }
                else if phase == .starting { deadline(id,seconds:15) }
            } catch {
                guard token == id else { return }
                if !(error is CancellationError) { warning = error.localizedDescription }
                if tracks.isEmpty { reset() }
                else { requestStop() }
            }
        }
    }
    private func listener(_ kind:Kind,_ id:UUID) -> RecordedOutput {
        RecordedOutput { [weak self] event in Task { @MainActor in self?.event(event,kind,id) } }
    }
    private func event(_ event:RecordingEvent,_ kind:Kind,_ id:UUID) {
        guard id == token,!finalizing,tracks[kind]?.done == false else { return }
        switch event {
        case .started(let when):
            tracks[kind]?.began = when
            firstStart = tracks.values.compactMap(\.began).min()
            if closing {
                if kind == .camera { camera?.stop() }
                else if let screen { Task { try? await screen.stop() } }
            } else if tracks.values.allSatisfy({ $0.began != nil }) {
                watchdog?.cancel(); phase = .recording
            }
        case .completed(let failure):
            tracks[kind]?.done = true
            tracks[kind]?.issue = failure
            if kind == .camera { camera?.close() }
            if !closing { requestStop() }
            if tracks.values.allSatisfy(\.done) { finish(id) }
        }
    }
    func slate() { if phase == .recording { marks.append(Date()) } }
    func stop() {
        guard busy, !closing else { return }
        task?.cancel()
        if tracks.isEmpty { reset(); return }
        requestStop()
    }
    private func requestStop() {
        guard let id = token,!finalizing else { return }
        phase = .finishing; closing = true
        #if DEBUG
        if ProcessInfo.processInfo.environment["KOMA_TEST_CAPTURE"] != nil {
            for kind in Array(tracks.keys) { event(.completed(nil),kind,id) }
            return
        }
        #endif
        if camera == nil { tracks[.camera]?.done = true }
        if screen == nil { tracks[.screen]?.done = true }
        if tracks[.camera]?.done == false { camera?.stop() }
        if let screen,tracks[.screen]?.done == false {
            Task {
                do { try await screen.stop() }
                catch { event(.completed(error.localizedDescription),.screen,id) }
            }
        }
        if tracks.values.allSatisfy(\.done) { finish(id) }
        else { deadline(id,seconds:20) }
    }
    private func deadline(_ id:UUID,seconds:Int) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for:.seconds(seconds))
            guard let self,!Task.isCancelled,self.token == id,!self.finalizing else { return }
            if self.phase == .starting { self.warning = "入力開始を確認できませんでした。"; self.requestStop() }
            else if self.closing {
                self.warning = "一部の出力完了を確認できません。保存先のファイルをご確認ください。"
                self.finish(id)
            }
        }
    }
    private func finish(_ id:UUID) {
        guard token == id,!finalizing else { return }
        finalizing = true; watchdog?.cancel()
        camera?.close(); camera = nil; screen = nil
        phase = .finishing
        let completed = tracks
        task = Task {
            var saved = [SessionTake](),errors = [String]()
            for kind in [Kind.screen,.camera] {
                guard let info = completed[kind] else { continue }
                if let message = info.issue { errors.append(message) }
                guard info.done,let began = info.began, var m = await MediaImporter.item(info.url),
                      m.kind == .video, let entry = await AssetStore.shared.load(info.url.path) else {
                    errors.append("\(info.title) のファイルを読み込めません。"); continue
                }
                m.name = info.title; m.createdAt = began; m.bin = "収録"
                let cues = marks.map { $0.timeIntervalSince(began) }.filter { $0 >= 0 && $0 < m.duration }
                saved.append(.init(person:m.name,item:m,began:began,tracks:entry.streams.count,marks:cues))
            }
            guard token == id else { return }
            if !saved.isEmpty {
                add(saved)
                status = "\(saved.count) 本を素材棚に登録しました。「同期と配置」から編集できます。"
                if let directory {
                    do { try SessionSheet.save(saved,in:directory) }
                    catch { errors.append("合図の情報を保存できませんでした。") }
                }
            }
            if !errors.isEmpty { warning = ([warning]+errors).filter { !$0.isEmpty }.joined(separator:" ") }
            reset()
        }
    }
    private func reset() {
        token = nil; task = nil; watchdog?.cancel(); watchdog = nil
        camera?.close(); camera = nil; screen = nil; tracks = [:]
        phase = .idle; closing = false; finalizing = false
    }
}
