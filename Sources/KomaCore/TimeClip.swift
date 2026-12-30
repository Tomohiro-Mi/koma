import Foundation

public extension Clip {
    var hasTimeCurve:Bool { timeMap != nil || speedCurve != .constant }
    var usesReverseAudio:Bool {
        guard !isFrozen,let map = timeMap,map.reverseSound else { return false }
        return isReversed ? map.ascends : map.descends
    }
    var audibleTime:Bool {
        if isFrozen { return false }
        guard let map = timeMap else { return !isReversed }
        return usesReverseAudio || (isReversed ? map.descends:map.ascends)
    }
    var changesDirection:Bool {
        guard let map = timeMap else { return false }
        return isReversed ? map.ascends:map.descends
    }
    func pictureTime(atLocal frame:Double,fps:FrameRate) -> Double {
        let t = sourceTime(atLocal:frame,fps:fps)
        guard let curve = timeMap,curve.exclusiveOut == true,!isReversed,
              !curve.isHold(frame/Double(duration)),
              t > sourceTime(atLocal:frame+0.1,fps:fps) else { return t }
        return max(0,t-0.0002)
    }
    func sourceWindow(_ interval:Range<Int>,fps:FrameRate) -> ClosedRange<Double> {
        let a = Double(interval.lowerBound-start),b = Double(interval.upperBound-start)
        if let map = timeMap,!isFrozen,duration > 0 {
            let crop = map.cropped(from:a/Double(duration),to:b/Double(duration))
            let local = isReversed ? map.maximum-crop.maximum : crop.minimum-map.minimum
            return (sourceStart+local)...(sourceStart+local+crop.span)
        }
        let left = sourceTime(atLocal:a,fps:fps),right = sourceTime(atLocal:b,fps:fps)
        return min(left,right)...max(left,right)
    }
    /// Overall source extent must continue to reflect actual media usage for
    /// slipping, relinking, and collecting only the used portions of long takes.
    mutating func sliceTime(from original:Clip,first:Int,limit:Int,fps:FrameRate) {
        guard original.hasTimeCurve,!original.isFrozen,original.duration > 0,limit > first else { return }
        let map = original.timeMap ?? TimeMap(curve:original.speedCurve,length:original.sourceLength(fps:fps))
        var piece = map.cropped(from:Double(first)/Double(original.duration),to:Double(limit)/Double(original.duration))
        if original.timeMap == nil { piece.reverseSound = false }
        let start = original.sourceStart + (original.isReversed ? map.maximum-piece.maximum:piece.minimum-map.minimum)
        sourceStart = max(0,start)
        timeMap = piece
        let rate = piece.span*Double(fps)/Double(limit-first)
        speed = rate > 1e-9 ? rate : 1
        if var list = original.takes {
            for k in list.indices { list[k].start = max(0,list[k].start+sourceStart-original.sourceStart) }
            takes = list
        }
    }
    func remapKeys(fps:FrameRate) -> [TimeMap.Knot] {
        let map = timeMap ?? TimeMap(curve:speedCurve,length:sourceLength(fps:fps))
        var points = !hasTimeCurve ? TimeMap.Preset.linear.keys(map.span):map.editableKeys()
        for i in points.indices {
            points[i].source = sourceStart + (isReversed ? map.span-points[i].source:points[i].source)
        }
        return points
    }
    /// Split at all knots and subdivide only the curved intervals. Sample
    /// midpoints and quartiles so even an S-shaped segment cannot pass as linear.
    func mappingCuts(fps:FrameRate,step:Int = 1) -> [Int] {
        if !hasTimeCurve || duration <= 1 { return [0,duration] }
        let n = Double(duration)
        var times:Set<Int> = [0,duration]
        if let map = timeMap {
            for u in map.breaks {
                let pos = (u*n).clamped(to:0...n)
                times.insert(Int(floor(pos+1e-8)))
                times.insert(Int(ceil(pos-1e-8)))
            }
        } else if speedCurve != .constant { times.formUnion(stride(from:0,to:duration,by:max(1,duration/40))) }
        let start = times.sorted()
        let limit = 0.000075
        func point(_ i:Int) -> Double { sourceTime(atLocal:Double(i),fps:fps) }
        func add(_ i:Int,_ j:Int,_ a:Double,_ b:Double,_ depth:Int) {
            if j-i <= step || depth >= 23 || times.count >= 100000 { return }
            if timeMap?.isHold((Double(i)+0.5)/n) == true { return }
            let mid = (i+j)/2
            var error = 0.0
            for sample in [(i+mid)/2,mid,(mid+j)/2] where sample > i && sample < j {
                let r = Double(sample-i)/Double(j-i)
                error = max(error,abs(point(sample)-a-(b-a)*r))
            }
            guard error > limit else { return }
            times.insert(mid)
            let m = point(mid)
            add(i,mid,a,m,depth+1);add(mid,j,m,b,depth+1)
        }
        for (a,b) in zip(start,start.dropFirst()) { add(a,b,point(a),point(b),0) }
        return times.sorted()
    }
    /// Extend up to the current media limits, including a return through an
    /// already-used range (which requires no extra source handle).
    func timeHandle(leading:Bool,mediaDuration:Double,fps:FrameRate) -> Int {
        guard duration > 0,hasTimeCurve else { return 0 }
        let map = timeMap ?? TimeMap(curve:speedCurve,length:sourceLength(fps:fps))
        let span = max(1e-12,map.end-map.start)
        let inside = (leading ? map.start:1-map.end)*Double(duration)/span
        let normal = map.preset == nil ? 0.0 : max(0,leading != isReversed ? sourceStart : mediaDuration-sourceStart-map.span)
        let extra = normal*Double(duration)/(max(1e-9,map.keys.last?.source ?? 1)*span)
        var hi = Int(min(100000000.0,max(0.0,inside)+extra+0.000001)),lo = 0
        while hi > lo {
            let d = (hi+lo+1)/2
            let a = leading ? start-d:start,b = leading ? end:end+d
            let range = sourceWindow(a..<b,fps:fps)
            if range.lowerBound >= -0.000001 && range.upperBound <= mediaDuration+0.000001 { lo = d }
            else { hi = d-1 }
        }
        return lo
    }
}

