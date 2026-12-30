import Foundation

public extension Project {
    /// 録音が完了した時点で区間を切り出す。途中で中止したテイクで元の声を消さない。
    /// 前のテイクはクリップの代替素材として残す。映像と連結した音やロック中の音は対象外。
    @discardableResult
    mutating func punchIn(_ recording:MediaItem,range:Range<Int>,lag:Double,replacing:UUID? = nil,
                          replaceVoice:Bool = true) throws -> UUID {
        guard recording.kind == .audio && recording.hasAudio && !range.isEmpty && range.lowerBound >= 0,
              lag.isFinite && lag >= 0 && recording.duration.isFinite && lag < recording.duration else {
            throw StudioError("録音の長さと挿入位置を確認してください。")
        }
        let length = min(range.count,Int(min(Double(Int32.max),(recording.duration-lag)*Double(fps)+0.0001)))
        guard length > 0 else { throw StudioError("1 フレーム以上の音声が必要です。") }
        let span = range.lowerBound..<(range.lowerBound+length)
        let candidates = tracks.filter { $0.kind == .audio && !$0.isLocked && !$0.isMuted }.flatMap(\.clips).filter { c in
            guard c.isEnabled, !c.audio.isMuted, !c.isReversed, !c.isFrozen, c.range.overlaps(span),
                  !c.hasTimeCurve, c.speed == 1, mediaItem(for:c)?.kind == .audio else { return false }
            if let replacing { return c.id == replacing }
            return replaceVoice && c.audio.role == .voice
        }
        if replacing != nil && candidates.isEmpty { throw StudioError("元のテイクを差し替えられません。トラックのロック、消音、位置を確認してください。") }
        var take = Clip(content:.media(recording.id),start:span.lowerBound,duration:length,name:"ナレーション")
        take.sourceStart = lag; take.audio.role = .voice; take.audio.ducksMusic = true
        if media(recording.id) == nil { media.append(recording) }
        var alternatives = [SourceTake](), preference:Int?
        for c in candidates {
            let middle = split(c.id,at:span.lowerBound) ?? c.id
            _ = split(middle,at:span.upperBound)
            if let excerpt = clip(middle),excerpt.range == span,let old = excerpt.mediaID,
               excerpt.audio.routing == nil, excerpt.audio.voice == nil, excerpt.groupID == nil,
               let original = media(old),excerpt.sourceStart + seconds(length) <= original.duration+0.0001 {
                if preference == nil { preference = locate(middle)?.track }
                alternatives.append(SourceTake(media:old,start:excerpt.sourceStart))
                alternatives += excerpt.takes ?? []
                delete([middle])
            } else { update(middle) { $0.audio.isMuted = true } }
        }
        var seen:Set<UUID> = [recording.id]
        let unique = alternatives.filter { seen.insert($0.id).inserted }
        if !unique.isEmpty { take.takes = unique }
        let target = tracks.indices.first { i in
            let t = tracks[i]
            return (preference == nil || preference == i) && t.kind == .audio && !t.isLocked && !t.isMuted && t.isFree(span)
        } ?? tracks.indices.first { i in
            let t = tracks[i]
            return t.kind == .audio && !t.isLocked && !t.isMuted && t.isFree(span)
        } ?? addTrack(.audio)
        return place(take,onTrack:target)
    }
}

