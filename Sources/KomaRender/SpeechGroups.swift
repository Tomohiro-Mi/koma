import Foundation
import KomaCore

/// Rough speaker suggestions from the sound of each timed line. No identification or
/// stored speaker profiles. The user sets the expected count and corrects assignments.
/// Streaming limits memory to the cue statistics plus one overlapping analysis frame.
public enum SpeechGroups {
    private static let rate = 12000
    private static let window = 384
    private static let hop = 192
    private static let features = 12
    private static let taper = (0..<window).map { 0.5 - 0.5 * cos(2*Double.pi*Double($0)/Double(window-1)) }
    private static let coefficients = (0..<30).map { i in
        let hz = 700.0 * (pow(1.0+5400.0/700.0,Double(i+1)/30.0)-1.0)
        return 2*cos(2*Double.pi*hz/Double(rate))
    }
    private static let cosines = (1...10).map { k in
        (0..<30).map { j in cos(Double.pi*(Double(j)+0.5)*Double(k)/30.0) }
    }

    private static func feature(_ x:ArraySlice<Float>) -> [Double]? {
        var pcm = [Double](repeating:0,count:window), signal = pcm
        var energy = 0.0, previous = 0.0, changes = 0
        for (i,v) in x.enumerated() {
            let sample = Double(v)
            energy += sample*sample
            if (sample < 0) != (previous < 0) { changes += 1 }
            pcm[i] = sample
            signal[i] = (sample-0.95*previous)*taper[i]
            previous = sample
        }
        guard energy > 0.0015, energy.isFinite else { return nil }
        var mel = [Double]()
        for k in coefficients {
            var a = 0.0, b = 0.0
            for s in signal { let z = s+k*a-b; b = a; a = z }
            mel.append(log(1e-7 + max(0,a*a+b*b-k*a*b)/energy))
        }
        var values = cosines.map { terms in
            var v = 0.0
            for j in mel.indices { v += mel[j]*terms[j] }
            return v / 30.0
        }
        // Pitch lag helps separate voiced lines with similar vowels.
        var best = 0.0, period = 0
        for lag in stride(from:30,through:180,by:2) {
            var sum = 0.0
            for i in stride(from:lag,to:window,by:2) { sum += pcm[i]*pcm[i-lag] }
            if sum > best { best = sum; period = lag }
        }
        values += [best > 0.15*energy ? Double(period)/45 : 0, Double(changes)/70]
        return values
    }

    private struct Segment {
        var start:Int, end:Int, i:Int
        var count = 0
        var sum = [Double](repeating:0,count:features)
        mutating func add(_ value:[Double]) {
            count += 1
            for k in sum.indices { sum[k] += value[k] }
        }
    }

    public static func suggest(_ lines:[Dialogue], clip:Clip, media:MediaItem, fps:FrameRate, count:Int,
                               progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> [Dialogue] {
        guard (2...8).contains(count), !clip.isReversed, !clip.isFrozen, media.hasAudio, fps > 0,
              let entry = await AssetStore.shared.load(media.path), let audio = entry.audio else {
            throw StudioError("話し声の入ったクリップを 1 本選んでください。")
        }
        return try await MediaWork.perform { flag in
            var segments = [Segment]()
            for (i,row) in lines.enumerated() where row.kind != .pause && row.range.overlaps(clip.range) {
                func sample(_ f:Int) -> Int {
                    let local = Double(max(clip.start,min(f,clip.end))-clip.start)
                    let second = clip.sourceTime(atLocal:local,fps:fps).clamped(to:0...max(0,media.duration))
                    return Int(second * Double(rate))
                }
                let a = sample(row.range.lowerBound), b = sample(row.range.upperBound)
                if b-a >= 2*window { segments.append(Segment(start:a,end:b,i:i)) }
            }
            segments.sort { $0.start < $1.start }
            guard segments.count >= count else { throw StudioError("選択区間内で、人数以上の発話が必要です。") }
            var buffer = [Float](), samples = 0, seg = 0, matched = 0
            try AudioReader.read(entry.asset,audio,rate:Double(rate),checking:flag) { input in
                guard seg < segments.count else { return }
                buffer.append(contentsOf:input)
                var pos = 0
                while pos+window <= buffer.count && seg < segments.count {
                    let center = samples + pos + window/2
                    while seg < segments.count && center >= segments[seg].end { seg += 1 }
                    if seg < segments.count, center >= segments[seg].start {
                        // For long lines, sample at most 32 windows spread over the whole line.
                        let stride = max(1,(segments[seg].end-segments[seg].start)/(32*hop))
                        if matched % stride == 0, let f = feature(buffer[pos..<(pos+window)]) { segments[seg].add(f) }
                        matched += 1
                    }
                    pos += hop
                }
                buffer.removeFirst(pos); samples += pos
                progress(min(0.94,0.94*Double(samples)/max(1,media.duration*Double(rate))))
            }
            try flag.check()
            let active = segments.filter { $0.count >= 2 }
            guard active.count >= count else { throw StudioError("十分な長さの発話が見つかりません。単語よりも文単位の字幕をお試しください。") }
            let v = active.map { s in s.sum.map { $0/Double(s.count) } }
            let groups = cluster(v,count:count)
            guard Set(groups).count == count else { throw StudioError("音の特徴が近いため、この人数には分けられませんでした。") }
            var result = lines
            for (s,k) in zip(active,groups) { result[s.i].speaker = "話者 \(k+1)" }
            progress(1)
            return result
        }
    }

    static func cluster(_ v:[[Double]], count:Int) -> [Int] {
        guard let first = v.first, count > 0, v.count >= count else { return [] }
        func d(_ a:[Double],_ b:[Double]) -> Double {
            var sum = 0.0
            for j in a.indices { let delta = a[j]-b[j]; sum += delta*delta }
            return sum
        }
        var centers = [first]
        while centers.count < count {
            var best = -1.0, candidate = first
            for a in v {
                let score = centers.map { d(a,$0) }.min() ?? 0
                if score > best { best = score; candidate = a }
            }
            centers.append(candidate)
        }
        var groups = [Int](repeating:-1,count:v.count)
        for _ in 0..<24 {
            var n = [Int](repeating:0,count:count)
            var sums = [[Double]](repeating:[Double](repeating:0,count:first.count),count:count)
            var changed = false
            for i in v.indices {
                let g = centers.indices.min { d(centers[$0],v[i]) < d(centers[$1],v[i]) } ?? 0
                if groups[i] != g { changed = true; groups[i] = g }
                n[g] += 1
                for j in first.indices { sums[g][j] += v[i][j] }
            }
            if !changed { break }
            for k in centers.indices where n[k] > 0 { centers[k] = sums[k].map { $0/Double(n[k]) } }
        }
        var labels = [Int:Int]()
        return groups.map { id in
            if let known = labels[id] { return known }
            let next = labels.count; labels[id] = next; return next
        }
    }
}
