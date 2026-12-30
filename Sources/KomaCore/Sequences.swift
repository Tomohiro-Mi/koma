import Foundation

public struct FilmSequence: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var tracks: [Track]
    public var markers: [Marker]
    public var isMagnetic: Bool
    public var duration: Int { tracks.map { $0.clips.map(\.end).max() ?? 0 }.max() ?? 0 }
    public var clipCount: Int { tracks.reduce(0) { $0 + $1.clips.count } }
    public var links: [UUID] { tracks.flatMap { $0.clips.compactMap(\.sequenceID) } }
    public var mediaIDs: Set<UUID> {
        var ids = Set<UUID>()
        for t in tracks { for c in t.clips {
            if let key = c.mediaID { ids.insert(key) }
            if let key = c.renderedVideo { ids.insert(key) }
            if let takes = c.takes { ids.formUnion(takes.map(\.media)) }
        } }
        return ids
    }
}

public extension Clip {
    var sequenceID: UUID? { if case .sequence(let id) = content { return id }; return nil }
}

public extension Project {
    var activeSequence: FilmSequence {
        FilmSequence(id:sequenceKey ?? id,name:sequenceName ?? "メイン",tracks:tracks,markers:markers,isMagnetic:isMagnetic)
    }
    var sequences: [FilmSequence] { [activeSequence] + (sequenceBank ?? []) }
    var allUsedMedia: Set<UUID> {
        var result = activeSequence.mediaIDs
        for s in sequenceBank ?? [] { result.formUnion(s.mediaIDs) }
        return result
    }
    var renderedPictures: Set<UUID> {
        Set(sequences.flatMap { $0.tracks.flatMap { $0.clips.compactMap(\.renderedVideo) } })
    }
    mutating func setRenderedPicture(_ id:UUID,source:MediaItem?) throws {
        guard let loc = locate(id),let c = clip(id),c.sequenceID != nil,!tracks[loc.track].isLocked else {
            throw StudioError("固定する複合クリップを選択し、ロックを解除してください。")
        }
        if let source {
            guard source.kind == .video,!source.hasAudio,source.duration*Double(fps)+0.51 >= c.sourceStart*Double(fps)+Double(c.duration),
                  !media.contains(where:{ $0.id == source.id }) else { throw StudioError("固定映像の長さまたは形式が一致しません。") }
            media.append(source)
        }
        tracks[loc.track].clips[loc.clip].renderedVideo = source?.id
    }
    private mutating func keepSequenceKey() {
        if sequenceKey == nil { sequenceKey = id }
        if sequenceBank == nil { sequenceBank = [] }
    }
    mutating func switchSequence(_ destination:UUID) throws {
        guard destination != activeSequence.id else { return }
        guard let i = sequenceBank?.firstIndex(where:{ $0.id == destination }), let next = sequenceBank?[i] else { throw StudioError("シーケンスが見つかりません。") }
        let old = activeSequence
        sequenceBank![i] = old
        sequenceKey = next.id; sequenceName = next.name; tracks = next.tracks; markers = next.markers; isMagnetic = next.isMagnetic
    }
    @discardableResult
    mutating func createSequence(_ name:String, copy: Bool = false) throws -> UUID {
        let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, (sequenceBank?.count ?? 0) < 255 else { throw StudioError("名前を入力してください。シーケンスは 256 本までです。") }
        keepSequenceKey()
        var new = copy ? activeSequence : Project(name:name,settings:settings).activeSequence
        new.id = UUID(); new.name = name
        sequenceBank!.append(new)
        try switchSequence(new.id)
        return new.id
    }
    mutating func renameSequence(_ key:UUID,to value:String) throws {
        let name = value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else { throw StudioError("シーケンス名を入力してください。") }
        if activeSequence.id == key { sequenceName = name }
        else if let i = sequenceBank?.firstIndex(where: { $0.id == key }) { sequenceBank![i].name = name }
        else { throw StudioError("シーケンスがありません。") }
        func refresh(_ rows: inout [Track]) {
            for t in rows.indices {
                for i in rows[t].clips.indices where rows[t].clips[i].sequenceID == key { rows[t].clips[i].name = name }
            }
        }
        refresh(&tracks)
        for i in sequenceBank?.indices ?? 0..<0 { refresh(&sequenceBank![i].tracks) }
    }
    mutating func dropSequence(_ key:UUID) throws {
        guard activeSequence.id != key, !sequences.contains(where:{ $0.links.contains(key) }) else { throw StudioError("編集中または他のシーケンスで使用中です。") }
        sequenceBank?.removeAll { $0.id == key }
    }

