import Foundation

// MARK: - 編集操作
//
// すべて Project の値を書き換えるだけの純粋な操作。取り消しは値のスナップショットで行う。

public enum TrimEdge: Sendable { case leading, trailing }

public extension Project {
    // MARK: 参照

    func locate(_ id: UUID) -> (track: Int, clip: Int)? {
        for t in tracks.indices {
            if let c = tracks[t].clips.firstIndex(where: { $0.id == id }) { return (t, c) }
        }
        return nil
    }

    func clip(_ id: UUID) -> Clip? {
        guard let l = locate(id) else { return nil }
        return tracks[l.track].clips[l.clip]
    }

    func trackIndex(_ id: UUID) -> Int? { tracks.firstIndex { $0.id == id } }
    var mainIndex: Int? { tracks.firstIndex { $0.kind == .video } }
    func isMain(_ clipID: UUID) -> Bool { locate(clipID)?.track == mainIndex }

    /// 同じグループのクリップを含めた選択範囲
    func expandingGroups(_ ids: Set<UUID>) -> Set<UUID> {
        let all = tracks.flatMap(\.clips)
        let groups = Set(all.filter { ids.contains($0.id) }.compactMap(\.groupID))
        guard !groups.isEmpty else { return ids }
        return ids.union(all.filter { $0.groupID.map(groups.contains) ?? false }.map(\.id))
    }

    /// 直前に隙間なく接しているクリップ
    func previousAdjacent(_ clipID: UUID) -> Clip? {
        guard let l = locate(clipID), l.clip > 0 else { return nil }
        let prev = tracks[l.track].clips[l.clip - 1]
        return prev.end == tracks[l.track].clips[l.clip].start ? prev : nil
    }

    // MARK: 更新の基本

    mutating func update(_ id: UUID, _ body: (inout Clip) -> Void) {
        guard let l = locate(id) else { return }
        body(&tracks[l.track].clips[l.clip])
    }

    mutating func update(_ ids: Set<UUID>, _ body: (inout Clip) -> Void) {
        for t in tracks.indices {
            for c in tracks[t].clips.indices where ids.contains(tracks[t].clips[c].id) { body(&tracks[t].clips[c]) }
        }
    }

    mutating func sortClips() {
        for t in tracks.indices { tracks[t].clips.sort { $0.start < $1.start } }
    }

    @discardableResult
    mutating func addTrack(_ kind: TrackKind, name: String? = nil) -> Int {
        let count = tracks.filter { $0.kind == kind }.count
        let label = name ?? (kind == .video ? (count == 0 ? "メイン" : "映像 \(count + 1)") : "音声 \(count + 1)")
        let track = Track(kind: kind, name: label)
        if kind == .video, let lastVideo = tracks.lastIndex(where: { $0.kind == .video }) {
            tracks.insert(track, at: lastVideo + 1)
            return lastVideo + 1
        }
        if kind == .video { tracks.insert(track, at: 0); return 0 }
        tracks.append(track)
        return tracks.count - 1
    }

    mutating func removeTrack(_ id: UUID) {
        guard let i = trackIndex(id), i != mainIndex else { return }
        tracks.remove(at: i)
    }

    /// メイントラックを変える操作を包む。磁石が有効なら隙間を詰め、上に載ったクリップも一緒に動かす。
    mutating func editingMain(_ body: (inout Project) -> Void) {
        guard let m = mainIndex else { return body(&self) }
        let before = tracks[m].clips
        let mainID = tracks[m].id
        body(&self)
        sortClips()
        guard isMagnetic, let m = trackIndex(mainID),!tracks[m].isLocked else { relocateOverlaps(); return }

        var cursor = 0
        for i in tracks[m].clips.indices {
            tracks[m].clips[i].start = cursor
            cursor += tracks[m].clips[i].duration
        }
        followStory(before,main:m,end:cursor)
        relocateOverlaps()
    }

    /// 同じトラックで重なったクリップを、空いているトラックへ逃がす
    mutating func relocateOverlaps() {
        sortClips()
        var evicted: [(TrackKind, Clip)] = []
        for t in tracks.indices {
            var kept: [Clip] = []
            for clip in tracks[t].clips {
                if let last = kept.last, last.end > clip.start { evicted.append((tracks[t].kind, clip)) } else { kept.append(clip) }
            }
            tracks[t].clips = kept
        }
        for (kind, clip) in evicted {
            let t = freeTrack(kind, for: clip.range) ?? addTrack(kind)
            tracks[t].clips.append(clip)
            tracks[t].clips.sort { $0.start < $1.start }
        }
    }

