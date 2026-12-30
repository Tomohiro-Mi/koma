import AVFoundation
import KomaCore

/// Cache just the required part of the selected audio stream, reversed in
/// stereo sample pairs. The same file can serve many changes to a time graph.
struct ReverseSound:Sendable {
    let original:String
    let stream:Int
    let first:Int64
    let last:Int64
    var upper:Double { Double(last)/48000 }
    var id:String { "reverse-sound/\(original)/\(stream)/\(first)-\(last)" }
    var asset:AssetStore.Entry? { AssetStore.shared.entry(id) }
    init?(_ c:Clip,item:MediaItem,fps:FrameRate) {
        guard c.usesReverseAudio,item.hasAudio,item.duration.isFinite,item.duration > 0,item.duration < 1e9 else { return nil }
        original = item.path;stream = c.audio.patch.stream
        let pad = 2+abs(c.audio.patch.seconds)
        let low = max(0,floor((c.sourceStart-pad)/4)*4)
        let high = min(item.duration,ceil((c.sourceStart+c.sourceLength(fps:fps)+pad)/4)*4)
        guard high > low else { return nil }
        first = Int64((low*48000).rounded());last = Int64((high*48000).rounded())
        if last <= first { return nil }
    }
    func prepare() async throws {
        let store = AssetStore.shared
        if let asset,asset.audio != nil { return }
        let file = CacheFolder.folder("reverse-sound-v1").appendingPathComponent(CacheFolder.key(CacheFolder.stamp(original)+id)+".caf")
        if FileManager.default.fileExists(atPath:file.path),let e = await store.load(id,url:file),e.audio != nil { return }
        guard let source = await store.load(original),source.streams.indices.contains(stream) else {
            throw StudioError("逆向きに再生する音声トラックがありません。")
        }
        let temp = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".caf")
        defer { try? FileManager.default.removeItem(at:temp) }
        try await MediaWork.perform { flag in try make(source,temp,flag) }
        try Task.checkCancellation()
        _ = try FileManager.default.replaceItemAt(file,withItemAt:temp)
        guard let e = await store.load(id,url:file),e.audio != nil else { throw StudioError("逆再生音声をキャッシュから開けません。") }
    }
    private func make(_ source:AssetStore.Entry,_ url:URL,_ flag:MediaWork.Cancellation) throws {
        let track = source.streams[stream],range = source.range(track)
        let begin = range.start.seconds
        let fmt = [AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:48000,AVNumberOfChannelsKey:2,
                   AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsBigEndianKey:false,
                   AVLinearPCMIsNonInterleaved:false] as [String:Any]
        let writer = try AVAudioFile(forWriting:url,settings:fmt,commonFormat:.pcmFormatFloat32,interleaved:false)
        let capacity = 48000*8
        guard let out = AVAudioPCMBuffer(pcmFormat:writer.processingFormat,frameCapacity:AVAudioFrameCount(capacity)),
              let channels = out.floatChannelData else { throw StudioError("逆再生のバッファを用意できません。") }
        // Read a little extra on either side of each block so compressed media
        // can warm up the decoder. Presentation timestamps trim the overlap.
        var hi = last,received = 0
        while hi > first {
            try flag.check()
            let lo = max(first,hi-Int64(capacity)),count = Int(hi-lo)
            out.frameLength = AVAudioFrameCount(count)
            for j in 0..<2 { channels[j].update(repeating:0,count:count) }
            let a = max(0,Double(lo)/48000-0.15),b = min(range.duration.seconds,Double(hi)/48000+0.15)
            if b > a {
                let reader = try AVAssetReader(asset:source.asset)
                let input = AVAssetReaderTrackOutput(track:track,outputSettings:fmt)
                input.alwaysCopiesSampleData = false
                guard reader.canAdd(input) else { throw StudioError("逆再生用の音声を復号できません。") }
                reader.add(input)
                reader.timeRange = CMTimeRange(start:CMTime(seconds:begin+a,preferredTimescale:48000),
                                               end:CMTime(seconds:begin+b,preferredTimescale:48000))
                guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
                defer { if reader.status == .reading { reader.cancelReading() } }
                while let sample = input.copyNextSampleBuffer() {
                    try flag.check()
                    guard let data = sample.dataBuffer else { continue }
                    let stamp = sample.presentationTimeStamp.seconds-begin
                    guard stamp.isFinite,abs(stamp) < 1e10 else { throw CocoaError(.fileReadCorruptFile) }
                    let index = Int64((stamp*48000).rounded())
                    try data.withUnsafeMutableBytes { bytes in
                        let f = bytes.bindMemory(to:Float.self)
                        let start = max(0,Int(lo-index)),end = min(f.count/2,Int(hi-index))
                        guard end > start else { return }
                        for i in start..<end {
                            let j = Int(hi-index)-1-i
                            channels[0][j] = f[2*i];channels[1][j] = f[2*i+1]
                        }
                        received += end-start
                    }
                }
                if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
            }
            try writer.write(from:out)
            hi = lo
        }
        guard received > 0 || Double(first)/48000 >= range.duration.seconds else { throw StudioError("逆再生用の音声が空です。") }
    }
}
