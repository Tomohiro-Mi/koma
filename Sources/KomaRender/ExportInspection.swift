import Foundation
import KomaCore

/// 範囲と出力の種類に応じて、実際に必要な素材だけを調べる。
public struct ExportInspection: Sendable {
    public private(set) var required: Set<UUID> = []
    public private(set) var missing: [String] = []
    public private(set) var slots = 0
    public private(set) var hasScene = false
    private var luts = Set<String>()
    public private(set) var hasAudio = false
    public private(set) var issue: String?

    public init(_ p: Project, _ settings: ExportSettings, allowSilence: Bool = false) {
        let p = p.renderTimeline
        guard p.duration > 0, p.fps > 0, p.settings.width > 0, p.settings.height > 0 else {
            issue = "映像の長さとプロジェクトの設定を確認してください。"; return
        }
        if let reason = settings.validity { issue = reason; return }
        let range = (settings.range ?? 0..<p.duration).clamped(to: 0..<p.duration)
        guard !range.isEmpty else { issue = "書き出し範囲が空です。始点と終点を確認してください。"; return }
        let video = settings.format != .audio, sound = settings.format != .gif
        let lookup = Dictionary(p.media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mix = p.mix
        for t in p.tracks {
            let picture = video && t.kind == .video && !t.isHidden
            let near = RenderPlan.index(t.kind == .video ? RenderPlan.windows(t) : [])
            for c in t.clips where c.isEnabled && CompositionBuilder.visible(c, near[c.id] ?? []).overlaps(range) {
                if picture && c.isPlaceholder { slots += 1 }
                if picture && c.scene != nil { hasScene = true }
                if picture, let path = c.lutPath, !path.isEmpty, c.lutAmount > 0,
                   luts.insert(path).inserted, !FileManager.default.isReadableFile(atPath: path) {
                    missing.append("LUT " + URL(fileURLWithPath: path).lastPathComponent)
                }
                guard let id = c.mediaID else { continue }
                let m = lookup[id]
                let playsSound = sound && !t.isMuted && !c.audio.isMuted && c.audibleTime
                    && mix.isAudible(c.audio.role) && (m?.hasAudio ?? true)
                if playsSound { hasAudio = true }
                guard picture || playsSound, required.insert(id).inserted else { continue }
                if let m {
                    if m.isMissing { missing.append(m.name) }
                } else { missing.append(c.name.isEmpty ? "不明な素材" : c.name) }
            }
        }
        if !missing.isEmpty {
            issue = "見つからない素材が \(missing.count) 件あります（\(missing.prefix(2).joined(separator: "、"))）。素材を再接続してから書き出してください。"
        } else if settings.format == .audio && !hasAudio && !allowSilence {
            issue = "指定した範囲に再生可能な音がありません。ミュートとソロを確認してください。"
        } else if hasScene, let failure = Studio3D.shared.failure {
            issue = failure
        }
    }

    func check(_ p: Project, destination: URL) throws {
        if let issue { throw ExportError.failed(issue) }
        let actual = destination.standardizedFileURL.resolvingSymlinksInPath()
        let target = actual.path
        guard destination.isFileURL, !destination.hasDirectoryPath,
              actual.pathExtension.lowercased() != ProjectFile.fileExtension,
              destination.pathExtension.lowercased() != ProjectFile.fileExtension else {
            throw ExportError.failed("編集用の .koma ファイルやフォルダーには書き出せません。別のファイルを選んでください。")
        }
        var folder: ObjCBool = false
        if FileManager.default.fileExists(atPath: target, isDirectory: &folder), folder.boolValue {
            throw ExportError.failed("同じ名前のフォルダーがあります。別のファイル名を選んでください。")
        }
        for path in luts {
            guard URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path != target else {
                throw ExportError.failed("元の LUT と同じファイルです。別の名前で保存してください。")
            }
            guard LUTStore.shared.table(path, reload: true) != nil else {
                throw ExportError.failed("LUT「\(URL(fileURLWithPath: path).lastPathComponent)」を読み込めません。色の設定から選び直してください。")
            }
        }
        if p.media.contains(where: { !BuiltInAudio.isBuiltIn($0.path) && $0.url.standardizedFileURL.resolvingSymlinksInPath().path == target }) {
            throw ExportError.failed("元の素材と同じファイルです。別の名前で保存してください。")
        }
    }
}