    /// 範囲が空いているトラック。映像ではメインを避ける。
    func freeTrack(_ kind: TrackKind, for range: Range<Int>, preferring: Int? = nil) -> Int? {
        if let p = preferring, tracks.indices.contains(p), tracks[p].kind == kind, !tracks[p].isLocked, tracks[p].isFree(range) { return p }
        return tracks.indices.first {
            tracks[$0].kind == kind && $0 != mainIndex && !tracks[$0].isLocked && tracks[$0].isFree(range)
        }
    }

    // MARK: 追加

    /// クリップを置く。置き先が埋まっていれば空いたトラックを使う。
    @discardableResult
    mutating func place(_ clip: Clip, onTrack target: Int?) -> UUID {
        var clip = clip
        clip.start = max(0, clip.start)
        let kind: TrackKind = {
            if let target, tracks.indices.contains(target) { return tracks[target].kind }
            if let item = mediaItem(for: clip), item.kind == .audio { return .audio }
            return .video
        }()
        if target == mainIndex, kind == .video, isMagnetic,mainTrack?.isLocked != true {
            insertInMain([clip], at: clip.start)
            return clip.id
        }
        let t = freeTrack(kind, for: clip.range, preferring: target) ?? addTrack(kind)
        tracks[t].clips.append(clip)
        tracks[t].clips.sort { $0.start < $1.start }
        return clip.id
    }

    /// メイントラックのいちばん近い境目へ差し込む
    mutating func insertInMain(_ clips: [Clip], at frame: Int) {
        guard let mainIndex,!tracks[mainIndex].isLocked else { return }
        editingMain { p in
            let m = p.mainIndex!
            let existing = p.tracks[m].clips
            let index = existing.firstIndex { frame < $0.start + $0.duration / 2 } ?? existing.count
            // 並び順を保つため仮の開始位置を振り直す
            var list = existing
            list.insert(contentsOf: clips, at: index)
            if p.isMagnetic {
                var cursor = 0
                for i in list.indices { list[i].start = cursor; cursor += list[i].duration }
            } else {
                var cursor = max(frame, index > 0 ? existing[index - 1].end : 0)
                for i in index..<(index + clips.count) { list[i].start = cursor; cursor += list[i].duration }
                for i in (index + clips.count)..<max(index + clips.count, list.count) where list[i].start < cursor {
                    list[i].start = cursor; cursor = list[i].end
                }
            }
            p.tracks[m].clips = list
        }
    }

    // MARK: 分割・トリム

    @discardableResult
    mutating func split(_ id: UUID, at frame: Int) -> UUID? {
        guard let l = locate(id) else { return nil }
        let clip = tracks[l.track].clips[l.clip]
        guard frame > clip.start, frame < clip.end, !tracks[l.track].isLocked else { return nil }
        let (a,b) = Self.splitPair(clip,at:frame,fps:fps)
        tracks[l.track].clips.replaceSubrange(l.clip...l.clip, with: [a, b])
        return b.id
    }

    /// Callers already know the containing clip. Share the same trimming logic
    /// when splitting many disjoint source ranges in a single pass.
    internal static func splitPair(_ clip:Clip,at frame:Int,fps:FrameRate) -> (Clip,Clip) {
        precondition(clip.start < frame && frame < clip.end)
        let local = frame - clip.start
        var a = clip, b = clip
        b.id = UUID(); b.layerFamily = clip.layerKey
        if clip.scene != nil || clip.title?.elements.contains(where:{ $0.letterEffects != nil }) == true || clip.graphic != nil || clip.composite != nil || clip.gradeGraph != nil { b.designOffset = clip.designTime(Double(local), fps: fps) }
        if clip.audio.routing != nil {
            a.audio.patch.tail = nil
            b.audio.patch.head = nil
        }
        a.duration = local
        b.start = frame
        b.duration = clip.duration - local
        a.adjustAttachment(from:clip,by:0);b.adjustAttachment(from:clip,by:local)
        let cut = clip.sourceTime(atLocal: Double(local), fps: fps)
        if clip.isReversed {
            a.sourceStart = cut
            b.sourceStart = clip.sourceStart
        } else {
            b.sourceStart = cut
        }
        if clip.hasTimeCurve {
            a.sliceTime(from:clip,first:0,limit:local,fps:fps)
            b.sliceTime(from:clip,first:local,limit:clip.duration,fps:fps)
        }
        b.transition = nil
        b.animIn = nil; a.animOut = nil
        a.audio.fadeOut = 0; b.audio.fadeIn = 0
        for i in clip.effects.indices {
            guard let keys = clip.effects[i].keyframes, !keys.isEmpty else { continue }
            (a.effects[i].keyframes, b.effects[i].keyframes) = KeyframeMath.split(keys, at: local)
        }
        for (key, keys) in clip.keyframes {
            (a.keyframes[key], b.keyframes[key]) = KeyframeMath.split(keys, at: local)
        }
        return (a,b)
    }

