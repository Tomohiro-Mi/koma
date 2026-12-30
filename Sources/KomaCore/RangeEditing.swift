import Foundation

/// 画面の Out は最後に残すコマ。内部はすべて上端を含まない範囲で統一する。
public struct CutSelection: Equatable, Sendable {
    public private(set) var start: Int?
    public private(set) var last: Int?
    public init() {}
    public mutating func markIn(_ frame: Int) {
        start = max(0, frame)
        if let last, last < frame { self.last = nil }
    }
    public mutating func markOut(_ frame: Int) {
        last = max(0, frame)
        if let start, frame < start { self.start = nil }
    }
    public mutating func set(_ range: Range<Int>) {
        self = Self()
        if !range.isEmpty { markIn(range.lowerBound); markOut(range.upperBound - 1) }
    }
    public func range(duration: Int) -> Range<Int>? {
        guard start != nil || last != nil, duration > 0 else { return nil }
        let a = min(start ?? 0, duration), b = min(last ?? (duration - 1), duration - 1) + 1
        return b > a ? a..<b : nil
    }
}

public extension Clip {
    var isCaption: Bool {
        guard let title else { return false }
        return ["caption", "captionPlate", "karaoke", "shortsBold", "telopWhisper"].contains(title.presetID)
    }
}

public extension Project {
    /// ロックされた区間を動かして音ずれを起こす代わりに、操作前に対象を知らせる。
    func locksBlocking(_ range: Range<Int>, ripple: Bool) -> [String] {
        tracks.filter { t in
            t.isLocked && (!ripple || t.sync != .fixed || t.id == mainTrack?.id) && t.clips.contains { ripple ? $0.end > range.lowerBound : $0.range.overlaps(range) }
        }.map(\.name)
    }

    /// リフトは空白を残し、抽出はすべてのトラックとマーカーを同じ量だけ詰める。
    @discardableResult
    mutating func removeTime(_ selection: Range<Int>, ripple: Bool) -> Bool {
        let r = selection.clamped(to: 0..<duration)
        guard !r.isEmpty, locksBlocking(r, ripple: ripple).isEmpty else { return false }
        var changed = false
        for t in tracks.indices where !tracks[t].isLocked && (!ripple || tracks[t].sync != .fixed || t == mainIndex) {
            for edge in [r.upperBound, r.lowerBound] {
                if let c = tracks[t].clip(at: edge), c.start < edge { split(c.id, at: edge) }
            }
            let count = tracks[t].clips.count
            tracks[t].clips.removeAll { $0.range.overlaps(r) }
            if count != tracks[t].clips.count { changed = true }
            if ripple {
                for i in tracks[t].clips.indices where tracks[t].clips[i].start >= r.upperBound {
                    tracks[t].clips[i].start -= r.count
                    changed = true
                }
            }
        }
        let count = markers.count
        markers.removeAll { r.contains($0.frame) }
        if count != markers.count { changed = true }
        if ripple {
            for i in markers.indices where markers[i].frame >= r.upperBound {
                markers[i].frame -= r.count
                changed = true
            }
        } else if changed { isMagnetic = false }
        return changed
    }

    /// 右側のクリップを指定して、前後合計の長さを保ったまま切り替わる時刻だけを変える。
    @discardableResult
    mutating func roll(_ rightID: UUID, by delta: Int) -> Int {
        guard let l = locate(rightID), !tracks[l.track].isLocked,
              let left = previousAdjacent(rightID), let right = clip(rightID) else { return 0 }
        var amount = delta.clamped(to: (1 - left.duration)...(right.duration - 1))
        let fps = fps
        func room(_ c: Clip, fromStart: Bool) -> Int {
            guard let m = mediaItem(for: c), m.kind != .photo, !c.isFrozen, c.speed > 0 else { return Int.max / 4 }
            if c.hasTimeCurve { return c.timeHandle(leading:fromStart,mediaDuration:m.duration,fps:fps) }
            let seconds = fromStart != c.isReversed ? c.sourceStart : m.duration - c.sourceStart - c.sourceLength(fps: fps)
            return Int(max(0, seconds * Double(fps) / c.speed + 1e-6))
        }
        amount = amount.clamped(to: -room(right, fromStart: true)...room(left, fromStart: false))
        guard amount != 0 else { return 0 }
        var a = left, b = right
        a.duration += amount
        if a.isReversed { a.sourceStart = max(0, a.sourceStart - seconds(amount) * a.sourceRate) }
        b.start += amount; b.duration -= amount
        if !b.isReversed { b.sourceStart = max(0, b.sourceStart + seconds(amount) * b.sourceRate) }
        if b.scene != nil || b.title?.elements.contains(where:{ $0.letterEffects != nil }) == true || b.graphic != nil || b.composite != nil || b.gradeGraph != nil { b.designOffset = b.designTime(Double(amount), fps: fps) }
        b.mapKeyframes { keys in keys.map { var key = $0; key.time -= amount; return key } }
        a.adjustAttachment(from:left,by:0);b.adjustAttachment(from:right,by:amount)
        a.sliceTime(from:left,first:0,limit:a.duration,fps:fps)
        b.sliceTime(from:right,first:amount,limit:right.duration,fps:fps)
        tracks[l.track].clips[l.clip - 1] = a
        tracks[l.track].clips[l.clip] = b
        return amount
    }
}
