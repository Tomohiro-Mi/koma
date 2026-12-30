import Foundation

/// Unspecified preserves the original timeline behavior. A pinned lane is
/// excluded from sync edits on other lanes. A locked lane can never be edited.
public enum TrackSync:String,Codable,CaseIterable,Sendable {
    case auto = "自動",follow = "同期",fixed = "時刻固定"
}
public enum StoryAttachment:Codable,Equatable,Sendable {
    case fixed
    case offset(Int)
}

public extension Track {
    var sync:TrackSync {
        get { syncMode ?? .auto }
        set { syncMode = newValue == .auto ? nil:newValue }
    }
}
public extension Clip {
    var connectionOffset:Int? {
        guard case .offset(let n) = attachment else { return nil }
        return n.clamped(to:0...max(0,duration-1))
    }
    func followsMain(on track:Track) -> Bool {
        guard !track.isLocked,track.sync != .fixed,attachment != .fixed else { return false }
        return track.sync == .follow || attachment != nil || track.kind == .video || audio.role != .music
    }
    mutating func adjustAttachment(from source:Clip,by delta:Int) {
        inheritSignal(source,offset:delta)
        if let f = source.connectionOffset {
            attachment = .offset((f-delta).clamped(to:0...max(0,duration-1)))
        }
    }
}

public extension Project {
    /// Attach a point inside a title, music clip or cutaway to the underlying
    /// story frame. This also works when the clip itself starts over another cut.
    mutating func connect(_ id:UUID,at frame:Int) throws {
        guard let t = locate(id)?.track,t != mainIndex,!tracks[t].isLocked,
              tracks[t].sync != .fixed,let c = clip(id),c.range.contains(frame),mainTrack?.clip(at:frame) != nil else {
            throw StudioError("主映像と重なる位置で、メイン以外の固定していないクリップを指定してください。")
        }
        update(id) { $0.attachment = .offset(frame-c.start) }
    }
    /// Resolve an anchor in the old story in logarithmic time. Precomputing
    /// the next surviving edit prevents quadratic walks on long deletions.
    internal mutating func followStory(_ before:[Clip],main m:Int,end cursor:Int) {
        let after = Dictionary(tracks[m].clips.map { ($0.id,$0.start) },uniquingKeysWith:{ a,_ in a })
        var next = [Int?](repeating:nil,count:before.count),nearest:Int?
        for k in before.indices.reversed() {
            next[k] = nearest
            if let a = after[before[k].id] { nearest = a }
        }
        func follow(_ frame:Int) -> Int? {
            var lo = 0,hi = before.count
            while lo < hi { let k = (lo+hi)/2;if before[k].start <= frame { lo = k+1 } else { hi = k } }
            let k = lo-1
            guard k >= 0,frame < before[k].end else { return nil }
            if let a = after[before[k].id] { return max(0,frame+a-before[k].start) }
            return next[k] ?? max(0,min(frame,cursor))
        }
        for t in tracks.indices where t != m && !tracks[t].isLocked && tracks[t].sync != .fixed {
            let track = tracks[t]
            for (k,c) in track.clips.enumerated() where c.followsMain(on:track) {
                let anchor = c.connectionOffset ?? 0
                if let f = follow(c.start+anchor) { tracks[t].clips[k].start = max(0,f-anchor) }
            }
        }
        for i in markers.indices where markers[i].kind != .beat {
            if let f = follow(markers[i].frame) { markers[i].frame = f }
        }
    }
}

