import Foundation

public enum TrimMethod:String,CaseIterable,Sendable {
    case roll = "ロール",rippleEnd = "後端リップル",rippleStart = "先頭リップル"
    case head = "先頭",tail = "後端",slip = "スリップ",slide = "スライド"
    public var ripple:Bool { self == .rippleEnd || self == .rippleStart }
    public var atEnd:Bool { self == .rippleEnd || self == .tail }
    public func boundary(_ c:Clip) -> Int { atEnd ? c.end:c.start }
    public var detail:String {
        switch self {
        case .roll:return "右のクリップを選びます。前後の合計尺を変えずに、境界を動かします。"
        case .rippleEnd:return "末尾を伸縮して後続も動かします。＋で長く、−で短くします。"
        case .rippleStart:return "先頭の使い始めを変更し、後続も動かします。＋で削り、−で戻します。"
        case .head:return "後続を動かさずに先頭を動かします。メインに空白ができたら磁石をオフにします。"
        case .tail:return "後続を動かさずに後端を動かします。メインに空白ができたら磁石をオフにします。"
        case .slip:return "置いた位置と長さを保ち、使用する素材の区間をずらします。"
        case .slide:return "クリップの内容と長さを保ち、前後の尺を調整して位置をずらします。"
        }
    }
}

public struct TrimBatch:Sendable,Equatable {
    public var ids:Set<UUID>
    public var method:TrimMethod
    public var frames:Int
    public var sync:Bool
    public init(_ ids:Set<UUID>,method:TrimMethod,frames:Int,sync:Bool = true) {
        self.ids = ids;self.method = method;self.frames = frames;self.sync = sync
    }
    /// The operation is transactional. A failed handle or locked track keeps
    /// every other track intact and reports the reason to the editor.
    public func applying(to project:Project) throws -> Project {
        guard !ids.isEmpty,frames >= -Int(Int32.max),frames <= Int(Int32.max) else { throw StudioError("編集点を 1 つ以上選んでください。") }
        guard frames != 0 else { return project }
        var p = project
        let points = try indexed(p)
        if method.ripple { try ripple(&p,points) }
        else { try adjust(&p,points) }
        guard p.duration <= Int(Int32.max) else { throw StudioError("変更後の長さが上限を超えます。") }
        return p
    }
    public func clamped(to original:Project) -> (project:Project,amount:Int) {
        if let p = try? applying(to:original) { return (p,frames) }
        var lo = 0,hi = min(Int(Int32.max),abs(frames.clamped(to:-Int(Int32.max)...Int(Int32.max))))-1
        var last = original
        while lo < hi {
            let n = lo+(hi-lo+1)/2
            var request = self;request.frames = frames < 0 ? -n:n
            if let p = try? request.applying(to:original) { lo = n;last = p } else { hi = n-1 }
        }
        return (last,frames < 0 ? -lo:lo)
    }
    private struct Point {
        var track:Int,index:Int,id:UUID
        var frame:Int
    }
    private func indexed(_ p:Project) throws -> [Point] {
        var result = [Point]()
        for (t,lane) in p.tracks.enumerated() {
            for (i,c) in lane.clips.enumerated() where ids.contains(c.id) {
                guard !lane.isLocked else { throw StudioError("「\(lane.name)」はロックされています。") }
                result.append(Point(track:t,index:i,id:c.id,frame:method.boundary(c)))
            }
        }
        guard result.count == ids.count else { throw StudioError("対象の編集点が見つかりません。選び直してください。") }
        return result
    }
    private struct Change {
        var first = 0,last = 0,shift = 0,source = 0
    }
    private func adjust(_ p:inout Project,_ points:[Point]) throws {
        var plan = [UUID:Change]()
        for point in points {
            let clips = p.tracks[point.track].clips,i = point.index,c = clips[i]
            switch method {
            case .roll,.slide:
                guard i > 0,clips[i-1].end == c.start else { throw StudioError("「\(c.name)」の直前に接するクリップがありません。") }
                plan[clips[i-1].id,default:Change()].last = frames
                if method == .slide {
                    guard i+1 < clips.count,clips[i+1].start == c.end else { throw StudioError("スライドには前後の両方に映像か音が必要です。") }
                    plan[clips[i+1].id,default:Change()].first = frames
                    plan[c.id,default:Change()].shift = frames
                } else { plan[c.id,default:Change()].first = frames }
            case .head:plan[c.id,default:Change()].first = frames
            case .tail:plan[c.id,default:Change()].last = frames
            case .slip:plan[c.id,default:Change()].source = frames
            default:break
            }
        }
        let sources = Bounds(p)
        for t in Set(points.map(\.track)) {
            var lastEnd = 0
            for i in p.tracks[t].clips.indices {
                var c = p.tracks[t].clips[i]
                if let op = plan[c.id] {
                    if op.shift != 0 && (op.first != 0 || op.last != 0) { throw StudioError("隣り合う 2 本を同時にスライドすることはできません。") }
                    c = try sources.apply(op,c)
                    p.tracks[t].clips[i] = c
                }
                guard c.start >= lastEnd else { throw StudioError("同じトラックで重なります。ロールかリップルを使ってください。") }
                if t == p.mainIndex,c.start > lastEnd,method == .head || method == .tail { p.isMagnetic = false }
                lastEnd = c.end
            }
        }
    }
    private func ripple(_ p:inout Project,_ points:[Point]) throws {
        let byTime = Dictionary(grouping:points,by:\.frame)
        let change = method == .rippleEnd ? frames:-frames
        let bounds = Bounds(p)
        // Work backwards so all edit positions remain in original coordinates.
        // Simultaneous edits on several lanes shift the downstream material once.
        for at in byTime.keys.sorted(by:>) {
            let group = byTime[at] ?? []
            let lanes = Dictionary(group.map { ($0.track,$0.id) },uniquingKeysWith:{ a,_ in a })
            guard lanes.count == group.count else { throw StudioError("同じトラックの同じ位置に複数の編集点があります。") }
            let f = method == .rippleEnd ? min(at,at+frames):at
            let g = f+max(0,-change)
            guard f >= 0 else { throw StudioError("先頭より前には動かせません。") }
            let all = sync && lanes.keys.contains(where:{ p.tracks[$0].sync != .fixed })
            var markerEdit = false
            for t in p.tracks.indices {
                let selected = lanes[t]
                guard selected != nil || all && p.tracks[t].sync != .fixed else { continue }
                if t == p.mainIndex { markerEdit = true }
                guard !p.tracks[t].isLocked else {
                    if p.tracks[t].clips.contains(where:{ $0.end > f }) { throw StudioError("「\(p.tracks[t].name)」のロックが同期を妨げています。固定にするかロックを外してください。") }
                    continue
                }
                if let id = selected {
                    guard let idx = p.tracks[t].clips.firstIndex(where:{ $0.id == id }) else { throw StudioError("同じ範囲を複数回削ることはできません。") }
                    let original = p.tracks[t].clips[idx]
                    guard at == method.boundary(original) else { throw StudioError("同期する位置が重なります。編集点を分けてください。") }
                    let op = method == .rippleEnd ? Change(last:frames) : Change(first:frames,shift:-frames)
                    p.tracks[t].clips[idx] = try bounds.apply(op,original)
                    for i in p.tracks[t].clips.indices where i > idx { p.tracks[t].clips[i].start += change }
                } else {
                    let edges = g == f ? [f]:[g,f]
                    for edge in edges {
                        if let c = p.tracks[t].clip(at:edge),c.start < edge { p.split(c.id,at:edge) }
                    }
                    if f < g {
                        let cut = f..<g
                        guard !p.tracks[t].clips.contains(where:{ ids.contains($0.id) && $0.range.overlaps(cut) })
                        else { throw StudioError("同期によって別の編集点が消えます。移動量を減らしてください。") }
                        p.tracks[t].clips.removeAll { $0.range.overlaps(cut) }
                    }
                    for i in p.tracks[t].clips.indices where p.tracks[t].clips[i].start >= g { p.tracks[t].clips[i].start += change }
                    if t == p.mainIndex && change > 0 { p.isMagnetic = false }
                }
            }
            if markerEdit {
                if f < g { p.markers.removeAll { (f..<g).contains($0.frame) } }
                for i in p.markers.indices where p.markers[i].frame >= g {
                    p.markers[i].frame += change
                    guard p.markers[i].frame <= Int(Int32.max) else { throw StudioError("マーカーの時刻が上限を超えます。") }
                }
            }
        }
    }
    private struct Bounds {
        let fps:FrameRate
        let media:[UUID:MediaItem]
        let nested:[UUID:Int]
        init(_ p:Project) {
            fps = p.fps
            media = Dictionary(p.media.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
            nested = Dictionary((p.sequenceBank ?? []).map { ($0.id,$0.duration) },uniquingKeysWith:{ a,_ in a })
        }
        func apply(_ change:Change,_ original:Clip) throws -> Clip {
            var c = original
            let first = change.first,last = c.duration+change.last
            c.start += first+change.shift
            guard last > first,c.start >= 0,c.start <= Int(Int32.max)-(last-first) else {
                throw StudioError("「\(c.name)」の長さが不足します。移動量を減らしてください。")
            }
            c.duration = last-first
            if change.source != 0 {
                guard c.mediaID.flatMap({ media[$0] }).map({ $0.kind != .photo }) == true || c.sequenceID != nil else {
                    throw StudioError("スリップには時間のある素材を選んでください。")
                }
                c.sourceStart += Double(change.source)/Double(fps)
            }
            if first != 0 || last != original.duration {
                let moved = c.isReversed ? -change.last:first
                c.sourceStart += Double(moved)*c.sourceRate/Double(fps)
                c.adjustAttachment(from:original,by:first)
                c.sliceTime(from:original,first:first,limit:last,fps:fps)
                if first != 0 {
                    if c.scene != nil || c.graphic != nil || c.composite != nil || c.gradeGraph != nil || c.title != nil {
                        c.designOffset = original.designTime(Double(first),fps:fps)
                    }
                    c.mapKeyframes { $0.map { point in var k = point;k.time -= first;return k } }
                }
                if let m = c.mediaID.flatMap({ media[$0] }),original.hasTimeCurve {
                    if first < 0 && -first > original.timeHandle(leading:true,mediaDuration:m.duration,fps:fps)
                        || change.last > 0 && change.last > original.timeHandle(leading:false,mediaDuration:m.duration,fps:fps) {
                        throw StudioError("「\(c.name)」の時間カーブを延長できません。")
                    }
                }
            }
            var limit:Double?
            if let m = c.mediaID.flatMap({ media[$0] }),m.kind != .photo { limit = m.duration }
            if let id = c.sequenceID,let count = nested[id] { limit = Double(count)/Double(fps) }
            if let limit {
                let before = max(limit,original.sourceStart+original.sourceLength(fps:fps))
                guard c.sourceStart >= -1e-6,c.sourceStart+c.sourceLength(fps:fps) <= before+1e-6 else {
                    throw StudioError("「\(c.name)」で使える素材の端に達しました。")
                }
            }
            c.sourceStart = max(0,c.sourceStart)
            return c
        }
    }
}
