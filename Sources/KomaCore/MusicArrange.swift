import Foundation

/// 曲の頭と終わりを固定し、似た響きの拍の間を省く（または繰り返す）。
/// 位置、継ぎ目、再生速度を通常のクリップに展開するので後から手直しできる。
public struct MusicArrange:Equatable,Sendable {
    public struct Fragment:Equatable,Sendable {
        public let source:Range<Double>,target:Range<Int>
        public var speed:Double
    }
    public let fragments:[Fragment]
    public let repeats:Int
    public let tempo:Double?
    public let protected:Double
    public let usesGrid:Bool
    public var speed:Double { fragments.first?.speed ?? 1 }
    public static func find(samples:[Float],rate:Double,beats:BeatMap?,source:Range<Double>,frames:Int,fps:FrameRate,
                            keep:Double = 1.5,group:Int = 4,variant:Int = 0) throws -> MusicArrange {
        let length = source.upperBound-source.lowerBound
        guard (1...1000).contains(fps),frames >= 4,frames <= 3*3600*fps,rate.isFinite,rate > 0,rate <= 192000,
              length.isFinite,source.lowerBound >= 0,source.upperBound <= 86400,length >= 0.12,keep.isFinite,
              (1...32).contains(group),!samples.isEmpty else { throw StudioError("使う音声区間と映像の尺を確認してください。") }
        let wanted = Double(frames)/Double(fps), delta = wanted-length
        let protect = min(max(0.05,keep),min(length,wanted)*0.36)
        let raw = (beats?.beats ?? []).enumerated().filter { i,t in
            t.isFinite && (i-(beats?.downbeatOffset ?? 0))%group == 0 && t >= source.lowerBound+protect && t <= source.upperBound-protect
        }.map(\.element).sorted()
        var grid = raw
        let gridOK = raw.count >= 2
        if !gridOK {
            let strideTime = max(0.02,length/640)
            grid = Array(stride(from:source.lowerBound+protect,to:source.upperBound-protect,by:strideTime))
        }
        if grid.count > 7200 { let n = (grid.count+7199)/7200;grid = stride(from:0,to:grid.count,by:n).map { grid[$0] } }
        struct Option { let a:Double,b:Double,score:Double,n:Int }
        var candidates = [Option]()
        func lower(_ target:Double) -> Int {
            var lo = 0,hi = grid.count
            while lo < hi { let i = (lo+hi)/2;if grid[i]<target { lo=i+1 } else { hi=i } }
            return lo
        }
        var cache = [Int:[Double]]()
        func bands(_ i:Int) -> [Double] {
            if let found = cache[i] { return found }
            var result = [Double]()
            for u in -3...3 {
                let at = Int(((grid[i]-source.lowerBound+Double(u)*0.046)*rate).rounded())
                let from = max(1,at-Int(rate*0.023)),to = min(samples.count,at+Int(rate*0.023))
                var energy = 0.0,top = 0.0,bottom = 0.0,lp = 0.0
                if from < to {
                    for j in from..<to {
                        let x = Double(samples[j]),d = x-Double(samples[j-1])
                        lp += 0.15*(x-lp)
                        energy += x*x;bottom += lp*lp;top += d*d
                    }
                }
                let count = Double(max(1,to-from))
                result += [log1p(500*energy/count),log1p(500*bottom/count),log1p(300*top/count)]
            }
            cache[i] = result;return result
        }
        if abs(delta) > max(0.035,0.012*length),grid.count >= 2 {
            let times = delta > 0 ? min(64,max(2,Int(ceil(delta/max(0.1,length-2*protect)))+3)) : 1
            for n in 1...times {
                for i in grid.indices {
                    if i%128 == 0 { try Task.checkCancellation() }
                    let t = grid[i], mid = lower(t-delta/Double(n))
                    for j in max(0,mid-3)..<min(grid.count,mid+3) where j != i {
                        let u = grid[j]
                        guard (delta > 0) == (t > u) else { continue }
                        let speed = (length+(t-u)*Double(n))/wanted
                        if speed < 0.85 || speed > 1.15 { continue }
                        let l = bands(i),r = bands(j)
                        var distance = 0.0
                        for k in l.indices { distance += abs(l[k]-r[k]) }
                        let ends = abs((t+u)/2-(source.lowerBound+source.upperBound)/2)/length
                        let cost = distance/Double(l.count)+abs(log(speed))*14+ends*0.065+Double(n)*0.07
                        candidates.append(Option(a:t,b:u,score:cost,n:n))
                    }
                }
                if candidates.count > 20000 { candidates = Array(candidates.sorted { $0.score < $1.score }.prefix(192)) }
            }
        }
        var ranges = [source], repeats = 0
        if !candidates.isEmpty {
            candidates.sort { a,b in
                if a.score != b.score { return a.score < b.score }
                return a.a == b.a ? a.b < b.b : a.a < b.a
            }
            let best = candidates[variant.clamped(to:0...(candidates.count-1))]
            ranges = [source.lowerBound..<best.a]
            if best.a > best.b {
                repeats = best.n
                for _ in 1..<best.n { ranges.append(best.b..<best.a) }
            }
            ranges.append(best.b..<source.upperBound)
        } else if abs(delta) > 0.15*wanted {
            if gridOK && group > 1 {
                return try find(samples:samples,rate:rate,beats:beats,source:source,frames:frames,fps:fps,keep:keep,group:1,variant:variant)
            }
            if gridOK {
                return try find(samples:samples,rate:rate,beats:nil,source:source,frames:frames,fps:fps,keep:keep,group:1,variant:variant)
            }
            throw StudioError("継ぎ目を作れません。残す秒数を短くするか、目標の尺を音源の長さに近づけてください。")
        }
        guard frames >= ranges.count else { throw StudioError("目標の区間が短すぎます。") }
        let span = ranges.reduce(0.0) { $0+($1.upperBound-$1.lowerBound) }
        var timeline = [Fragment](),used = 0.0,head = 0
        for (i,v) in ranges.enumerated() {
            let d = v.upperBound-v.lowerBound
            used += d
            let stop = Int((used/span*Double(frames)).rounded()).clamped(to:(head+1)...(frames-(ranges.count-i-1)))
            timeline.append(.init(source:v,target:head..<stop,speed:d*Double(fps)/Double(stop-head)))
            head = stop
        }
        return MusicArrange(fragments:timeline,repeats:repeats,tempo:beats?.bpm,protected:protect,usesGrid:gridOK)
    }
}