    /// frame で映っているコマを止めた、静止のクリップを差し込む。続きはその後ろへずれる。
    @discardableResult
    mutating func freeze(_ id: UUID, at frame: Int, seconds: Double = 2) -> UUID? {
        guard let l = locate(id), !tracks[l.track].isLocked, tracks[l.track].kind == .video else { return nil }
        let clip = tracks[l.track].clips[l.clip]
        guard clip.range.contains(frame), !clip.isFrozen, mediaItem(for: clip)?.kind == .video else { return nil }
        let local = Double(frame - clip.start)
        var still = clip
        still.id = UUID()
        still.isFrozen = true
        // 逆再生では、境目の時刻の1つ前のコマが映っている
        still.sourceStart = max(0, clip.sourceTime(atLocal: local, fps: fps) - (clip.isReversed ? 0.002 : 0))
        still.isReversed = false; still.isSmooth = false
        still.speed = 1; still.speedCurve = .constant;still.timeMap = nil
        still.duration = max(1, frames(seconds))
        for p in AnimProperty.allCases where clip.hasKeyframes(p) {
            let v = clip.value(p, atLocal: local)
            still.keyframes[p.rawValue] = p == .blur ? [Keyframe(time: 0, value: v)] : nil
            still.setBase(p, v)
        }
        for i in still.effects.indices where still.effects[i].isAnimated {
            still.effects[i].amount = still.effects[i].amount(atLocal: local); still.effects[i].keyframes = nil
        }
        still.motion = .none
        still.animIn = nil; still.animOut = nil; still.transition = nil
        still.audio.isMuted = true; still.audio.ducksMusic = false
        still.audio.fadeIn = 0; still.audio.fadeOut = 0

        let next: UUID
        if let b = split(id, at: frame) { next = b } else {
            // 先頭で止めるときは、出てくる動きと切り替えを静止のほうへ移す
            still.animIn = clip.animIn; still.transition = clip.transition
            update(id) { $0.animIn = nil; $0.transition = nil }
            next = id
        }
        let insert: (inout Project) -> Void = { p in
            guard let n = p.locate(next) else { return }
            still.start = p.tracks[n.track].clips[n.clip].start
            p.tracks[n.track].clips.insert(still, at: n.clip)
            var cursor = still.end
            for i in (n.clip + 1)..<p.tracks[n.track].clips.count where p.tracks[n.track].clips[i].start < cursor {
                p.tracks[n.track].clips[i].start = cursor; cursor = p.tracks[n.track].clips[i].end
            }
        }
        if l.track == mainIndex { editingMain(insert) } else { insert(&self) }
        return still.id
    }

    /// 端を動かせる範囲（フレーム）
    func trimLimits(_ id: UUID, edge: TrimEdge) -> ClosedRange<Int> {
        guard let l = locate(id) else { return 0...0 }
        let clips = tracks[l.track].clips
        let clip = clips[l.clip]
        let free = isMagnetic && l.track == mainIndex
        let item = mediaItem(for: clip)
        let timed = !clip.isFrozen && (item.map { $0.kind != .photo } ?? false)
        let perFrame = clip.speed / Double(fps)
        switch edge {
        case .leading:
            var low = free ? Int.min / 4 : (l.clip > 0 ? clips[l.clip - 1].end : 0)
            if timed, let item {
                let room = clip.isReversed ? item.duration - clip.sourceStart - clip.sourceLength(fps: fps) : clip.sourceStart
                let handle = clip.hasTimeCurve ? clip.timeHandle(leading:true,mediaDuration:item.duration,fps:fps) : Int(min(1e10,max(0,room)/perFrame+1e-6))
                low = max(low,clip.start-handle)
            }
            return min(low, clip.end - 1)...(clip.end - 1)
        case .trailing:
            var high = free ? Int.max / 4 : (l.clip + 1 < clips.count ? clips[l.clip + 1].start : Int.max / 4)
            if timed, let item {
                let room = clip.isReversed ? clip.sourceStart : item.duration - clip.sourceStart - clip.sourceLength(fps: fps)
                let handle = clip.hasTimeCurve ? clip.timeHandle(leading:false,mediaDuration:item.duration,fps:fps) : Int(min(1e10,max(0,room)/perFrame+1e-6))
                high = min(high,clip.end+handle)
            }
            return (clip.start + 1)...max(high, clip.start + 1)
        }
    }

