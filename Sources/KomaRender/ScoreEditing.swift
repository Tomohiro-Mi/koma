import Foundation
import KomaCore

public extension BuiltInAudio {
    static func score(_ value:MidiScore) throws -> MediaItem {
        try value.validate()
        guard !value.audible.isEmpty,value.duration > 0,value.duration <= 10800 else { throw StudioError("音符のあるパートを選んでください。1 回に配置できる長さは 3 時間です。") }
        let encoder = JSONEncoder();encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        let data = try encoder.encode(value)
        guard data.count <= 24*1024*1024 else { throw StudioError("演奏データが大きすぎます。パートを分けてください。") }
        let encoded = data.base64EncodedString().replacingOccurrences(of:"/",with:"_")
        var item = MediaItem(kind:.audio,path:scheme+"score/"+encoded,name:value.name,duration:value.duration,hasAudio:true)
        let clock = value.clock
        let marks = stride(from:0,to:value.extent,by:value.division).prefix(120000).map { clock.time($0) }
        item.beatMap = BeatMap(bpm:value.tempos.first?.bpm ?? 120,beats:marks)
        return item
    }
    static func isScore(_ path:String) -> Bool { path.hasPrefix(scheme+"score/") }
    static func score(in path:String) -> MidiScore? {
        let prefix = scheme+"score/"
        guard isScore(path),path.utf8.count <= 34*1024*1024,
              let data = Data(base64Encoded:String(path.dropFirst(prefix.count)).replacingOccurrences(of:"_",with:"/")),
              let v = try? JSONDecoder().decode(MidiScore.self,from:data),
              (try? v.validate()) != nil else { return nil }
        return v
    }
    internal static func scoreFile(_ path:String) throws -> URL {
        let key = CacheFolder.key(path)
        let target = CacheFolder.folder("midi-v1").appendingPathComponent(key+".m4a")
        return try locks.with(key) {
            let fm = FileManager.default
            if fm.fileExists(atPath:target.path) { return target }
            guard let score = score(in:path) else { throw StudioError("演奏データを開けません。") }
            let tmp = target.deletingLastPathComponent().appendingPathComponent("\(UUID()).m4a")
            defer { try? fm.removeItem(at:tmp) }
            try score.writeSound(to:tmp)
            try fm.moveItem(at:tmp,to:target)
            return target
        }
    }
}

public extension Project {
    /// 1 クリップだけを差し替える。ノートは .koma 内に残し、キャッシュを捨てても再編集できる。
    @discardableResult mutating func installScore(_ value:MidiScore,at frame:Int,replacing id:UUID? = nil,
                                                 markers:Bool = false) throws -> UUID {
        let made = try BuiltInAudio.score(value)
        let item = media.first { $0.path == made.path } ?? made
        let clipID:UUID
        if let id {
            guard let pos = locate(id),let old = clip(id),let original = mediaItem(for:old),BuiltInAudio.isScore(original.path) else {
                throw StudioError("選択した MIDI クリップを確認してください。")
            }
            guard !tracks[pos.track].isLocked else { throw StudioError("トラックがロックされています。") }
            var c = old
            let trimmed = c.sourceStart > 0.0001 || abs(c.sourceLength(fps:fps)-original.duration) > 0.55*c.speed/Double(fps)
            if trimmed {
                guard c.sourceStart+c.sourceLength(fps:fps) <= item.duration+0.55*c.speed/Double(fps) else {
                    throw StudioError("トリムしたクリップより演奏が短いため、新規クリップとして置いてください。")
                }
            } else {
                c.duration = max(1,frames(item.duration/max(0.05,c.speed)))
                guard tracks[pos.track].isFree(c.range,ignoring:[id]) else { throw StudioError("後ろの音と重なります。空きを作るか、新規クリップにしてください。") }
            }
            c.content = .media(item.id);c.name = item.name
            tracks[pos.track].clips[pos.clip] = c
            clipID = c.id
            if original.id != item.id {
                let all = [tracks]+(sequenceBank ?? []).map(\.tracks)
                let used = all.contains { rows in
                    rows.contains { row in row.clips.contains { other in
                        other.mediaID == original.id || other.takes?.contains { $0.media == original.id } == true
                    } }
                }
                if !used { media.removeAll { $0.id == original.id } }
            }
        } else {
            if media(item.id) == nil { media.append(item) }
            var c = Clip(content:.media(item.id),start:max(0,frame),duration:max(1,frames(item.duration)),name:item.name)
            c.audio.role = .music
            let target = tracks.indices.first { tracks[$0].kind == .audio && !tracks[$0].isMuted && !tracks[$0].isLocked && tracks[$0].isFree(c.range) } ?? addTrack(.audio)
            clipID = place(c,onTrack:target)
        }
        if media(item.id) == nil { media.append(item) }
        if markers,let c = clip(clipID) {
            setBeatMarkers(from:clipID)
            let clock = value.clock
            for m in value.markers {
                let local = frames((clock.time(m.tick)-c.sourceStart)/max(0.05,c.speed))
                if (0..<c.duration).contains(local) { self.markers.append(Marker(frame:c.start+local,name:m.name)) }
            }
            self.markers.sort { $0.frame < $1.frame }
        }
        return clipID
    }
}