public extension Project {
    @discardableResult mutating func arrangeMusic(_ id:UUID,plan:MusicArrange,start:Int,fade:Int = 2,duplicate:Bool = true) throws -> Set<UUID> {
        guard let location = locate(id),let c = clip(id),let m = mediaItem(for:c),m.kind == .audio,
              !tracks[location.track].isLocked,start >= 0,!plan.fragments.isEmpty,
              !c.isFrozen && !c.isReversed && !c.hasTimeCurve else {
            throw StudioError("ロックされていない一定速の音声クリップを選んでください。")
        }
        var next = self
        if duplicate { try next.createSequence("BGM 調整版",copy:true) }
        let t = location.track
        next.delete([id])
        let key = UUID()
        var result = Set<UUID>()
        let first = plan.fragments[0], last = plan.fragments[plan.fragments.count-1]
        for (i,v) in plan.fragments.enumerated() {
            var fresh = Clip(content:c.content,start:start+v.target.lowerBound,duration:v.target.count,name:c.name)
            fresh.sourceStart = v.source.lowerBound;fresh.speed = v.speed
            fresh.audio = c.audio;fresh.audio.role = .music;fresh.audio.patch.head = nil;fresh.audio.patch.tail = nil
            fresh.audio.fadeIn = i == 0 ? min(c.audio.fadeIn,v.target.count) : 0
            fresh.audio.fadeOut = i == plan.fragments.count-1 ? min(c.audio.fadeOut,v.target.count) : 0
            if plan.fragments.count > 1 { fresh.groupID = key }
            if fade > 0 && i > 0 {
                let room = frames((v.source.lowerBound-first.source.lowerBound)/v.speed)
                let before = min(fade/2,max(0,room-1),plan.fragments[i-1].target.count/4)
                fresh.start -= before;fresh.duration += before;fresh.sourceStart -= seconds(before)*v.speed
                let prev = plan.fragments[i-1]
                fresh.audio.fadeIn = before+min(fade-fade/2,max(0,frames((last.source.upperBound-prev.source.upperBound)/prev.speed)-1),v.target.count/4)
            }
            if fade > 0 && i+1 < plan.fragments.count {
                let after = min(fade-fade/2,max(0,frames((last.source.upperBound-v.source.upperBound)/v.speed)-1),plan.fragments[i+1].target.count/4)
                let following = plan.fragments[i+1]
                fresh.duration += after
                fresh.audio.fadeOut = after+min(fade/2,max(0,frames((following.source.lowerBound-first.source.lowerBound)/following.speed)-1),v.target.count/4)
            }
            if let keys = c.keyframes[AnimProperty.volume.rawValue], !keys.isEmpty {
                let from = (fresh.sourceStart-c.sourceStart)*Double(fps)/c.speed
                let factor = fresh.speed/c.speed
                let points = Set([0,fresh.duration-1]+keys.map { Int(((Double($0.time)-from)/factor).rounded()) })
                for f in points.sorted() where (0..<fresh.duration).contains(f) {
                    fresh.setKeyframe(.volume,at:f,value:c.value(.volume,atLocal:from+Double(f)*factor),easing:.linear)
                }
            }
            let lane = next.tracks.indices.first { k in
                k == t && next.tracks[k].isFree(fresh.range)
            } ?? next.tracks.indices.first { k in
                let x = next.tracks[k]
                return x.kind == .audio && !x.isLocked && !x.isMuted && x.volume == tracks[t].volume && x.isFree(fresh.range)
            } ?? next.addTrack(.audio,name:"BGM・つなぎ")
            next.tracks[lane].volume = tracks[t].volume
            next.place(fresh,onTrack:lane);result.insert(fresh.id)
        }
        try next.checkSequenceLinks()
        self = next;return result
    }
}

