import AVFoundation
import KomaCore

extension CompositionBuilder {
    /// Positive media ranges can use a single AVFoundation segment. A hold
    /// uses a short source slice, while descending intervals reference the
    /// original picture at each frame (also works for 10-bit and alpha).
    static func timeMappedVideo(_ c:Clip,range:Range<Int>,fps:FrameRate,media:CMTimeRange,map:SourceMap,frame:Double) -> [ClipTiming.Span] {
        guard let curve = c.timeMap else { return [] }
        let begin = media.start.seconds,end = media.end.seconds
        let nudge = min(0.0004,frame*0.08)
        let maximum = max(begin,end-min(0.001,frame*0.25))
        func timestamp(_ i:Int) -> Double {
            let t = c.pictureTime(atLocal:Double(i-c.start),fps:fps)
            return begin+map.file(t)
        }
        let trim = max(begin,end-min(0.0001,frame/10))
        var result = [ClipTiming.Span]()
        func still(_ a:Int,_ b:Int,_ s:Double) {
            // Keep isolated frames off the shared boundary of a preceding
            // increasing span. The sequential reader can otherwise repeat the
            // turnaround picture on the first frame after a direction change.
            let u = (s+min(0.0001,nudge*0.25)).clamped(to:begin...maximum)
            result.append(.init(from:a,to:b,a:u,b:min(end,u+0.0001)))
        }
        var cuts = Set(c.mappingCuts(fps:fps).map { c.start+$0 }.filter { range.contains($0) })
        cuts.insert(range.lowerBound);cuts.insert(range.upperBound)
        let times = cuts.sorted()
        for (a,b) in zip(times,times.dropFirst()) {
            let x = timestamp(a),y = timestamp(b)
            let unit = Double(a-c.start)/Double(c.duration)
            if curve.isHold(unit+1e-12) || abs(x-y) < 1e-8 {
                still(a,b,x)
            } else if y < x {
                for f in a..<b { still(f,f+1,timestamp(f)) }
            } else if x >= trim || y <= begin {
                still(a,b,x)
            } else if y > end+0.00001 || x < begin-0.00001 {
                // Handles can reach outside the file, e.g. after a transition
                // on a trimmed preset. Keep the edge picture where necessary.
                for f in a..<b { still(f,f+1,timestamp(f)) }
            } else {
                let p = (x+nudge).clamped(to:begin...trim),q = (y+nudge).clamped(to:begin...end)
                if q-p < 0.00001 { still(a,b,x) }
                else { result.append(.init(from:a,to:b,a:p,b:q)) }
            }
        }
        return result
    }
}
