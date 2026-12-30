import Foundation

/// Frame coordinates start at top-left. No face embeddings or names from the
/// source are inferred. A track is a series of nearby rectangles in one shot.
public struct Portrait:Codable,Hashable,Sendable {
    public struct Eye:Codable,Hashable,Sendable {
        public var x,y,dx,dy:Double
        /// Vertical lid opening and pupil offsets, in units of one eye width.
        public var opening,u,v:Double
        public init(x:Double,y:Double,dx:Double,dy:Double,opening:Double,u:Double,v:Double) {
            self.x = x;self.y = y;self.dx = dx;self.dy = dy;self.opening = opening;self.u = u;self.v = v
        }
        func tween(_ other:Self,_ p:Double) -> Self {
            var a = self
            for k:WritableKeyPath<Self,Double> in [\.x,\.y,\.dx,\.dy,\.opening,\.u,\.v] {
                a[keyPath:k] += p*(other[keyPath:k]-a[keyPath:k])
            }
            return a
        }
        var valid:Bool { [x,y,dx,dy].allSatisfy { abs($0) < 5 } && (0...2).contains(opening) && abs(u) < 1 && abs(v) < 1 }
    }
    public struct Detection:Codable,Hashable,Sendable {
        public var seconds:Double
        public var rect:UnitRect
        public var left:Eye?,right:Eye?
        public var quality:Double
        public var adjusted = false
        public init(seconds:Double,rect:UnitRect,left:Eye? = nil,right:Eye? = nil,quality:Double = 0) {
            self.seconds = seconds;self.rect = rect;self.left = left;self.right = right;self.quality = quality
        }
        public var correctable:Bool {
            guard let l = left,let r = right,quality > 0.1 else { return false }
            return min(l.opening,r.opening) >= 0.115 && max(abs(l.u),abs(r.u)) < 0.32 && max(abs(l.v),abs(r.v)) < 0.22
        }
        func tween(_ other:Self,_ p:Double) -> Self {
            var a = self
            for k:WritableKeyPath<UnitRect,Double> in [\.x,\.y,\.w,\.h] {
                a.rect[keyPath:k] += p*(other.rect[keyPath:k]-a.rect[keyPath:k])
            }
            a.seconds += p*(other.seconds-seconds)
            a.left = other.left.flatMap { b in left?.tween(b,p) }
            a.right = other.right.flatMap { b in right?.tween(b,p) }
            a.quality = min(quality,other.quality);a.adjusted = false
            return a
        }
        var valid:Bool {
            abs(seconds)<1e10 && abs(rect.x)<5 && abs(rect.y)<5 && (1e-6...5).contains(rect.w) && (1e-6...5).contains(rect.h) &&
            left?.valid != false && right?.valid != false && (0...1).contains(quality)
        }
        public mutating func move(to updated:UnitRect) {
            let sx = updated.w/max(1e-6,rect.w),sy = updated.h/max(1e-6,rect.h)
            func placed(_ eye:Eye?) -> Eye? {
                guard var e = eye else { return nil }
                e.x = updated.x+(e.x-rect.x)*sx;e.y = updated.y+(e.y-rect.y)*sy
                e.dx *= sx;e.dy *= sy
                return e
            }
            left = placed(left);right = placed(right)
            rect = updated;adjusted = true
        }
    }
    public enum Mode:String,Codable,CaseIterable,Sendable {
        case idle = "なし",gaze = "視線",light = "明るさ",blur = "ぼかし",mosaic = "モザイク",cover = "塗りつぶし",bar = "目隠し"
        public var hides:Bool { [.blur,.mosaic,.cover,.bar].contains(self) }
    }
    public struct Track:Identifiable,Codable,Hashable,Sendable {
        public var id = UUID()
        public var name:String
        public var detections = [Detection]()
        public var mode = Mode.idle
        public var automatic = true
        public var bridge = false
        public var amount = ScalarCurve(0.85)
        public var shiftX = ScalarCurve(0)
        public var shiftY = ScalarCurve(0)
        public var lift = ScalarCurve(0.18)
        public var smooth = 0.0
        public var edge = 0.08
        public var margin = 0.27
        public var color = RGBA(0.06,0.07,0.08)
        public var maxGap = 0.22
        public init(_ name:String,_ observations:[Detection]) { self.name = name;detections = observations }
        private func lower(_ t:Double) -> Int {
            var i = 0,j = detections.count
            while i<j { let m = (i+j)/2;if detections[m].seconds < t { i = m+1 } else { j = m } }
            return i
        }
        public func sample(_ t:Double,hold:Bool = false) -> Detection? {
            guard let start = detections.first,let end = detections.last else { return nil }
            if t < start.seconds { return hold || t > start.seconds-1e-6 ? start:nil }
            if t > end.seconds { return hold || t < end.seconds+1e-6 ? end:nil }
            let i = lower(t)
            let b = detections[i]
            if i == 0 || abs(b.seconds-t)<1e-6 { return b }
            let a = detections[i-1]
            if t-a.seconds<1e-6 { return a }
            let dt = b.seconds-a.seconds
            if !bridge && dt > maxGap+1e-6 { return hold ? (t-a.seconds < b.seconds-t ? a:b):nil }
            return a.tween(b,(t-a.seconds)/max(0.000001,dt))
        }
        public func exact(_ t:Double) -> Detection? {
            let i = lower(t-1e-6)
            guard detections.indices.contains(i),abs(detections[i].seconds-t)<1e-6 else { return nil }
            return detections[i]
        }
        public mutating func correct(_ rect:UnitRect,time:Double) {
            var v = sample(time,hold:true) ?? Detection(seconds:time,rect:rect)
            v.seconds = time;v.move(to:rect)
            let i = lower(time-1e-6)
            if detections.indices.contains(i),abs(detections[i].seconds-time)<1e-6 { detections[i] = v }
            else { detections.insert(v,at:i) }
        }
        public mutating func delete(_ t:Double) {
            let i = lower(t-1e-6)
            if detections.indices.contains(i),abs(detections[i].seconds-t)<1e-6 { detections.remove(at:i) }
        }
        public func correction(_ d:Detection,at time:Double) -> (Double,Double)? {
            guard mode == .gaze,d.correctable,let a = d.left,let b = d.right else { return nil }
            // Shared displacement preserves relative vergence. Skip large head
            // turns, closed eyes and implausible measurements, including blinks.
            let centered = automatic ? 0.5:0
            let x = shiftX.sample(time)-centered*(a.u+b.u)
            let y = shiftY.sample(time)-centered*(a.v+b.v+0.035)
            let strength = amount.sample(time).clamped(to:0...1)*min(1,d.quality*2)
            return (strength*x.clamped(to:-0.13...0.13),strength*y.clamped(to:-0.065...0.065))
        }
        var valid:Bool {
            !detections.isEmpty && name.count <= 256 && (0...2).contains(maxGap) &&
            (0...1.4).contains(margin) && (0...0.8).contains(edge) && (0...1).contains(smooth) &&
            [color.r,color.g,color.b,color.a].allSatisfy { (0...1).contains($0) } &&
            amount.valid(0...1) && shiftX.valid(-0.4...0.4) && shiftY.valid(-0.4...0.4) && lift.valid(-1...1) &&
            detections.allSatisfy(\.valid) && zip(detections,detections.dropFirst()).allSatisfy { $0.seconds < $1.seconds }
        }
    }
    public var tracks = [Track]()
    public var enabled = true
    public var coverGaps = false
    public init() {}
    public var hasRedaction:Bool { tracks.contains { $0.mode.hides } }
    public func validate() throws {
        let count = tracks.reduce(0) { n,t in n+t.detections.count+t.amount.keys.count+t.shiftX.keys.count+t.shiftY.keys.count+t.lift.keys.count }
        guard count <= 320000,tracks.count <= 512,Set(tracks.map(\.id)).count == tracks.count,tracks.allSatisfy(\.valid) else {
            throw StudioError("顔の位置や補正量を確認し、必要に応じてクリップを分割してください。")
        }
    }
}


