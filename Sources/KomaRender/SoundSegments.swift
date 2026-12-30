import AVFoundation
import KomaCore

extension CompositionBuilder {
    /// 余った部分を引き延ばすと、等速の音にもタイムストレッチが掛かり同期が崩れる。
    /// 端を横切る場合は素材とタイムラインを同じ割合で短くして空白を残す。
    static func soundSegments(_ c:Clip,_ r:Range<Int>,fps:FrameRate,media:CMTimeRange,map:SourceMap,url:URL,track:CMPersistentTrackID,reverse:ReverseSound? = nil) -> [AVCompositionTrackSegment] {
        let begin = media.start.seconds, end = media.end.seconds
        guard end > begin else { return [] }
        let rate = Double(fps), delta = c.audio.patch.seconds
        let first = Double(r.lowerBound)/rate + Double(c.audio.patch.head ?? 0)/48000
        let last = Double(r.upperBound)/rate - Double(c.audio.patch.tail ?? 0)/48000
        guard last > first else { return [] }
        let ticks = fps.soundScale
        func time(_ t:Double) -> CMTime {
            CMTime(value:Int64((t * Double(ticks)).rounded()),timescale:CMTimeScale(ticks))
        }
        func source(_ t: Double) -> Double {
            begin + map.file(c.sourceTime(atLocal: (t-delta)*rate - Double(c.start),fps:fps))
        }
        var cuts = [first,last]
        if c.hasTimeCurve {
            for local in c.mappingCuts(fps:fps) {
                let t = Double(c.start+local)/rate+delta
                if t > first && t < last { cuts.append(t) }
            }
            if let map = c.timeMap {
                // The exact fractional boundary of a hold or turn is important
                // for sound even when video samples only the adjacent frames.
                for u in map.breaks {
                    let t = (Double(c.start)+u*Double(c.duration))/rate+delta
                    if t > first && t < last { cuts.append(t) }
                }
            }
            cuts = Set(cuts).sorted()
        }
        var result = [AVCompositionTrackSegment]()
        for (a,b) in zip(cuts,cuts.dropFirst()) {
            if let timeMap = c.timeMap {
                let u = (((a+b)*0.5-delta)*rate-Double(c.start))/Double(c.duration)
                if timeMap.isHold(u) { continue }
            }
            var x = source(a),y = source(b)
            var fromURL = url,input = track,low = begin,high = end
            if y < x {
                guard let reverse,let entry = reverse.asset,let channel = entry.audio else { continue }
                let used = entry.range(channel)
                fromURL = entry.asset.url;input = channel.trackID
                low = used.start.seconds;high = used.end.seconds
                x = low+reverse.upper-c.sourceTime(atLocal:(a-delta)*rate-Double(c.start),fps:fps)
                y = low+reverse.upper-c.sourceTime(atLocal:(b-delta)*rate-Double(c.start),fps:fps)
            }
            guard x < high,y > low,y > x else { continue }
            let l = max(low,x),h = min(high,y)
            let from = x >= low ? a : a+(b-a)*(l-x)/(y-x)
            let to = y <= high ? b : a+(b-a)*(h-x)/(y-x)
            let src = CMTimeRange(start:time(l),end:time(h))
            let dst = CMTimeRange(start:time(from),end:time(to))
            guard src.duration.seconds > 0.00001, dst.duration.seconds > 0.00001 else { continue }
            result.append(AVCompositionTrackSegment(url:fromURL,trackID:input,sourceTimeRange:src,targetTimeRange:dst))
        }
        return result
    }
    /// 別のファイルへの再接続後、指定された音声トラックがなくなった場合は納品を止める。
    static func validateSound(_ p: Project, range: Range<Int>? = nil) throws {
        let ids = Dictionary(p.media.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        for tr in p.tracks where !tr.isMuted {
            for c in tr.clips where c.isEnabled && c.audibleTime && !c.audio.isMuted && p.mix.isAudible(c.audio.role) {
                guard let id = c.mediaID, let item = ids[id], item.hasAudio, let entry = AssetStore.shared.entry(item.path),
                      range?.overlaps(c.start..<c.end) != false else { continue }
                if c.usesReverseAudio,ReverseSound(c,item:item,fps:p.fps)?.asset?.audio == nil {
                    throw ExportError.failed("「\(item.name)」の逆再生音声がありません。元の素材と空き容量を確認してください。")
                }
                let index = c.audio.patch.stream
                if !entry.streams.indices.contains(index) {
                    throw ExportError.failed("「\(item.name)」に音声トラック \(index+1) がありません。「音の位置と配線」で入力を選び直してください。")
                }
            }
        }
    }
}

