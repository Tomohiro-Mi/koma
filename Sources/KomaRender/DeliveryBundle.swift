import Foundation
import KomaCore

/// まとめて書き出すときの構図。元のプロジェクトのサイズは変更しない。
public enum DeliveryLayout: String, CaseIterable, Codable, Sendable {
    case blurred, black, crop, reflow
    public var label: String {
        switch self {
        case .blurred: "全体を残す・ぼかし背景"
        case .black: "全体を残す・黒い余白"
        case .crop: "中央で切り抜く"
        case .reflow: "新しい画面比で再配置"
        }
    }
}

public struct DeliveryBundle: Sendable {
    public var aspects: Set<AspectPreset> = [.landscape, .portrait, .square]
    public var layout: DeliveryLayout = .blurred
    public var shortSide = 1080
    public var range: Range<Int>?
    public var subtitles = false
    public var includeCaptions = true
    public var audioFiles = false
    public var normalize = true
    public init() {}

    public var selected: [AspectPreset] { AspectPreset.allCases.filter(aspects.contains) }

    public func settings(_ aspect: AspectPreset) -> ExportSettings {
        var s = ExportSettings()
        s.aspect = aspect; s.layout = layout; s.range = range
        s.shortSide = shortSide; s.evensLoudness = normalize
        return s
    }

    /// SRT は範囲の先頭をゼロ時刻にして、はみ出しを短くする。
    public func cues(_ project: Project) -> [SubtitleCue] {
        let r = (range ?? 0..<project.duration).clamped(to: 0..<project.duration)
        let begin = project.seconds(r.lowerBound), end = project.seconds(r.upperBound)
        return project.videoTracks.filter { !$0.isHidden }.flatMap(\.clips).compactMap { c in
            guard c.isEnabled, c.isCaption, let title = c.title else { return nil }
            let a = max(begin, project.seconds(c.start)), b = min(end, project.seconds(c.end))
            guard b > a else { return nil }
            return SubtitleCue(start: a-begin, end: b-begin, text: title.texts.joined(separator: "\n"))
        }.sorted { $0.start < $1.start }
    }
    public func videoProject(_ project: Project) -> Project {
        guard !includeCaptions else { return project }
        var p = project
        for t in p.tracks.indices where p.tracks[t].kind == .video {
            for k in p.tracks[t].clips.indices where p.tracks[t].clips[k].isCaption {
                p.tracks[t].clips[k].isEnabled = false
            }
        }
        return p
    }

    /// すべて揃うまで最終フォルダー名にしない。キャンセル時は自分で生成した途中データだけを除く。
    @discardableResult
    public func run(_ project: Project, to folder: URL,
                    report: @escaping @Sendable (String, Double) -> Void = { _, _ in }) async throws -> [URL] {
        guard !selected.isEmpty else { throw ExportError.failed("画面比を選んでください。") }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: folder.path) else { throw CocoaError(.fileWriteFileExists) }
        try Task.checkCancellation()
        let temp = folder.deletingLastPathComponent().appendingPathComponent(".koma-batch-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        let video = videoProject(project)
        let targets = selected
        let n = Double(targets.count + (audioFiles ? 1 : 0))
        var made = [String]()
        for (i, aspect) in targets.enumerated() {
            try Task.checkCancellation()
            let s = settings(aspect)
            let size = s.size(for: project.settings)
            let name = "\(aspect.rawValue)-\(Int(size.width))x\(Int(size.height)).mp4"
            let label = "\(i+1)/\(targets.count)　\(aspect.label)"
            report(label, Double(i)/n)
            try await Exporter().run(video, s, to: temp.appendingPathComponent(name)) { progress in
                report(label, (Double(i) + progress) / n)
            }
            made.append(name)
        }
        if subtitles {
            let lines = cues(project)
            if !lines.isEmpty {
                try SubRip.format(lines).write(to: temp.appendingPathComponent("subtitles.srt"), atomically: true, encoding: .utf8)
                made.append("subtitles.srt")
            }
        }
        if audioFiles {
            let urls = try await AudioDelivery.stems(project, to: temp.appendingPathComponent("Audio", isDirectory: true), range: range) { v in
                report("役割別の音声", (Double(targets.count) + v) / n)
            }
            made += urls.map { "Audio/" + $0.lastPathComponent }
        }
        try Task.checkCancellation()
        try fm.moveItem(at: temp, to: folder)
        return made.map { folder.appendingPathComponent($0) }
    }
}
