import Foundation

/// One continuous pass over part of a source. A frame can be visited many
/// times. A hold/jump consumes output time without playing through the gap.
public struct SourceVisits:Sendable {
    struct Pass {
        var from:Double,to:Double
        var first:Double,last:Double
        var reverse:Bool { last < first }
    }
    let clip:Clip
    let fps:FrameRate
    let passes:[Pass]
    public init(_ c:Clip,fps:FrameRate) {
        self.clip = c;self.fps = fps
        var cuts = [0.0]
        if let map = c.timeMap {
            cuts += map.breaks.filter { $0 > 1e-11 && $0 < 1-1e-11 }
        }
        cuts.append(1)
        var visits = [Pass]()
        for (u,v) in zip(cuts,cuts.dropFirst()) {
            if c.timeMap?.isHold((u+v)/2) == true { continue }
            let a = u*Double(c.duration),b = v*Double(c.duration)
            let x = c.sourceTime(atLocal:a,fps:fps),y = c.sourceTime(atLocal:b,fps:fps)
            guard abs(x-y) > 1e-10 else { continue }
            if let p = visits.last,abs(p.to-a) < 1e-8,p.reverse == (y < x),abs(p.last-x) < 1e-10 {
                visits[visits.count-1].to = b;visits[visits.count-1].last = y
            } else { visits.append(Pass(from:a,to:b,first:x,last:y)) }
        }
        passes = visits
    }
    func local(_ t:Double,_ pass:Pass) -> Double {
        if !clip.hasTimeCurve {
            return (t-pass.first)/(pass.last-pass.first)*Double(clip.duration)
        }
        if abs(t-pass.first) < 1e-10 { return pass.from }
        if abs(t-pass.last) < 1e-10 { return pass.to }
        var lo = pass.from,hi = pass.to
        for _ in 0..<45 {
            let mid = (lo+hi)/2, value = clip.sourceTime(atLocal:mid,fps:fps)
            if pass.reverse ? value > t:value < t { lo = mid } else { hi = mid }
        }
        return (lo+hi)/2
    }
    /// Positions of all *heard* beats, preserving the original downbeat index.
    /// Binary range lookup avoids scanning the whole song for each short cut.
    public func beats(_ beatMap:BeatMap,every:Int = 1) -> [(index:Int,frame:Double)] {
        guard clip.audibleTime,every > 0,!beatMap.beats.isEmpty else { return [] }
        let values = beatMap.beats
        let shift = clip.audio.patch.seconds*Double(fps)
        let head = Double(clip.audio.patch.head ?? 0)*Double(fps)/48000
        let tail = Double(clip.audio.patch.tail ?? 0)*Double(fps)/48000
        var result:[(Int,Double)] = []
        func lower(_ t:Double) -> Int {
            var a = 0,b = values.count
            while a < b { let m = (a+b)/2;if values[m] < t { a = m+1 } else { b = m } }
            return a
        }
        for p in passes where !p.reverse || clip.usesReverseAudio {
            let lo = lower(min(p.first,p.last)-1e-9),hi = lower(max(p.first,p.last)+1e-9)
            guard lo < hi else { continue }
            for j in lo..<hi {
                let i = p.reverse ? hi-1-(j-lo):j
                let t = values[i]
                guard t.isFinite,(i-beatMap.downbeatOffset)%every == 0,
                      p.reverse ? t > p.last+1e-9:t < p.last-1e-9 else { continue }
                let a = local(t,p)+shift
                if a >= head-1e-8 && a < Double(clip.duration)-tail-1e-8 {
                    result.append((i,Double(clip.start)+a))
                    if result.count == 1_000_000 { return result }
                }
            }
        }
        return result
    }
    /// Map shot boundaries to displayed frames. On reverse playback the
    /// border frame still belongs to the later shot. Cut *after* that frame.
    public func crossings(_ t:Double) -> [Int] {
        guard t.isFinite,clip.duration > 1 else { return [] }
        // A cached reverse film starts with the last displayed frame, not
        // the exclusive out point. Use the same cut convention as the trim UI.
        if clip.timeMap == nil {
            guard !clip.isFrozen else { return [] }
            let f = clip.timelinePosition(of:t,fps:fps)
            return f > clip.start && f < clip.end ? [f]:[]
        }
        var output = [Int]()
        for p in passes where t >= min(p.first,p.last)-1e-8 && t <= max(p.first,p.last)+1e-8 {
            let x = local(t,p)
            let k = p.reverse ? Int(floor(x+1e-6))+1:Int(ceil(x-1e-6))
            let first = max(1,k-1)
            for f in first..<max(first,min(clip.duration,k+2)) {
                let a = clip.pictureTime(atLocal:Double(f-1),fps:fps),b = clip.pictureTime(atLocal:Double(f),fps:fps)
                if (a < t-1e-7) != (b < t-1e-7),output.last != clip.start+f { output.append(clip.start+f) }
            }
        }
        return output
    }
    public var jumps:[Int] {
        guard let map = clip.timeMap else { return [] }
        return map.breaks.compactMap { u in
            guard u > 0,u < 1,map.isHold(u-1e-8),abs(map.offset(u-1e-8)-map.offset(u)) > 1e-6 else { return nil }
            let f = Int(ceil(u*Double(clip.duration)-1e-7))
            return f < clip.duration ? clip.start+f:nil
        }
    }
    public func dialogue(_ cues:[SubtitleCue]) -> [Dialogue] {
        guard clip.audibleTime else { return [] }
        let rows = cues.filter { $0.end > $0.start && $0.start.isFinite && $0.end.isFinite && !$0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }.sorted { $0.start < $1.start }
        let offset = clip.audio.patch.seconds*Double(fps)
        var result = [Dialogue]()
        let longest = rows.map { $0.end-$0.start }.max() ?? 0
        // Reverse speech has no reliable correspondence to a transcript.
        for p in passes where !p.reverse {
            var i = 0,j = rows.count
            while i < j { let m = (i+j)/2;if rows[m].start+longest <= p.first { i = m+1 } else { j = m } }
            while i < rows.count && rows[i].start < p.last {
                let q = rows[i];i += 1
                guard q.end > p.first else { continue }
                let a = max(0,Int(ceil(local(max(p.first,q.start),p)+offset-1e-7)))
                let b = min(clip.duration,Int(ceil(local(min(p.last,q.end),p)+offset-1e-7)))
                if b > a {
                    result.append(Dialogue(text:q.text,speaker:q.speaker ?? "",range:(clip.start+a)..<(clip.start+b)))
                    if result.count == 500000 { return result }
                }
            }
        }
        return result
    }
}