    mutating func trim(_ id: UUID, edge: TrimEdge, to frame: Int) {
        guard let l = locate(id), !tracks[l.track].isLocked else { return }
        let target = frame.clamped(to: trimLimits(id, edge: edge))
        let apply: (inout Clip, FrameRate) -> Void = { clip, fps in
            let original = clip
            let perFrame = clip.sourceRate / Double(fps)
            switch edge {
            case .leading:
                let delta = target - clip.start
                if !clip.isReversed { clip.sourceStart = max(0, clip.sourceStart + Double(delta) * perFrame) }
                clip.start = target
                clip.duration -= delta
                if clip.scene != nil || clip.title?.elements.contains(where:{ $0.letterEffects != nil }) == true || clip.graphic != nil || clip.composite != nil || clip.gradeGraph != nil { clip.designOffset = clip.designTime(Double(delta), fps: fps) }
                clip.mapKeyframes { $0.map { var k = $0; k.time -= delta; return k } }
            case .trailing:
                let delta = target - clip.end
                if clip.isReversed { clip.sourceStart = max(0, clip.sourceStart - Double(delta) * perFrame) }
                clip.duration += delta
            }
            clip.adjustAttachment(from:original,by:clip.start-original.start)
            clip.sliceTime(from:original,first:clip.start-original.start,limit:clip.end-original.start,fps:fps)
        }
        let fps = fps
        if l.track == mainIndex, isMagnetic {
            editingMain { p in p.update(id) { apply(&$0, fps) } }
        } else {
            update(id) { apply(&$0, fps) }
        }
    }

    /// 長さと位置を変えずに、使う場面だけを delta 秒ずらす。同じ場面の音を切り離してあれば、一緒にずらす。
    mutating func slip(_ id: UUID, by delta: Double) {
        guard let l = locate(id), !tracks[l.track].isLocked, let c = clip(id), let m = mediaItem(for: c), m.kind != .photo else { return }
        let kind = tracks[l.track].kind
        let mates = [c] + tracks.filter { !$0.isLocked && $0.kind != kind }.flatMap(\.clips).filter { ($0.mediaID == c.mediaID && $0.start == c.start && $0.duration == c.duration && $0.speed == c.speed && !$0.isFrozen && abs($0.sourceStart - c.sourceStart) < 0.001) }
        let room = max(0, m.duration - c.sourceLength(fps: fps)), to = (c.sourceStart + delta).clamped(to: 0...room)
        update(Set(mates.map(\.id))) { $0.sourceStart = to }
    }

    /// 長さを直接指定する（写真・タイトル・動画の末尾トリム）
    mutating func setDuration(_ ids: Set<UUID>, _ duration: Int) {
        let ordered = tracks.flatMap(\.clips).filter { ids.contains($0.id) }.map(\.id)
        for id in ordered {
            guard let clip = clip(id) else { continue }
            trim(id, edge: .trailing, to: clip.start + max(1, duration))
        }
    }

    /// 速さを変える。使う素材の範囲は変えず、長さのほうを変える。
    mutating func setSpeed(_ id: UUID, _ speed: Double) {
        guard let l = locate(id), !tracks[l.track].isLocked, !tracks[l.track].clips[l.clip].isFrozen else { return }
        let s = speed.clamped(to: 0.05...20)
        let main = l.track == mainIndex
        let fps = fps
        let body: (inout Project) -> Void = { p in
            p.update(id) { c in
                let length = c.sourceLength(fps: fps)
                guard length > 1e-9 else { return }
                c.speed = s
                c.duration = max(1, Int((length / s * Double(fps) + 1e-6).rounded(.down)))
            }
            p.sortClips()
        }
        if main { editingMain(body) } else { body(&self); relocateOverlaps() }
    }