    /// 展開したときの合計サイズをメモ化しながら検査する。壊れた自己参照を描画に渡さない。
    func checkSequenceLinks() throws {
        let all = sequences
        guard all.count <= 256, Set(all.map(\.id)).count == all.count else { throw StudioError("シーケンスの ID が重複しています。") }
        let map = Dictionary(uniqueKeysWithValues:all.map { ($0.id,$0) })
        let sources = Dictionary(media.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        for s in all { for track in s.tracks { for c in track.clips {
            if let id = c.renderedVideo, c.sequenceID == nil || sources[id]?.kind != .video || sources[id]?.hasAudio != false {
                throw StudioError("固定映像または元のシーケンスが見つかりません。")
            }
        } } }
        var sizes = [UUID:(cost:Int,depth:Int)]()
        var stack = Set<UUID>()
        func visit(_ key:UUID) throws -> (cost:Int,depth:Int) {
            if let found = sizes[key] { return found }
            guard let s = map[key], stack.insert(key).inserted else { throw StudioError("自分自身を含む構成や、参照先のないシーケンスは使えません。") }
            guard stack.count <= 12 else { throw StudioError("入れ子は 12 段までです。") }
            var count = s.clipCount+s.tracks.count, depth = 1
            for link in s.links {
                let size = try visit(link)
                count += size.cost; depth = max(depth,size.depth+1)
                guard count <= 160_000, depth <= 12 else { throw StudioError("複合クリップの展開数が上限を超えます。") }
            }
            stack.remove(key); sizes[key] = (count,depth); return (count,depth)
        }
        for s in all { _ = try visit(s.id) }
    }

    @discardableResult
    mutating func useSequence(_ key:UUID, at frame:Int) throws -> UUID {
        guard frame >= 0, let seq = sequenceBank?.first(where: { $0.id == key }), seq.duration > 0,
              frame <= Int(Int32.max)-seq.duration else { throw StudioError("空のシーケンスや編集中のシーケンスは配置できません。") }
        var p = self
        let c = Clip(content:.sequence(key),start:frame,duration:seq.duration,name:seq.name)
        let i = p.tracks.firstIndex(where:{ $0.kind == .video && !$0.isLocked && !$0.isHidden && $0.isFree(c.range) }) ?? p.addTrack(.video)
        p.tracks[i].clips.append(c); p.sortClips()
        if i == p.mainIndex && c.start > 0 && p.previousAdjacent(c.id) == nil { p.isMagnetic = false }
        try p.checkSequenceLinks()
        self = p
        return c.id
    }

    /// 選んだ複数レイヤーを同じ時間軸の子に移す。選択外の絵・音は残し、並びを変えない。
    @discardableResult
    mutating func makeCompound(_ ids:Set<UUID>, name:String) throws -> UUID {
        let keys = expandingGroups(ids)
        let selected = tracks.flatMap(\.clips).filter { keys.contains($0.id) }
        for t in tracks { for c in t.clips {
            for target in c.composite?.links ?? [] {
                if tracks.contains(where:{ $0.clips.contains(where:{ $0.layerKey == target && keys.contains($0.id) != keys.contains(c.id) }) }) {
                    throw StudioError("親子やマットでつないだレイヤーを一緒に選んでください。")
                }
            }
        } }
        let clean = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty, let start = selected.map(\.start).min(), let end = selected.map(\.end).max(),
              !tracks.contains(where:{ $0.isLocked && $0.clips.contains(where:{ keys.contains($0.id) }) }) else {
            throw StudioError("ロックのないクリップを選択し、名前を入力してください。")
        }
        var p = self; p.keepSequenceKey()
        var members = [Track](), video:[Int] = []
        for i in p.tracks.indices {
            var row = p.tracks[i]
            row.clips.removeAll { !keys.contains($0.id) }
            if row.clips.isEmpty { continue }
            if row.kind == .video {
                // The new container remains on the bottom picture lane. Its fader
                // will be applied during expansion, so do not apply it twice.
                if video.isEmpty { row.volume = 1; row.isMuted = false }
                video.append(i)
            }
            for k in row.clips.indices { row.clips[k].start -= start }
            members.append(row)
            p.tracks[i].clips.removeAll { keys.contains($0.id) }
        }
        if let bottom = video.first, let top = video.last {
            for i in bottom...top where p.tracks[i].clips.contains(where:{ $0.range.overlaps(start..<end) }) {
                throw StudioError("選択の間に未選択の映像があります。重なるクリップも選んでください。")
            }
        }
        if video.isEmpty { members.insert(Track(kind:.video,name:"メイン"),at:0) }
        if !members.contains(where:{ $0.kind == .audio }) { members.append(Track(kind:.audio,name:"音声 1")) }
        let sequence = FilmSequence(id:UUID(),name:clean,tracks:members,markers:markers.filter { (start..<end).contains($0.frame) }.map {
            Marker(frame:$0.frame-start,kind:$0.kind,name:$0.name)
        },isMagnetic:false)
        p.sequenceBank!.append(sequence)
        let container = Clip(content:.sequence(sequence.id),start:start,duration:end-start,name:clean)
        let i = video.first ?? p.addTrack(.video)
        p.tracks[i].clips.append(container); p.sortClips()
        try p.checkSequenceLinks()
        self = p; return container.id
    }
}

/// フレームごとに入れ子をほどかず、再生準備時に素材と音を親の時刻に置き直す。
/// 同じ子が何度も使われるので、配置ごとに安定した一時 ID を割り当てる。
private func instanceID(_ container:UUID,_ original:UUID) -> UUID {
    var a = Hasher()
    a.combine(container); a.combine(original)
    var b = a; b.combine(1)
    var parts = (UInt64(bitPattern:Int64(a.finalize())),UInt64(bitPattern:Int64(b.finalize())))
    return withUnsafeBytes(of:&parts) { UUID(uuid:$0.loadUnaligned(as:uuid_t.self)) }
}

public extension Project {
    var renderTimeline: Project {
        guard let book = sequenceBank, !book.isEmpty else { return self }
        var output = self
        output.sequenceBank = nil
        guard !activeSequence.links.isEmpty else { return output }
        let sections = Dictionary(book.map { ($0.id,$0) },uniquingKeysWith: { first,_ in first })
        var budget = 160_000
        func materialize(_ parent:Clip,volume:Double,muted:Bool,depth:Int,pictureBaked:Bool = false) {
            guard depth <= 12, parent.isEnabled,let ref = parent.sequenceID,let section = sections[ref],
                  parent.sourceStart >= 0, parent.sourceStart < 1e10, budget > 0 else { return }
            let start = frames(parent.sourceStart), end = start + parent.duration
            for track in section.tracks where !track.isHidden && !track.clips.isEmpty {
                budget -= track.clips.count+1
                if budget < 0 { return }
                var row = track; row.renderParent = parent.id; row.id = instanceID(parent.id,track.id)
                row.clips = []
                row.isHidden = pictureBaked || parent.renderedVideo != nil
                row.isMuted = row.isMuted || parent.audio.isMuted || muted
                row.volume *= parent.audio.volume * volume
                for item in track.clips where item.end > start && item.start < end {
                    var c = parent.composite?.overrides?.applying(to:item) ?? item
                    if item.start < start || item.end > end {
                        var cut = Project(name:"",settings:settings)
                        cut.tracks[0].clips = [c]
                        if item.end > end { cut.split(item.id,at:end) }
                        if item.start < start, let id = cut.split(item.id,at:start), let right = cut.clip(id) { c = right }
                        else { c = cut.tracks[0].clips[0] }
                    }
                    c.layerFamily = item.layerFamily
                    c.remapLayerKeys { instanceID(parent.id,$0) }
                    c.id = instanceID(parent.id,item.id)
                    c.start += parent.start-start
                    row.clips.append(c)
                }
                guard !row.clips.isEmpty else { continue }
                output.tracks.append(row)
                for child in row.clips where child.sequenceID != nil {
                    materialize(child,volume:row.volume,muted:row.isMuted,depth:depth+1,pictureBaked:row.isHidden)
                }
            }
        }
        for t in tracks where !t.isHidden {
            for c in t.clips where c.sequenceID != nil { materialize(c,volume:t.volume,muted:t.isMuted,depth:1) }
        }
        // Switch the temporary playback copy only. Hidden child picture rows still
        // supply their original audio channels, transitions, envelopes and roles.
        for i in output.tracks.indices {
            for j in output.tracks[i].clips.indices {
                if let id = output.tracks[i].clips[j].renderedVideo {
                    output.tracks[i].clips[j].content = .media(id)
                    output.tracks[i].clips[j].renderedVideo = nil
                }
            }
        }
        return output
    }

