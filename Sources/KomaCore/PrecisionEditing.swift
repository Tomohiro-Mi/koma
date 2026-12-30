import Foundation

public struct SourceTake: Equatable, Codable, Sendable, Identifiable {
    public var media:UUID
    public var start:Double
    public var id:UUID { media }
}

public enum SourceEdit:String, CaseIterable, Sendable {
    case insert = "挿入", overwrite = "上書き", fit = "区間に合わせる"
}

public extension Project {
    /// 前後の尺を変え、真ん中のカットは使う場面と長さを保ったまま動かす。
    @discardableResult
    mutating func slide(_ id:UUID, by frames:Int) throws -> Int {
        guard let l = locate(id), !tracks[l.track].isLocked, let a = previousAdjacent(id),
              let b = clip(id), let c = tracks[l.track].clips.first(where: { $0.start == b.end }),
              ![a,c].contains(where:{ $0.hasTimeCurve || $0.sequenceID != nil }) else {
            throw StudioError("前後に等速または一定速のカットが接するクリップを選んでください。")
        }
        var delta = max(1-a.duration,min(c.duration-1,frames))
        if delta > 0, let m = mediaItem(for:a),m.kind != .photo,!a.isFrozen {
            let room = a.isReversed ? a.sourceStart : m.duration-a.sourceStart-a.sourceLength(fps:fps)
            delta = min(delta,Int(max(0,min(Double(Int32.max),room*Double(fps)/a.speed+0.0001))))
        }
        if delta < 0, let m = mediaItem(for:c),m.kind != .photo,!c.isFrozen {
            let room = c.isReversed ? m.duration-c.sourceStart-c.sourceLength(fps:fps) : c.sourceStart
            delta = max(delta,-Int(max(0,min(Double(Int32.max),room*Double(fps)/c.speed+0.0001))))
        }
        guard delta != 0 else { return 0 }
        let time = seconds(delta), rate = fps
        update(a.id) {
            $0.duration += delta
            $0.adjustAttachment(from:a,by:0)
            if $0.isReversed { $0.sourceStart = max(0,$0.sourceStart - time * $0.sourceRate) }
        }
        update(b.id) { $0.start += delta }
        update(c.id) { c in
            let before = c
            c.start += delta; c.duration -= delta
            c.adjustAttachment(from:before,by:delta)
            if !c.isReversed { c.sourceStart = max(0,c.sourceStart+time*c.sourceRate) }
            if c.scene != nil || c.title?.elements.contains(where:{ $0.letterEffects != nil }) == true || c.graphic != nil || c.composite != nil || c.gradeGraph != nil { c.designOffset = c.designTime(Double(delta),fps:rate) }
            c.mapKeyframes { $0.map { var k = $0; k.time -= delta; return k } }
        }
        return delta
    }

    /// 映像の切れ目を動かさず、隣接する撮影音の境界だけを独立した行でロールする。
    @discardableResult
    mutating func splitAudioEdit(_ right:UUID, delta:Int) throws -> Int {
        guard let l = locate(right), tracks[l.track].kind == .video, !tracks[l.track].isLocked, !tracks[l.track].isMuted,
              let a = previousAdjacent(right), let b = clip(right),
              [a,b].allSatisfy({ mediaItem(for:$0)?.hasAudio == true && !$0.audio.isMuted && !$0.isFrozen && !$0.isReversed && !$0.hasTimeCurve })
        else { throw StudioError("音が付いた連続する動画の右側を選んでください。静止、逆再生、可変速は対象外です。") }
        var copy = self
        let lane = copy.addTrack(.audio,name:delta < 0 ? "J カット" : "L カット")
        copy.tracks[lane].volume = tracks[l.track].volume
        for source in [a,b] {
            var audio = Clip(content:source.content,start:source.start,duration:source.duration,name:source.name)
            audio.sourceStart = source.sourceStart; audio.speed = source.speed; audio.audio = source.audio
            audio.keyframes[AnimProperty.volume.rawValue] = source.keyframes[AnimProperty.volume.rawValue]
            copy.tracks[lane].clips.append(audio)
            copy.update(source.id) { $0.audio.isMuted = true }
        }
        let shift = copy.roll(copy.tracks[lane].clips[1].id,by:delta)
        guard shift != 0 else { throw StudioError("前後の音声に余裕がありません。元の素材を少し短くしてから試してください。") }
        self = copy
        return shift
    }

