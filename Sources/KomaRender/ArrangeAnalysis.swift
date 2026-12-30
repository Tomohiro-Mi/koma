import AVFoundation
import Foundation
import KomaCore

public enum ArrangeAnalysis {
    public static func analyze(_ p:Project,clip:UUID,frames:Int,keep:Double,group:Int,variant:Int) async throws -> MusicArrange {
        guard let c = p.clip(clip),let m = p.mediaItem(for:c),m.kind == .audio,m.hasAudio,
              c.isEnabled && !c.isReversed && !c.isFrozen && !c.hasTimeCurve,
              let e = await AssetStore.shared.load(m.path),e.streams.indices.contains(c.audio.patch.stream) else {
            throw StudioError("タイムラインにある一定速の音声クリップを選んでください。")
        }
        let first = max(0,c.sourceStart), last = min(m.duration,c.sourceStart+c.sourceLength(fps:p.fps))
        guard last-first >= 0.2,last-first < 3600 else { throw StudioError("音声の長さは 0.2 秒以上 1 時間未満で選んでください。") }
        let track = e.streams[c.audio.patch.stream]
        return try await MediaWork.perform { flag in
            let range = CMTimeRange(start:e.range(track).start+CMTime(seconds:first,preferredTimescale:48000),duration:CMTime(seconds:last-first,preferredTimescale:48000))
            let rate = 8000.0
            var a = [Float]()
            try AudioReader.read(e.asset,track,rate:rate,range:range,checking:flag) { a.append(contentsOf:$0) }
            try flag.check()
            var map = c.audio.patch.stream == 0 ? m.beatMap : nil
            if (map?.beats.count ?? 0) < 3,let found = BeatDetector.detect(samples:a,sampleRate:rate) {
                map = BeatMap(bpm:found.bpm,beats:found.beats.map { $0+first },downbeatOffset:found.downbeatOffset)
            }
            try flag.check()
            return try MusicArrange.find(samples:a,rate:rate,beats:map,source:first..<last,frames:frames,fps:p.fps,keep:keep,group:group,variant:variant)
        }
    }
}

