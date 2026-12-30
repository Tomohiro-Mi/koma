import Foundation

// MARK: - まとめて済ませる操作

public extension Project {
    /// 時間順に並んだ対象クリップ（未指定ならメイントラック全部）
    private func targets(_ ids: Set<UUID>) -> [Clip] {
        let main = mainTrack?.clips ?? []
        return ids.isEmpty ? main : main.filter { ids.contains($0.id) }
    }

    /// メイントラックの切れ目を拍に合わせる。いちばん近い拍へ寄せるだけなので順番は変わらない。
    mutating func snapCutsToBeats(_ beats: [Int], ids: Set<UUID> = []) {
        guard let m = mainIndex, beats.count > 1 else { return }
        let sorted = Array(Set(beats)).sorted()
        let chosen = Set(targets(ids).map(\.id))
        let fps = fps
        let media = Dictionary(media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        editingMain { p in
            var cursor = 0
            for i in p.tracks[m].clips.indices {
                var c = p.tracks[m].clips[i]
                let start = p.isMagnetic ? cursor : c.start
                if chosen.contains(c.id) {
                    let goal = start + c.duration
                    var limit = Int.max
                    if let id = c.mediaID, let item = media[id], item.kind == .video {
                        limit = start + Int(((item.duration - c.sourceStart) / c.speed * Double(fps)).rounded(.down))
                    }
                    let options = sorted.filter { $0 > start + 2 && $0 <= limit }
                    if let end = options.min(by: { abs($0 - goal) < abs($1 - goal) }) { c.duration = end - start }
                }
                c.start = start
                cursor = start + c.duration
                p.tracks[m].clips[i] = c
            }
        }
    }

    /// 切れ目すべてに切り替えを入れる。複数渡すと順に使う。
    mutating func applyTransitions(_ types: [String], seconds: Double? = nil, ids: Set<UUID> = []) {
        guard !types.isEmpty else { return }
        for (i, clip) in targets(ids).enumerated() {
            guard let prev = previousAdjacent(clip.id) else { continue }
            let type = types[i % types.count]
            let want = frames(seconds ?? Catalog.transition(type)?.value ?? 0.5)
            let limit = min(prev.duration, clip.duration) / 2
            update(clip.id) { $0.transition = TransitionSpec(type: type, duration: max(2, min(want, limit))) }
        }
    }

    mutating func removeTransitions(ids: Set<UUID> = []) { for c in targets(ids) { update(c.id) { $0.transition = nil } } }

    mutating func applyFilter(_ id: String?, ids: Set<UUID> = []) {
        for c in targets(ids) where c.mediaID != nil || c.isPlaceholder { update(c.id) { $0.filterID = id; $0.filterAmount = 1 } }
    }

    /// フィルムを写真・動画・空き枠すべてにかける（nil で外す）
    mutating func applyFilm(_ film: FilmLook?, ids: Set<UUID> = []) {
        for c in targets(ids) where c.mediaID != nil || c.isPlaceholder { update(c.id) { $0.film = film } }
    }

    /// 写真に寄り引きの動きを順番につける
    mutating func applyMotion(ids: Set<UUID> = []) {
        let list: [MotionPreset] = [.zoomIn, .panRight, .zoomOut, .panLeft, .diagonal, .panUp]
        let photos = targets(ids).filter { mediaItem(for: $0)?.kind == .photo }
        for (i, c) in photos.enumerated() { update(c.id) { $0.motion = list[i % list.count] } }
    }

    mutating func setPhotoDuration(seconds: Double, ids: Set<UUID> = []) {
        let photos = Set(targets(ids).filter { mediaItem(for: $0)?.kind == .photo || $0.isPlaceholder }.map(\.id))
        let length = max(1, frames(seconds))
        editingMain { p in p.update(photos) { $0.duration = length } }
    }

    /// メイントラックを撮影日順に並べ替える。素材でないクリップは元の位置に残す。
    mutating func sortMainByDate() {
        guard let m = mainIndex else { return }
        let dates = Dictionary(media.map { ($0.id, $0.createdAt ?? .distantFuture) }, uniquingKeysWith: { a, _ in a })
        editingMain { p in
            var list = p.tracks[m].clips
            let slots = list.indices.filter { list[$0].mediaID != nil }
            let ordered = slots.map { list[$0] }.sorted { (dates[$0.mediaID!] ?? .distantFuture) < (dates[$1.mediaID!] ?? .distantFuture) }
            for (slot, clip) in zip(slots, ordered) { list[slot] = clip }
            var cursor = 0
            for i in list.indices { list[i].start = cursor; list[i].transition = i == 0 ? nil : list[i].transition; cursor += list[i].duration }
            p.tracks[m].clips = list
        }
    }

    /// 撮影日を小さく焼き込む。同じ日が続くところは最初だけ。
    mutating func addDateCaptions(preset: String, ids: Set<UUID> = []) {
        let calendar = Calendar(identifier: .gregorian)
        var last: DateComponents?
        for c in targets(ids) {
            guard let item = mediaItem(for: c), let d = item.createdAt else { continue }
            let day = calendar.dateComponents([.year, .month, .day], from: d)
            guard day != last else { continue }
            last = day
            let text = switch preset {
            case "dateStampTitle": String(format: "'%02d %d %d", day.year! % 100, day.month!, day.day!)
            case "dateMinimal": String(format: "%d.%02d.%02d", day.year!, day.month!, day.day!)
            default: "\(day.month!)月\(day.day!)日"
            }
            let title = Clip(content: .title(TitlePresets.spec(preset, [text])), start: c.start, duration: min(c.duration, fps * 4), name: text)
            place(title, onTrack: nil)
        }
    }

    /// 月が変わるところに題字を重ねる
    mutating func addMonthTitles(preset: String) {
        let calendar = Calendar(identifier: .gregorian)
        let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        let kanji = ["一月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "十一月", "十二月"]
        var last: Int?
        for c in targets([]) {
            guard let item = mediaItem(for: c), let d = item.createdAt else { continue }
            let m = calendar.component(.month, from: d)
            guard m != last else { continue }
            last = m
            let texts: [String] = switch preset {
            case "monthBig": ["\(m)", names[m - 1]]
            case "monthCorner": ["\(m)", "\(names[m - 1].uppercased()) \(calendar.component(.year, from: d))"]
            case "monthVertical": [kanji[m - 1]]
            case "monthStamp": ["\(m)月", String(names[m - 1].prefix(3)).uppercased()]
            case "monthTape": ["\(m)月のこと"]
            default: ["\(m)月", names[m - 1].uppercased()]
            }
            let length = min(max(c.duration, fps.base), Int(2.8 * Double(fps)))
            place(Clip(content: .title(TitlePresets.spec(preset, texts)), start: c.start, duration: length, name: "\(m)月"), onTrack: nil)
            markers.append(Marker(frame: c.start, kind: .chapter, name: "\(m)月"))
        }
        markers.sort { $0.frame < $1.frame }
    }

    /// BGM の長さを映像に合わせ、最後をなめらかに消す
    mutating func fitMusicToVideo() {
        let end = videoTracks.flatMap(\.clips).map(\.end).max() ?? 0
        guard end > 0 else { return }
        let fade = fps * 3
        for c in audioTracks.flatMap(\.clips) where c.audio.role == .music {
            if c.start >= end { delete([c.id]); continue }
            trim(c.id, edge: .trailing, to: end)
            update(c.id) { $0.audio.fadeOut = min($0.duration / 2, fade) }
        }
    }

    /// 字幕をまとめて置く
    mutating func addSubtitles(_ cues: [SubtitleCue], preset: String, offset: Int = 0, language: String? = nil) {
        let t = addTrack(.video, name: language.map { "字幕・" + $0 } ?? "字幕")
        tracks[t].captionLanguage = language ?? "und"
        for cue in cues {
            guard cue.start.isFinite, cue.end.isFinite, cue.start >= 0, cue.end > cue.start, cue.end <= 2_000_000 else { continue }
            let s = frames(cue.start) + offset
            var clip = Clip(content: .title(TitlePresets.spec(preset, [cue.text])), start: max(0, s), duration: max(1,frames(cue.end)-frames(cue.start)), name: cue.text)
            clip.speaker = cue.speaker
            tracks[t].clips.append(clip)
        }
        relocateOverlaps()
    }

    /// 字幕トラックを SRT 用に取り出す
    func subtitleCues(presetIDs: Set<String> = ["caption", "captionPlate", "karaoke", "shortsBold", "telopWhisper"]) -> [SubtitleCue] {
        videoTracks.filter { !$0.isHidden }.flatMap(\.clips).filter { $0.isEnabled && ($0.title.map { presetIDs.contains($0.presetID) } ?? false) }.sorted { $0.start < $1.start }
            .map { SubtitleCue(start: seconds($0.start), end: seconds($0.end), text: $0.title?.texts.joined(separator: "\n") ?? "") }
    }

    /// 音声クリップの拍をマーカーにする
    mutating func setBeatMarkers(from clipID: UUID, every: Int = 1) {
        guard let c = clip(clipID), let map = mediaItem(for: c)?.beatMap else { return }
        markers.removeAll { $0.kind == .beat }
        var frames = Set<Int>()
        for (i, time) in SourceVisits(c,fps:fps).beats(map,every:every) {
            let f = Int(time.rounded())
            if f < c.end,frames.insert(f).inserted { markers.append(Marker(frame:f,kind:.beat,name:(i-map.downbeatOffset)%4 == 0 ? "1":"")) }
        }
        markers.sort { $0.frame < $1.frame }
    }

    var beatFrames: [Int] { markers.filter { $0.kind == .beat }.map(\.frame) }
}
