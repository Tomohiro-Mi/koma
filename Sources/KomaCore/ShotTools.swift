import Foundation

/// Coordinates are unit rectangles in upright source space, measured from the top left.
/// Saving original timestamps keeps motion aligned through trims, changes of speed and reverse.
public struct TrackPoint: Codable, Hashable, Sendable, Identifiable {
    public var seconds: Double
    public var rect: UnitRect
    public var confidence: Double
    public var id: Double { seconds }
    public var x: Double { rect.x + rect.w * 0.5 }
    public var y: Double { rect.y + rect.h * 0.5 }
    public init(_ seconds: Double, rect: UnitRect, confidence: Double = 1) {
        self.seconds = seconds; self.rect = rect; self.confidence = confidence
    }
    public init(_ seconds: Double, x: Double, y: Double, confidence: Double = 1) {
        self.init(seconds,rect: UnitRect(x,y,0,0),confidence:confidence)
    }
}
public struct MotionTrail: Codable, Hashable, Sendable {
    public var points: [TrackPoint]
    public init(_ points: [TrackPoint]) {
        self.points = Dictionary(points.map { ($0.seconds,$0) },uniquingKeysWith:{ _,b in b }).values.sorted { $0.seconds < $1.seconds }
    }

    public func sample(at t: Double) -> TrackPoint? {
        guard let first = points.first, let last = points.last else { return nil }
        if t <= first.seconds { return first }
        if t >= last.seconds { return last }
        var l = 0, h = points.count - 1
        while l + 1 < h {
            let mid = (l + h) / 2
            if points[mid].seconds > t { h = mid } else { l = mid }
        }
        let a = points[l], b = points[h]
        let p = ((t - a.seconds) / max(1e-9, b.seconds - a.seconds)).clamped(to:0...1)
        func blend(_ x:Double,_ y:Double) -> Double { x + (y - x) * p }
        return TrackPoint(t,rect:UnitRect(blend(a.rect.x,b.rect.x),blend(a.rect.y,b.rect.y),blend(a.rect.w,b.rect.w),blend(a.rect.h,b.rect.h)),confidence:blend(a.confidence,b.confidence))
    }

    /// Filter tiny movements without anticipating a jump between two shots.
    public func smoothed(window: Double, threshold: Double = 0.44) -> MotionTrail {
        guard window > 0, points.count > 2 else { return self }
        let result = points.indices.map { i -> TrackPoint in
            var dx = 0.0, dy = 0.0, total = 0.0
            let here = points[i]
            for dir in [-1,1] {
                var j = dir == 1 ? i+1 : i
                while points.indices.contains(j) {
                    let other = points[j], dt = abs(other.seconds - here.seconds)
                    guard dt < window, hypot(other.x-here.x,other.y-here.y) < threshold else { break }
                    let k = (1 - dt / window) * max(0.05, other.confidence)
                    dx += other.x * k; dy += other.y * k; total += k
                    j += dir
                }
            }
            var p = here
            if total > 0 { p.rect.x += dx/total - here.x; p.rect.y += dy/total - here.y }
            return p
        }
        return MotionTrail(result)
    }
    var valid: Bool {
        points.count <= 600_000 && points.allSatisfy({ p in
            abs(p.seconds) <= Double(Int32.max) && (0...1).contains(p.confidence) && abs(p.rect.x) <= 16 && abs(p.rect.y) <= 16 && (0...32).contains(p.rect.w) && (0...32).contains(p.rect.h)
        }) && zip(points,points.dropFirst()).allSatisfy { $0.seconds < $1.seconds }
    }
}

public extension Clip {
    /// First displayed project frame crossing the indicated original timestamp.
    func timelinePosition(of seconds:Double, fps:FrameRate) -> Int {
        if timeMap != nil {
            let visits = SourceVisits(self,fps:fps)
            if abs(seconds-pictureTime(atLocal:0,fps:fps)) < 1e-7 { return start }
            return visits.crossings(seconds).first ?? (seconds <= sourceStart ? start:end)
        }
        var lo = 0, hi = duration
        while lo < hi {
            let mid = (lo+hi)/2, t = sourceTime(atLocal:Double(mid),fps:fps)
            if isReversed ? t > seconds + 1e-7 : t < seconds - 1e-7 { lo = mid+1 } else { hi = mid }
        }
        return start + lo
    }
    func framedFocus(local: Double, fps: FrameRate) -> CGPoint {
        guard let p = reframe?.sample(at:sourceTime(atLocal:local,fps:fps)) else { return CGPoint(x:focusX,y:focusY) }
        let x = ((flipH ? 1-p.x : p.x) - crop.left) / max(0.02, 1-crop.left-crop.right)
        let y = ((flipV ? 1-p.y : p.y) - crop.top) / max(0.02, 1-crop.top-crop.bottom)
        return CGPoint(x:x.clamped(to:0...1),y:y.clamped(to:0...1))
    }
}