    /// 参照の現在の内容を独立したクリップとして展開する。
    @discardableResult mutating func unpackSequence(_ refID:UUID) throws -> Set<UUID> {
        guard let loc = locate(refID),let ref = clip(refID),ref.sequenceID != nil,!tracks[loc.track].isLocked else {
            throw StudioError("展開する複合クリップを 1 つ選んでください。")
        }
        var live = self
        if ref.renderedVideo != nil { try live.setRenderedPicture(refID,source:nil) }
        let rows = live.renderTimeline.tracks.filter { $0.renderParent == refID }
        guard !rows.isEmpty else { throw StudioError("展開できる中身がありません。") }
        var created = Set<UUID>(), keys = [UUID:UUID]()
        for row in rows { for c in row.clips { keys[c.layerKey] = UUID() } }
        tracks[loc.track].clips.remove(at:loc.clip)
        var insert = loc.track + 1
        for original in rows {
            var row = original; row.id = UUID(); row.renderParent = nil; row.isLocked = false
            var groups = [UUID:UUID]()
            for i in row.clips.indices {
                let original = row.clips[i].layerKey
                row.clips[i].remapLayerKeys { keys[$0] ?? $0 }
                row.clips[i].id = row.clips[i].layerFamily == nil ? (keys[original] ?? UUID()) : UUID()
                if let g = row.clips[i].groupID {
                    if groups[g] == nil { groups[g] = UUID() }
                    row.clips[i].groupID = groups[g]
                }
                created.insert(row.clips[i].id)
            }
            if row.kind == .video { tracks.insert(row,at:insert); insert += 1 }
            else { tracks.append(row) }
        }
        if loc.track == mainIndex { isMagnetic = false }
        return created
    }
}