    // MARK: 削除

    mutating func delete(_ ids: Set<UUID>, ripple: Bool = false) {
        let targets = ids.intersection(tracks.filter { !$0.isLocked }.flatMap(\.clips).map(\.id))
        guard !targets.isEmpty else { return }
        editingMain { p in
            for t in p.tracks.indices {
                let removed = p.tracks[t].clips.filter { targets.contains($0.id) }
                guard !removed.isEmpty else { continue }
                p.tracks[t].clips.removeAll { targets.contains($0.id) }
                let packed = p.isMagnetic && t == p.mainIndex
                if ripple, !packed {
                    for c in p.tracks[t].clips.indices {
                        let shift = removed.filter { $0.end <= p.tracks[t].clips[c].start }.reduce(0) { $0 + $1.duration }
                        p.tracks[t].clips[c].start -= shift
                    }
                }
            }
        }
        pruneEmptyTracks()
    }

    /// 自動で増えたトラックのうち、空になったものを片付ける（最初の4本は残す）
    mutating func pruneEmptyTracks() {
        for kind in [TrackKind.video, .audio] {
            while tracks.filter({ $0.kind == kind }).count > 2,
                  let i = tracks.lastIndex(where: { $0.kind == kind }), tracks[i].clips.isEmpty, !tracks[i].isLocked {
                tracks.remove(at: i)
            }
        }
    }

    /// 選んだ位置の隙間を詰める
    mutating func closeGap(track: Int, at frame: Int) {
        guard tracks.indices.contains(track), tracks[track].clip(at: frame) == nil else { return }
        let previousEnd = tracks[track].clips.last { $0.end <= frame }?.end ?? 0
        guard let next = tracks[track].clips.first(where: { $0.start > frame }) else { return }
        let shift = next.start - previousEnd
        for c in tracks[track].clips.indices where tracks[track].clips[c].start >= next.start { tracks[track].clips[c].start -= shift }
    }

    // MARK: 移動

    /// まとめて動かす。trackDelta は同じ種類のトラックの中での段数。
    mutating func move(_ ids: Set<UUID>, by delta: Int, trackDelta: Int) {
        let moving = tracks.enumerated().flatMap { t, track in track.clips.filter { ids.contains($0.id) }.map { (t, $0) } }
            .filter { !tracks[$0.0].isLocked }
        guard !moving.isEmpty else { return }
        let shift = max(delta, -(moving.map(\.1.start).min() ?? 0))
        let movingIDs = Set(moving.map(\.1.id))

        func destination(_ t: Int) -> Int {
            let peers = tracks.indices.filter { tracks[$0].kind == tracks[t].kind }
            let k = (peers.firstIndex(of: t)! + (tracks[t].kind == .video ? trackDelta : -trackDelta)).clamped(to: 0...(peers.count - 1))
            return peers[k]
        }
        let plan = moving.map { (to: destination($0.0), clip: $0.1) }

        // メインの中だけで動かすときは並べ替えにする
        if isMagnetic, plan.allSatisfy({ $0.to == mainIndex }), moving.allSatisfy({ $0.0 == mainIndex }) {
            reorderMain(movingIDs, by: delta)
            return
        }
        editingMain { p in
            for t in p.tracks.indices { p.tracks[t].clips.removeAll { movingIDs.contains($0.id) } }
        }
        for (to, clip) in plan.sorted(by: { $0.clip.start < $1.clip.start }) {
            var c = clip
            c.start = max(0, clip.start + shift)
            place(c, onTrack: to)
        }
        pruneEmptyTracks()
    }

    private mutating func reorderMain(_ ids: Set<UUID>, by delta: Int) {
        editingMain { p in
            let m = p.mainIndex!
            let all = p.tracks[m].clips
            let moving = all.filter { ids.contains($0.id) }
            let rest = all.filter { !ids.contains($0.id) }
            guard let first = moving.first else { return }
            let forward = delta > 0
            // 動かした先の先頭（左向き）または末尾（右向き）が相手の中央を越えたら入れ替える
            let probe = forward ? moving.last!.end + delta : first.start + delta
            let index = rest.firstIndex { forward ? probe < $0.start + $0.duration / 2 : probe < $0.start + $0.duration / 2 } ?? rest.count
            var list = rest
            list.insert(contentsOf: moving, at: index)
            var cursor = 0
            for i in list.indices { list[i].start = cursor; cursor += list[i].duration }
            p.tracks[m].clips = list
        }
    }