    /// 3 点編集とフィット。挿入時は全行を同じ時刻で分割して同期させ、上書き時は選んだ行だけ置換する。
    @discardableResult
    mutating func placeSource(_ id: UUID,on trackID: UUID,at frame:Int, range:Range<Int>?, mode:SourceEdit) throws -> UUID {
        guard let m = media(id), let i = trackIndex(trackID), !tracks[i].isLocked, !tracks[i].isHidden,
              !(m.kind == .audio && tracks[i].kind == .video), tracks[i].kind == .video || m.hasAudio || m.kind == .audio else {
            throw StudioError("素材に合う編集可能なトラックを指定してください。")
        }
        let original = m.useRange
        let a = range?.lowerBound ?? frame, sourceFrames = m.kind == .photo ? fps * 3 : max(1,frames(original.upperBound-original.lowerBound))
        let duration = mode == .fit ? range?.count ?? 0 : sourceFrames
        guard duration > 0, a >= 0, a <= Int(Int32.max)-duration else { throw StudioError("I と O で映像側の区間を指定してください。") }
        var c = Clip(content:.media(id),start:a,duration:duration,name:m.name)
        c.sourceStart = m.kind == .photo ? 0 : original.lowerBound
        if mode == .fit && m.kind != .photo {
            c.speed = (original.upperBound-original.lowerBound)/seconds(duration)
            guard (0.05...20).contains(c.speed) else { throw StudioError("区間に合わせる速度は 0.05〜20 倍です。") }
        }
        if mode == .insert {
            guard duration <= Int(Int32.max)-self.duration,
                  !tracks.contains(where:{ t in t.isLocked && t.sync != .fixed && t.clips.contains(where:{ $0.end > a }) }),
                  !markers.contains(where:{ $0.frame > Int(Int32.max)-duration }) else { throw StudioError("ロック中のトラックがあるため、同期を保って挿入できません。") }
            for t in tracks.indices where t == i || tracks[t].sync != .fixed {
                if let current = tracks[t].clip(at:a),current.start < a { split(current.id,at:a) }
                for k in tracks[t].clips.indices where tracks[t].clips[k].start >= a { tracks[t].clips[k].start += duration }
            }
            for k in markers.indices where markers[k].frame >= a { markers[k].frame += duration }
        } else {
            for f in [a+duration,a] {
                if let item = tracks[i].clip(at:f),item.start < f { split(item.id,at:f) }
            }
            tracks[i].clips.removeAll { $0.range.overlaps(c.range) }
        }
        tracks[i].clips.append(c); sortClips()
        if mode != .insert || i != mainIndex || a > 0 && previousAdjacent(c.id) == nil { isMagnetic = false }
        return c.id
    }

    mutating func makeSubclip(_ id:UUID,name:String) throws -> UUID {
        guard var m = media(id), m.kind != .photo, m.hasUseRange else { throw StudioError("下見で I / O を指定してください。") }
        m.id = UUID(); m.name = name.isEmpty ? m.name + "・部分" : name
        m.stackID = nil; m.isStackTop = nil; m.isLoose = true; m.bin = "サブクリップ"
        media.append(m)
        return m.id
    }

    /// 候補のファイルは素材と一緒に収集する。元テイクに戻せるよう、最初の範囲も保存。
    mutating func audition(_ id:UUID, media new:UUID) throws {
        guard let l = locate(id),!tracks[l.track].isLocked,let c = clip(id),let old = mediaItem(for:c),let item = media(new),
              (item.kind == .audio) == (old.kind == .audio), !c.hasTimeCurve && !c.isFrozen else { throw StudioError("通常速度の同じ種類の素材を指定してください。") }
        var takes = c.takes ?? []
        let start = takes.first(where: { $0.media == new })?.start ?? item.useRange.lowerBound
        guard start.isFinite, start >= -0.000001, item.kind == .photo || start + c.sourceLength(fps:fps) <= item.duration+0.0001 else { throw StudioError("選んだ場面より素材が短いため、切り替えられません。") }
        takes.removeAll { $0.media == old.id || $0.media == new }
        takes.append(SourceTake(media:old.id,start:c.sourceStart))
        update(id) { $0.sourceStart = max(0, start); $0.takes = takes; $0.reframe = nil; $0.content = .media(new); $0.name = item.name }
    }
}
