import Foundation
import KomaCore

/// Freeze the picture of a compound without flattening dialogue, music and effects
/// into a second mix. The source section remains in the project and can be opened.
public struct RenderReplacement: Sendable {
    public let container: UUID
    public let name: String
    private let base: Project
    private let section: Project
    private let settings: ExportSettings
    public var frames:Int { section.duration }
    public var estimate:Int { settings.estimatedBytes(section) ?? 0 }

    public init(_ project: Project, selection:Set<UUID>, name:String, signal:VideoSignal = .standard, xq:Bool = false) throws {
        let selected = project.expandingGroups(selection)
        var p = project
        let active = selection.count == 1 ? selection.first.flatMap(project.clip) : nil
        let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
        if let c = active, c.sequenceID != nil {
            container = c.id
        } else {
            guard project.tracks.contains(where:{ t in
                t.kind == .video && !t.isHidden && t.clips.contains(where:{ selected.contains($0.id) && $0.isEnabled })
            }) else { throw StudioError("映像、写真、タイトル、図形など、表示中のクリップを選んでください。") }
            for t in project.videoTracks {
                for w in RenderPlan.windows(t) {
                    if let from = w.from, selected.contains(from.id) != selected.contains(w.to.id) {
                        throw StudioError("切り替えの両側のクリップを選択してください。")
                    }
                }
            }
            container = try p.makeCompound(selected,name:title.isEmpty ? "レンダー元" : title)
        }
        guard let ref = p.clip(container), let loc = p.locate(container),
              !p.tracks[loc.track].isLocked, let original = ref.sequenceID else {
            throw StudioError("選択のロックを解除してください。")
        }
        var sub = p
        try sub.switchSequence(original)
        guard sub.duration > 0 else { throw StudioError("空のシーケンスです。") }
        for i in sub.tracks.indices { sub.tracks[i].isMuted = true }
        sub.mixer = nil; sub.masterVolume = 1
        var s = ExportSettings()
        s.format = .prores; s.proRes = xq ? .xq : .rgba
        s.signal = signal; s.transparent = true; s.shortSide = 0; s.evensLoudness = false
        settings = s
        self.name = sub.activeSequence.name; base = p; section = sub
    }

    public func render(to url:URL, progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> Project {
        guard url.pathExtension.lowercased() == "mov" else { throw StudioError("保存先は新しい .mov を指定してください。") }
        let stage = try DeliveryPath.prepare(url,directory:false)
        defer { try? FileManager.default.removeItem(at:stage); AssetStore.shared.forget(stage.path) }
        try await Exporter().run(section,settings,to:stage,progress:progress)
        try Task.checkCancellation()
        guard var m = await MediaImporter.item(stage), m.kind == .video,
              abs(m.duration*Double(section.fps)-Double(frames)) < 0.51, !m.hasAudio else {
            throw StudioError("固定映像のフレーム数またはトラックが一致しません。")
        }
        m.fingerprint = try FileIdentity.quick(stage); m.path = url.path
        m.name = url.deletingPathExtension().lastPathComponent; m.bin = "固定映像"
        var p = base
        try p.setRenderedPicture(container,source:m)
        try DeliveryPath.finish(stage,to:url)
        return p
    }
}