    // MARK: 複製・貼り付け

    @discardableResult
    mutating func duplicate(_ ids: Set<UUID>) -> Set<UUID> {
        let source = tracks.enumerated().flatMap { t, track in track.clips.filter { ids.contains($0.id) }.map { (t, $0) } }
        guard let last = source.map(\.1.end).max(), let first = source.map(\.1.start).min() else { return [] }
        return paste(source.map { ClipboardItem(clip: $0.1, track: $0.0) }, at: last, origin: first)
    }

    @discardableResult
    mutating func paste(_ items: [ClipboardItem], at frame: Int, origin: Int? = nil) -> Set<UUID> {
        guard let base = origin ?? items.map(\.clip.start).min() else { return [] }
        var created: Set<UUID> = []
        var groups: [UUID: UUID] = [:]
        var mainClips: [Clip] = []
        var links:[UUID:UUID] = [:]
        for item in items { links[item.clip.layerKey] = UUID() }
        for item in items.sorted(by: { $0.clip.start < $1.clip.start }) {
            var c = item.clip
            let original = c.layerKey
            c.remapLayerKeys { links[$0] ?? $0 }
            c.id = item.clip.layerFamily == nil ? (links[original] ?? UUID()) : UUID()
            c.start = max(0, frame + c.start - base)
            if let g = c.groupID { groups[g] = groups[g] ?? UUID(); c.groupID = groups[g] }
            created.insert(c.id)
            if item.track == mainIndex, isMagnetic { mainClips.append(c) } else { place(c, onTrack: tracks.indices.contains(item.track) ? item.track : nil) }
        }
        if !mainClips.isEmpty { insertInMain(mainClips, at: frame) }
        return created
    }

    // MARK: 音声

    /// 動画の音声を別クリップに分ける
    @discardableResult
    mutating func detachAudio(_ id: UUID) -> UUID? {
        guard let clip = clip(id), let item = mediaItem(for: clip), item.kind == .video, item.hasAudio, !clip.audio.isMuted else { return nil }
        var audio = Clip(content: clip.content, start: clip.start, duration: clip.duration, name: clip.name)
        audio.sourceStart = clip.sourceStart
        audio.speed = clip.speed
        audio.speedCurve = clip.speedCurve
        audio.timeMap = clip.timeMap;audio.isReversed = clip.isReversed
        audio.audio = clip.audio
        let t = freeTrack(.audio, for: clip.range) ?? addTrack(.audio)
        tracks[t].clips.append(audio)
        tracks[t].clips.sort { $0.start < $1.start }
        update(id) { $0.audio.isMuted = true }
        return audio.id
    }

    /// 指定した素材区間（秒）だけを残す。無音カットに使う。
    mutating func keepSourceRanges(_ id: UUID, _ ranges: [ClosedRange<Double>]) {
        guard let clip = clip(id), !clip.isReversed, !clip.isFrozen, !clip.hasTimeCurve, !ranges.isEmpty else { return }
        let begin = clip.sourceStart, end = clip.sourceStart + clip.sourceLength(fps: fps)
        var pieces: [Clip] = []
        var cursor = clip.start
        for r in ranges {
            let lo = max(begin, r.lowerBound), hi = min(end, r.upperBound)
            let frames = Int(((hi - lo) / clip.speed * Double(fps)).rounded(.down))
            guard frames >= 2 else { continue }
            var piece = clip
            piece.id = pieces.isEmpty ? clip.id : UUID()
            piece.sourceStart = lo
            piece.start = cursor
            piece.duration = frames
            if !pieces.isEmpty { piece.transition = nil }
            cursor += frames
            pieces.append(piece)
        }
        guard !pieces.isEmpty else { return }
        editingMain { p in
            guard let l = p.locate(id) else { return }
            p.tracks[l.track].clips.replaceSubrange(l.clip...l.clip, with: pieces)
        }
    }

    // MARK: 素材の差し替え・設定

