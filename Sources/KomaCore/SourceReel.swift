import Foundation

/// A virtual reel of the original files or their logged ranges. Source frames
/// are addressed in the program time base, with media In retained in seconds.
public struct SourceReel:Sendable {
    public struct Slice:Identifiable,Hashable,Sendable,Codable {
        public var id = UUID()
        public var media:UUID
        public var name:String
        public var first:Double
        public var start:Int
        public var frames:Int
        public var end:Int { start+frames }
        public var range:Range<Int> { start..<end }
        public init(media:UUID,name:String,first:Double,start:Int,frames:Int) {
            self.media = media;self.name = name;self.first = first;self.start = start;self.frames = frames
        }
    }
    public enum Scope:String,CaseIterable,Sendable {
        case all = "全体",inOut = "下見の範囲",logged = "記録区間",picks = "採用",favorites = "お気に入り"
    }
    public var slices:[Slice]
    public var fps:FrameRate
    public var duration:Int { slices.last?.end ?? 0 }
    public init(_ media:[MediaItem],fps:FrameRate,scope:Scope = .all,photoSeconds:Int = 3) throws {
        guard (1...1000).contains(fps),(1...3600).contains(photoSeconds) else { throw StudioError("素材の再生レートを確認してください。") }
        var cursor = 0,segments = [Slice]()
        for m in media {
            if scope == .picks && m.log?.status != .pick || scope == .favorites && !m.isFavorite { continue }
            if scope == .inOut && !m.hasUseRange { continue }
            func append(_ name:String,_ from:Double,_ to:Double) throws {
                guard from.isFinite,to.isFinite,from >= 0,to > from else { return }
                let count = max(1,floor((to-from)*Double(fps)+0.00001))
                guard count <= Double(Int32.max)-Double(cursor),segments.count < 160000 else { throw StudioError("素材が多すぎます。ビンか検索で絞り込んでください。") }
                segments.append(Slice(media:m.id,name:name,first:from,start:cursor,frames:Int(count)))
                cursor += Int(count)
            }
            if scope == .logged {
                for log in (m.log?.ranges ?? []).sorted(by:{ $0.start < $1.start }) {
                    try append(log.name.isEmpty ? m.name:log.name,max(0,log.start),min(m.duration,log.end))
                }
            } else if m.kind == .photo { try append(m.name,0,Double(photoSeconds)) }
            else if scope == .all { try append(m.name,0,m.duration) }
            else { try append(m.name,m.useRange.lowerBound,m.useRange.upperBound) }
        }
        slices = segments;self.fps = fps
    }
    public func index(at frame:Int) -> Int? {
        guard frame >= 0,frame < duration else { return nil }
        var a = 0,b = slices.count
        while a < b { let m = (a+b)/2;if slices[m].end <= frame { a = m+1 } else { b = m } }
        return a < slices.count ? a:nil
    }
    public func selects(_ r:Range<Int>) -> [Slice] {
        let r = r.clamped(to:0..<duration)
        guard !r.isEmpty,let i = index(at:r.lowerBound),let j = index(at:r.upperBound-1) else { return [] }
        return slices[i...j].map { s in
            let used = s.range.clamped(to:r)
            return Slice(media:s.media,name:s.name,first:s.first+Double(used.lowerBound-s.start)/Double(fps),
                         start:used.lowerBound-r.lowerBound,frames:used.count)
        }
    }
    public func timeline(_ p:Project) -> Project {
        var q = Project(name:"下見",settings:p.settings)
        q.previewOptions = p.previewOptions;q.settings.fps = fps
        let ids = Set(slices.map(\.media))
        q.media = p.media.filter { ids.contains($0.id) }
        let items = Dictionary(q.media.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        for s in slices {
            guard let m = items[s.media] else { continue }
            let i = m.kind == .audio ? 2:0
            var c = Clip(content:.media(s.media),start:s.start,duration:s.frames,name:s.name)
            c.sourceStart = m.kind == .photo ? 0:s.first
            q.tracks[i].clips.append(c)
        }
        q.isMagnetic = q.tracks[2].clips.isEmpty
        return q
    }
}

public struct SourcePatch:Sendable,Equatable {
    /// With no separate audio destination, choose whether to carry the
    /// camera sound inside the picture clip. Audio-only files need an A lane.
    public var video:UUID?
    public var audio:UUID?
    public var sound:Bool
    public var link:Bool
    public var sync:Bool
    public var stream:Int
    public init(video:UUID?,audio:UUID? = nil,sound:Bool = true,link:Bool = true,sync:Bool = true,stream:Int = 0) {
        self.video = video;self.audio = audio;self.sound = sound;self.link = link;self.sync = sync;self.stream = stream
    }
    public func edit(_ parts:[SourceReel.Slice],at frame:Int,in original:Project,mode:SourceEdit,fit:Range<Int>? = nil) throws -> (project:Project,ids:Set<UUID>,range:Range<Int>) {
        guard !parts.isEmpty,parts.count <= 160000,(0...4095).contains(stream),
              parts.allSatisfy({ (1...Int(Int32.max)).contains($0.frames) && $0.first >= 0 && $0.first <= Double(Int32.max) })
        else { throw StudioError("下見から追加する範囲を指定してください。") }
        var p = original
        let a = mode == .fit ? (fit?.lowerBound ?? -1):frame
        let count = parts.reduce(0) { $0+$1.frames }
        if mode == .fit && (a < 0 || (fit?.upperBound ?? 0) > Int(Int32.max)) {
            throw StudioError("フィットする区間を指定してください。")
        }
        guard (1...1000).contains(p.fps) else { throw StudioError("作品の fps を確認してください。") }
        let length = mode == .fit ? (fit?.count ?? 0):count
        guard a >= 0,length >= parts.count,a <= Int(Int32.max)-length,count <= Int(Int32.max) else {
            throw StudioError("書き込む時間またはフィット先の長さを確認してください。")
        }
        let destination = a..<(a+length)
        let v = video.flatMap(p.trackIndex),s = sound ? audio.flatMap(p.trackIndex):nil
        let lanes = [v,s].compactMap { $0 }
        guard !lanes.isEmpty,v.map({ p.tracks[$0].kind == .video }) != false,s.map({ p.tracks[$0].kind == .audio }) != false,
              lanes.allSatisfy({ !p.tracks[$0].isLocked && !p.tracks[$0].isHidden }),
              (v != nil || video == nil),(s != nil || !sound || audio == nil) else {
            throw StudioError("書き込み先のトラックを選び、種類とロック・表示状態を確認してください。")
        }
        let media = Dictionary(p.media.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        var list = [(Int,Clip)](),touched = Set<Int>()
        var cursor = 0,last = a
        for (i,part) in parts.enumerated() {
            guard let item = media[part.media] else { throw StudioError("素材がなくなりました。下見を開き直してください。") }
            cursor += part.frames
            let expected = a+Int((Double(cursor)/Double(count)*Double(length)).rounded())
            let stop = max(last+1,min(destination.upperBound-(parts.count-1-i),expected))
            var clip = Clip(content:.media(item.id),start:last,duration:stop-last,name:part.name)
            let lengthSeconds = Double(part.frames)/Double(p.fps)
            if item.kind != .photo {
                guard part.first < item.duration,part.first+lengthSeconds <= item.duration+1/Double(p.fps)+1e-6 else {
                    throw StudioError("「\(item.name)」の使う範囲が素材の長さを超えます。")
                }
                clip.sourceStart = part.first
                clip.speed = Double(part.frames)/Double(stop-last)
                guard (0.05...20).contains(clip.speed) else { throw StudioError("フィットは各カットが 0.05〜20 倍になる区間で指定してください。") }
            }
            let picture = v != nil && item.kind != .audio
            let audio = sound && (item.hasAudio || item.kind == .audio)
            guard picture || (audio && s != nil) else {
                throw StudioError("「\(item.name)」の出力先がありません。音声だけの素材は別の音声トラックを選んでください。")
            }
            let pair = picture && audio && s != nil && link ? UUID():nil
            if picture,let v {
                var copy = clip
                copy.audio.isMuted = !audio || s != nil
                if stream != 0 { copy.audio.patch.stream = stream }
                copy.groupID = pair
                list.append((v,copy));touched.insert(v)
            }
            if audio,let s {
                var copy = clip
                copy.id = UUID();copy.groupID = pair
                if stream != 0 { copy.audio.patch.stream = stream }
                list.append((s,copy));touched.insert(s)
            }
            last = stop
        }
        if mode == .insert {
            guard p.duration <= Int(Int32.max)-length else { throw StudioError("挿入後の長さが上限を超えます。") }
            for t in p.tracks.indices where touched.contains(t) || (sync && p.tracks[t].sync != .fixed) {
                if p.tracks[t].isLocked && p.tracks[t].clips.contains(where:{ $0.end > a }) {
                    throw StudioError("同期する「\(p.tracks[t].name)」がロックされています。")
                }
                if let c = p.tracks[t].clip(at:a),c.start < a { p.split(c.id,at:a) }
                for i in p.tracks[t].clips.indices where p.tracks[t].clips[i].start >= a { p.tracks[t].clips[i].start += length }
            }
            if sync || p.mainIndex.map(touched.contains) == true {
                for i in p.markers.indices where p.markers[i].frame >= a {
                    guard p.markers[i].frame <= Int(Int32.max)-length else { throw StudioError("マーカーが上限を超えます。") }
                    p.markers[i].frame += length
                }
            }
        } else {
            // Only overwrite where the corresponding source lane has material.
            // A silent still, for example, must not punch a hole in a music bed.
            for t in touched {
                let ranges = Dialogue.coalesced(list.filter { $0.0 == t }.map { $0.1.range })
                var kept = [Clip](), k = 0
                for item in p.tracks[t].clips {
                    var rest = item
                    while k < ranges.count,ranges[k].upperBound <= rest.start { k += 1 }
                    while k < ranges.count,ranges[k].lowerBound < rest.end {
                        let r = ranges[k]
                        if rest.start < r.lowerBound {
                            let (head,tail) = Project.splitPair(rest,at:r.lowerBound,fps:p.fps)
                            kept.append(head);rest = tail
                        }
                        if r.upperBound >= rest.end { break }
                        rest = Project.splitPair(rest,at:r.upperBound,fps:p.fps).1
                        k += 1
                    }
                    if k == ranges.count || rest.end <= ranges[k].lowerBound { kept.append(rest) }
                }
                p.tracks[t].clips = kept
            }
        }
        for (t,c) in list { p.tracks[t].clips.append(c) }
        p.sortClips()
        if let m = p.mainTrack,m.clips.first?.start != 0 || zip(m.clips,m.clips.dropFirst()).contains(where:{ $0.end != $1.start }) {
            p.isMagnetic = false
        }
        return (p,Set(list.map { $0.1.id }),destination)
    }
}

public extension Project {
    mutating func logSelects(_ slices:[SourceReel.Slice],name:String) throws {
        var items = media
        let slots = Dictionary(items.indices.map { (items[$0].id,$0) },uniquingKeysWith:{ a,_ in a })
        var n = 0
        for s in slices {
            guard let i = slots[s.media],items[i].kind != .photo,s.frames > 0,s.first.isFinite else { continue }
            let end = min(items[i].duration,s.first+seconds(s.frames))
            guard s.first >= 0,end > s.first else { continue }
            n += 1
            var log = items[i].log ?? MediaLog()
            let title = name.isEmpty ? s.name:name+(slices.count == 1 ? "":" \(n)")
            log.ranges.append(LoggedRange(title,start:s.first,end:end))
            items[i].log = log
            guard items[i].validLog else { throw StudioError("素材台帳の区間数や名称の上限を確認してください。") }
        }
        guard n > 0 else { throw StudioError("台帳に記録する動画か音声の範囲を指定してください。") }
        media = items
    }
}