public extension Project {
    /// A time editor can change the clip length as well as its source graph.
    /// Use the same magnetic/overlap behavior as the inspector's speed control.
    mutating func setTimeMap(_ id:UUID,knots:[TimeMap.Knot],frames:Int,
                             reverseSound:Bool = true,varispeed:Bool = false,smooth:Bool = false,exclusiveOut:Bool? = nil) throws {
        guard let l = locate(id),!tracks[l.track].isLocked,let c = clip(id),let m = mediaItem(for:c),
              m.kind != .photo,frames > 0,frames <= fps*86400, !c.isFrozen else {
            throw StudioError("ロックしていない動画・音声クリップで、1 コマから 24 時間までの長さを指定してください。")
        }
        var map = try TimeMap(knots)
        let lo = map.minimum,hi = map.maximum
        guard lo >= 0,hi <= m.duration+0.00001 else { throw StudioError("素材の先頭から末尾までの範囲で、時間カーブの値を指定してください。") }
        guard map.span*Double(fps)/Double(frames) <= 100000 else { throw StudioError("素材を短くするか、クリップを長くしてください。") }
        map.reverseSound = reverseSound
        map.exclusiveOut = exclusiveOut ?? (map.descends && (abs(hi-m.duration) < 1e-5 || !map.ascends))
        let rate = Double(fps), factor = Double(frames)/Double(max(1,c.duration))
        let change:(inout Project)->Void = { p in
            p.update(id) { item in
                item.timeMap = map
                item.sourceStart = lo;item.speed = map.span > 1e-9 ? map.span*rate/Double(frames):1
                item.speedCurve = .constant;item.isReversed = false
                item.isSmooth = smooth && m.kind == .video
                item.audio.patch.varispeed = varispeed
                item.duration = frames
                if frames != c.duration {
                    item.mapKeyframes { points in
                        var unique = [Int:Keyframe]()
                        for var k in points { k.time = Int((Double(k.time)*factor).rounded().clamped(to:0...Double(frames-1)));unique[k.time] = k }
                        return unique.values.sorted { $0.time < $1.time }
                    }
                }
            }
            p.sortClips()
        }
        if l.track == mainIndex { editingMain(change) } else { change(&self);relocateOverlaps() }
    }
}