    mutating func replaceMedia(_ clipID: UUID, with item: MediaItem) {
        if !media.contains(where: { $0.id == item.id }) { media.append(item) }
        let fps = fps
        update(clipID) { c in
            c.content = .media(item.id)
            c.name = item.name
            c.colorMatch = nil // 前の絵から求めたものなので引き継がない
            c.takes = nil; c.reframe = nil; c.sourceStart = 0
            c.isReversed = false
            c.isFrozen = false
            c.stabilization = nil
            c.audio.level = nil
            if item.kind == .photo { c.timeMap = nil;c.speedCurve = .constant }
            if let original = c.timeMap,original.span > item.duration,item.duration > 0 {
                let keys = original.editableKeys().map { k -> TimeMap.Knot in
                    var scaled = k;scaled.source = k.source/original.span*item.duration;return scaled
                }
                if var fitted = try? TimeMap(keys) {
                    fitted.reverseSound = original.reverseSound;fitted.exclusiveOut = original.exclusiveOut
                    c.timeMap = fitted;c.speed = fitted.span*Double(fps)/Double(c.duration)
                }
            }
            if item.hasUseRange, item.kind == .video {
                // 下見で選んだ範囲があれば、その中から取る
                let r = item.useRange, need = c.sourceLength(fps: fps)
                if item.duration >= need {
                    c.sourceStart = (r.upperBound - r.lowerBound >= need ? r.lowerBound : (r.lowerBound + r.upperBound - need) / 2).clamped(to: 0...(item.duration - need))
                } else { c.speed = max(0.05, item.duration / (Double(c.duration) / Double(fps))) }
            } else if item.kind == .video {
                let need = c.sourceLength(fps: fps)
                if item.duration >= need {
                    let center = item.highlight ?? item.duration / 2
                    c.sourceStart = (center - need / 2).clamped(to: 0...(item.duration - need))
                } else {
                    // 素材が短いときは枠の長さを守り、速度を落として埋める
                    c.speed = max(0.05, item.duration / (Double(c.duration) / Double(fps)))
                }
            }
            c.focusX = item.focusX ?? 0.5
            c.focusY = item.focusY ?? 0.5
        }
    }

    mutating func setFPS(_ fps: FrameRate) {
        let ratio = Double(fps) / Double(settings.fps)
        guard ratio != 1 else { return }
        func scale(_ f: Int) -> Int { Int((Double(f) * ratio).rounded()) }
        for t in tracks.indices {
            for c in tracks[t].clips.indices {
                let clip = tracks[t].clips[c]
                let s = scale(clip.start)
                tracks[t].clips[c].duration = max(1, scale(clip.end) - s)
                tracks[t].clips[c].start = s
                tracks[t].clips[c].audio.fadeIn = scale(clip.audio.fadeIn)
                tracks[t].clips[c].audio.fadeOut = scale(clip.audio.fadeOut)
                if let tr = clip.transition { tracks[t].clips[c].transition?.duration = max(2, scale(tr.duration)) }
                tracks[t].clips[c].mapKeyframes { $0.map { var k = $0; k.time = scale(k.time); return k } }
            }
        }
        for i in markers.indices { markers[i].frame = scale(markers[i].frame) }
        if let origin = settings.timecodeOffset {
            // 開始タイムコードは「時:分:秒」の表示を保つ
            settings.timecodeOffset = origin / settings.fps * fps.base + (origin % settings.fps) * fps.base / settings.fps.base
        }
        settings.fps = fps
    }

    // MARK: 吸着

    /// ドラッグ中に吸い付く位置
    func snapPoints(excluding ids: Set<UUID>, playhead: Int?) -> [Int] {
        var points: Set<Int> = [0]
        for clip in tracks.flatMap(\.clips) where !ids.contains(clip.id) { points.insert(clip.start); points.insert(clip.end) }
        for m in markers { points.insert(m.frame) }
        if let playhead { points.insert(playhead) }
        return points.sorted()
    }
}

public struct ClipboardItem: Codable, Equatable, Sendable {
    public var clip: Clip
    public var track: Int
    public init(clip: Clip, track: Int) { self.clip = clip; self.track = track }
}

public enum Snapping {
    /// candidates のどれかが points に近ければ、そのずれを返す
    public static func offset(_ candidates: [Int], to points: [Int], within threshold: Int) -> (delta: Int, point: Int)? {
        var best: (Int, Int)?
        for c in candidates {
            var lo = 0, hi = points.count
            while lo < hi { let mid = (lo + hi) / 2; if points[mid] < c { lo = mid + 1 } else { hi = mid } }
            for k in [lo - 1, lo] where points.indices.contains(k) {
                let d = points[k] - c
                if abs(d) <= threshold, best == nil || abs(d) < abs(best!.0) { best = (d, points[k]) }
            }
        }
        return best.map { (delta: $0.0, point: $0.1) }
    }
}