public struct ShotBoundary: Equatable, Sendable, Identifiable {
    public var frame: Int
    public var score: Double
    public var id: Int { frame }
    public init(_ frame: Int, score: Double) { self.frame = frame; self.score = score }
}

public enum WallLayout: String, CaseIterable, Sendable {
    case horizontal = "左右", vertical = "上下", inset = "小窓", host = "メインと縦列", grid = "格子"
    public func cells(count: Int, gap: Double) -> [UnitRect] {
        guard (1...64).contains(count) else { return [] }
        let pad = gap.clamped(to:0...0.045)
        func grid(_ i:Int,_ cols:Int,_ rows:Int) -> UnitRect {
            let w = 1.0/Double(cols), h = 1.0/Double(rows)
            return UnitRect(Double(i%cols)*w,Double(i/cols)*h,w,h)
        }
        let cols = Int(ceil(sqrt(Double(count))))
        return (0..<count).map { i in
            let r: UnitRect
            switch self {
            case .horizontal: r = grid(i,count,1)
            case .vertical: r = grid(i,1,count)
            case .grid: r = grid(i,cols,(count+cols-1)/cols)
            case .host, .inset:
                let w = self == .host ? 0.34 : 0.30
                let h = 1.0 / Double(max(count-1,1))
                if i == 0 { r = self == .host ? UnitRect(0,0,1-w,1) : .full }
                else if self == .host { r = UnitRect(1-w, Double(i-1)*h,w,h) }
                else {
                    let sh = min(0.30,0.93*h)
                    r = UnitRect(0.965-w,0.965-sh*Double(i),w,sh)
                }
            }
            return r == .full ? r : r.inset(min(pad,r.w*0.3),min(pad,r.h*0.3))
        }
    }
}

public extension Project {
    /// Preserve the source edit. The new sequence can be opened on its own or used as one shot.
    @discardableResult mutating func buildLayout(_ ids:[UUID], layout:WallLayout, gap:Double, name:String, retainAudio:Bool) throws -> UUID {
        let clips = ids.compactMap { self.clip($0) }
        guard (2...25).contains(ids.count), Set(ids).count == ids.count, clips.count == ids.count,
              clips.allSatisfy({ c in mediaItem(for:c).map { $0.kind != .audio } == true }) else { throw StudioError("写真または動画を 2〜25 本選んでください。") }
        let key = try createSequence(name)
        let cells = layout.cells(count:clips.count,gap:gap)
        for (i, var c) in clips.enumerated() {
            c.start = 0; c.id = UUID(); c.cell = cells[i]; c.transition = nil; c.fit = .fill
            if i != 0 && !retainAudio { c.audio.isMuted = true }
            let t = i == 0 ? (mainIndex ?? addTrack(.video)) : addTrack(.video)
            tracks[t].clips = [c]
        }
        return key
    }
    @discardableResult mutating func applyShots(_ id:UUID, frames:[Int], splitCuts: Bool) throws -> [UUID] {
        guard let c = clip(id), let l = locate(id), mediaItem(for:c)?.kind == .video, !c.isFrozen else { throw StudioError("動画を選び直してください。") }
        let edges = Set(frames.filter { $0 > c.start && $0 < c.end }).sorted()
        guard !edges.isEmpty else { throw StudioError("対象の切れ目がありません。") }
        if splitCuts {
            guard !tracks[l.track].isLocked, !c.hasTimeCurve else { throw StudioError("トラックのロックを解除し、速度カーブを一定にしてください。マーカーだけならそのまま追加できます。") }
            var ids = [id], current = id
            for f in edges {
                guard let new = split(current,at:f) else { throw StudioError("クリップを分割できませんでした。") }
                current = new; ids.append(new)
            }
            return ids
        }
        var used = Set(markers.map(\.frame))
        for (i,f) in edges.enumerated() where used.insert(f).inserted {
            markers.append(Marker(frame:f,kind:.note,name:"カット \(i+2)"))
        }
        markers.sort { $0.frame < $1.frame }
        return [id]
    }
}
