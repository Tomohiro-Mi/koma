import Foundation
import KomaCore

public enum PatternError: LocalizedError {
    case empty, locked, invalid, collision, short, tooLong, noPicture
    public var errorDescription: String? {
        switch self {
        case .empty: "発音するステップを 1 つ以上置いてください。"
        case .locked: "このトラックはロックされています。"
        case .invalid: "編集していたビートが見つかりません。"
        case .collision: "後ろのクリップと重なります。反復を減らすか、元のカットを維持してください。"
        case .tooLong: "反復 32 回でも映像の末尾まで届きません。小節数を増やすか、映像尺に合わせる設定を外してください。"
        case .noPicture: "最後の映像より前に再生位置を移動してください。"
        case .short: "元のカットに必要な長さがありません。反復を増やすか、元のカットを維持する設定を外してください。"
        }
    }
}

public extension Project {
    /// 画の終端を覆う最小の反復数を選び、タイムラインだけをコマ単位で切る。
    /// パターンの小節は残すので、後から端を延ばしても音を取り戻せる。
    func patternFit(_ grid: BeatPattern, at frame: Int, replacing id: UUID? = nil) throws -> (pattern: BeatPattern, frames: Int) {
        let old = id.flatMap(clip)
        let last = videoTracks.lazy.filter { !$0.isHidden }.flatMap(\.clips).map(\.end).max() ?? 0
        let length = last - (old?.start ?? max(0, frame))
        guard length > 0 else { throw PatternError.noPicture }
        let speed = max(0.05, old?.speed ?? 1)
        var adjusted = grid
        for n in 1...32 {
            adjusted.loops = n
            if frames(adjusted.duration / speed) >= length { return (adjusted, length) }
        }
        throw PatternError.tooLong
    }

    /// 複製や分割で音源を共有していても、今回選んだ一つだけを新しいパターンに差し替える。
    @discardableResult
    mutating func installPattern(_ grid: BeatPattern, at frame: Int, replacing id: UUID? = nil,
                                 keepTrim: Bool = false, markers: Bool = false, fitToPicture: Bool = false) throws -> UUID {
        guard !grid.isEmpty else { throw PatternError.empty }
        let fit = fitToPicture ? try patternFit(grid, at: frame, replacing: id) : nil
        let made = try BuiltInAudio.pattern(fit?.pattern ?? grid)
        let item = media.first { $0.path == made.path } ?? made
        let result: UUID
        if let id {
            guard let l = locate(id), let old = clip(id), let source = mediaItem(for: old),
                  BuiltInAudio.pattern(in: source.path) != nil else { throw PatternError.invalid }
            guard !tracks[l.track].isLocked else { throw PatternError.locked }
            var c = old
            c.content = .media(item.id)
            if keepTrim && !fitToPicture {
                guard c.sourceStart + c.sourceLength(fps: fps) <= item.duration + 0.51 * c.speed / Double(fps) else { throw PatternError.short }
            } else {
                c.sourceStart = 0; c.duration = fit?.frames ?? max(1, frames(item.duration / max(0.05, c.speed)))
                guard tracks[l.track].isFree(c.range, ignoring: [id]) else { throw PatternError.collision }
                c.audio.fadeIn = min(c.audio.fadeIn, c.duration); c.audio.fadeOut = min(c.audio.fadeOut, c.duration)
            }
            if old.name == source.name { c.name = item.name }
            tracks[l.track].clips[l.clip] = c
            if !tracks.contains(where: { $0.clips.contains { $0.mediaID == source.id || $0.takes?.contains { $0.media == source.id } == true } }) &&
                !(sequenceBank ?? []).contains(where: { $0.tracks.contains { $0.clips.contains { $0.mediaID == source.id || $0.takes?.contains { $0.media == source.id } == true } } }) {
                media.removeAll { $0.id == source.id }
            }
            result = id
        } else {
            var c = Clip(content: .media(item.id), start: max(0, frame), duration: fit?.frames ?? max(1, frames(item.duration)), name: item.name)
            c.audio.role = .music
            if let fit, fit.frames < frames(item.duration) { c.audio.fadeOut = min(fit.frames / 4, max(1, frames(0.08))) }
            if media(item.id) == nil { media.append(item) }
            result = place(c, onTrack: freeTrack(.audio, for: c.range))
        }
        if media(item.id) == nil { media.append(item) }
        if markers { setBeatMarkers(from: result) }
        return result
    }
}