public extension Portrait {
    @discardableResult mutating func divide(_ key:UUID,at t:Double) throws -> UUID {
        guard tracks.count < 512,let i = tracks.firstIndex(where:{ $0.id == key }),
              let j = tracks[i].detections.firstIndex(where:{ $0.seconds >= t-0.000001 }),j > 0 else {
            throw StudioError("追跡した枠がある区間の途中に移動してください。")
        }
        var other = tracks[i];other.id = UUID();other.name = String(other.name.prefix(250))+" 後半"
        other.detections = Array(other.detections[j...])
        tracks[i].detections.removeSubrange(j...)
        tracks.insert(other,at:i+1);return other.id
    }
    mutating func join(_ key:UUID,with next:UUID) throws {
        guard let i = tracks.firstIndex(where:{ $0.id == key }),let j = tracks.firstIndex(where:{ $0.id == next }),
              let end = tracks[i].detections.last,let begin = tracks[j].detections.first,begin.seconds > end.seconds+1e-6 else {
            throw StudioError("時刻の重ならない後続の追跡を選んでください。")
        }
        tracks[i].detections += tracks[j].detections;tracks.remove(at:j)
    }
}

public extension Portrait.Track {
    /// Ranges to inspect. The count includes heads/tails outside the track.
    func gaps(_ clip:Clip,fps:FrameRate) -> [Range<Int>] {
        var cursor = clip.start,result = [Range<Int>]()
        let off = clip.designOffset ?? 0
        let scale = Double(max(1,fps))
        func frame(_ seconds:Double)->Int {
            let relative = ((seconds-off)*scale).rounded().clamped(to:-Double(Int32.max)...Double(Int32.max))
            return (clip.start+Int(relative)).clamped(to:clip.start...clip.end)
        }
        var prev:Double?
        for d in detections {
            let f = frame(d.seconds)
            if cursor < f && (prev == nil || (!bridge && d.seconds-(prev ?? d.seconds)>maxGap+1e-6)) {
                result.append(cursor..<f)
            }
            if d.seconds >= off-1e-6 { cursor = min(clip.end,f+1) }
            prev = d.seconds
            if cursor >= clip.end { break }
        }
        if cursor < clip.end { result.append(cursor..<clip.end) }
        return result
    }
}

