import AVFoundation
import Foundation
import KomaCore

/// 声を聞き取りやすくした音のファイルを作る。雑音を減らす処理は macOS に入っている声の分離を使い、外には送らない。
enum VoiceCleaner {
    static let rate = 48000.0
    static func key(_ path: String, _ r: ClosedRange<Double>, _ v: VoiceCare, stream:Int = 0) -> String {
        "voice:\(stream):\(path)#\(r.lowerBound)-\(r.upperBound)n\(Int((v.noise * 100).rounded()))c\(Int((v.clarity * 100).rounded()))"
    }

    /// 端を少し動かしただけで作り直さずに済むよう、1分刻みに広げた範囲
    static func range(_ c: Clip, _ m: MediaItem, _ visible: Range<Int>, _ fps: FrameRate) -> ClosedRange<Double> {
        let delta = c.audio.patch.seconds * Double(fps)
        let range = c.sourceWindow((visible.lowerBound-Int(ceil(delta)))..<(visible.upperBound-Int(floor(delta))),fps:fps)
        let a = range.lowerBound,b = range.upperBound
        let lo = max(0, (min(a, b) / 60).rounded(.down) * 60), hi = min(m.duration, (max(a, b) / 60).rounded(.up) * 60)
        return lo...max(lo + 0.1, hi)
    }

    static func file(_ path: String, _ r: ClosedRange<Double>, _ care: VoiceCare, stream: Int = 0, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let url = CacheFolder.folder("voice-v1").appendingPathComponent(CacheFolder.key(CacheFolder.stamp(path) + key(path, r, care, stream:stream)) + ".m4a")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let e = await AssetStore.shared.load(path), e.streams.indices.contains(stream) else { throw CocoaError(.fileReadUnknown) }
        let track = e.streams[stream]
        let format = try await track.load(.formatDescriptions).first?.audioStreamBasicDescription
        let channels = (format?.mChannelsPerFrame ?? 1) >= 2 ? 2 : 1
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".m4a")
        try await MediaWork.perform { flag in
            defer { try? FileManager.default.removeItem(at: temp) }
            try render(e, track, r, care, channels, to: temp, flag, progress)
            try flag.check()
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        }
        return url
    }

    private static func render(_ e: AssetStore.Entry, _ track: AVAssetTrack, _ r: ClosedRange<Double>, _ care: VoiceCare, _ channels: Int, to url: URL, _ flag: MediaWork.Cancellation, _ progress: (Double) -> Void) throws {
        let source = try Source(e, track, r, channels), total = Int(((r.upperBound - r.lowerBound) * rate).rounded())
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels))!
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitDepthHintKey: 16], commonFormat: .pcmFormatFloat32, interleaved: false)
        let isolator = care.noise >= 0.005 ? try Isolator(source, format) : nil
        var polish = Polish(care.clarity, channels), done = 0, shown = 0.0
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        while done < total {
            try flag.check()
            let n = min(4096, total - done)
            if let isolator { try isolator.next(n, into: buffer, wet: Float(care.noise)) } else { source.read(n, into: buffer.floatChannelData!); buffer.frameLength = AVAudioFrameCount(n) }
            polish.run(buffer.floatChannelData!, n)
            try file.write(from: buffer)
            done += n
            let p = Double(done) / Double(total); if p - shown > 0.02 { shown = p; progress(p) }
        }
        if let error = source.failure { throw error }
    }

    /// 決まった数ずつ順に読む。終わりから先は無音を返す。
    private final class Source {
        private let reader: AVAssetReader, out: AVAssetReaderTrackOutput, channels: Int
        private var rest: [Float] = [], at = 0, isOver = false
        var failure: Error? { reader.status == .failed ? reader.error ?? CocoaError(.fileReadUnknown) : nil }
        init(_ e: AssetStore.Entry, _ track: AVAssetTrack, _ r: ClosedRange<Double>, _ channels: Int) throws {
            self.channels = channels
            reader = try AVAssetReader(asset: e.asset)
            out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(out)
            reader.timeRange = CMTimeRange(start: e.range(track).start + CMTime(seconds: r.lowerBound, preferredTimescale: 48000), duration: CMTime(seconds: r.upperBound - r.lowerBound, preferredTimescale: 48000))
            guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        }
        func read(_ n: Int, into to: UnsafePointer<UnsafeMutablePointer<Float>>) {
            while rest.count - at < n * channels, !isOver {
                guard let s = out.copyNextSampleBuffer() else { isOver = true; break }
                if at > 0 { rest.removeFirst(at); at = 0 }
                try? s.dataBuffer?.withUnsafeMutableBytes { rest.append(contentsOf: UnsafeBufferPointer($0.bindMemory(to: Float.self))) }
            }
            let have = min(n, (rest.count - at) / channels)
            for c in 0..<channels { for i in 0..<n { to[c][i] = i < have ? rest[at + i * channels + c] : 0 } }
            at += have * channels
        }
    }

    /// 声だけを取り出す。処理の遅れを差し引き、元の音と時刻をそろえてから混ぜる。
    private final class Isolator {
        private let engine = AVAudioEngine(), source: Source, scratch: AVAudioPCMBuffer, input: AVAudioPCMBuffer
        private var dry: [[Float]], skip: Int
        init(_ source: Source, _ format: AVAudioFormat) throws {
            self.source = source
            scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!; input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)!
            dry = Array(repeating: [], count: Int(format.channelCount))
            let unit = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
            engine.attach(unit)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
            skip = 0
            AudioUnitSetParameter(unit.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), kAudioUnitScope_Global, 0, 100, 0)
            AudioUnitSetParameter(unit.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_SoundToIsolate), kAudioUnitScope_Global, 0, Float(kAUSoundIsolationSoundType_HighQualityVoice), 0)
            let ok = engine.inputNode.setManualRenderingInputPCMFormat(format) { [unowned self] n in
                self.source.read(Int(n), into: self.input.floatChannelData!); self.input.frameLength = n
                for c in self.dry.indices { self.dry[c].append(contentsOf: UnsafeBufferPointer(start: self.input.floatChannelData![c], count: Int(n))) }
                return self.input.audioBufferList
            }
            guard ok else { throw CocoaError(.featureUnsupported) }
            engine.connect(engine.inputNode, to: unit, format: format); engine.connect(unit, to: engine.mainMixerNode, format: format)
            try engine.start()
            skip = Int((unit.auAudioUnit.latency * rate).rounded())
        }
        private func pull(_ n: Int) throws { guard try engine.renderOffline(AVAudioFrameCount(n), to: scratch) == .success else { throw CocoaError(.featureUnsupported) } }
        func next(_ n: Int, into to: AVAudioPCMBuffer, wet: Float) throws {
            while skip > 0 { let k = min(4096, skip); try pull(k); skip -= k }
            try pull(n)
            for c in dry.indices {
                let w = scratch.floatChannelData![c], o = to.floatChannelData![c]
                dry[c].withUnsafeBufferPointer { d in for i in 0..<n { o[i] = w[i] * wet + d[i] * (1 - wet) } }
                dry[c].removeFirst(n)
            }
            to.frameLength = AVAudioFrameCount(n)
        }
    }
}

/// 低いうなりを切り、こもりを取って輪郭を立て、大小の差をならす
struct Polish {
    private var filters: [[Biquad]]
    private let amount: Double, ratio: Double, makeup: Double
    private var level = 0.0
    private let attack = 1 - exp(-1 / (0.004 * 48000.0)), release = 1 - exp(-1 / (0.14 * 48000.0))
    private static let threshold = -26.0

    init(_ amount: Double, _ channels: Int) {
        self.amount = amount
        ratio = 1 + 2 * amount
        makeup = -Self.threshold * (1 - 1 / ratio) * 0.45
        let chain = [Biquad.highPass(70 + 40 * amount), .peak(260, -3.5 * amount, 0.9), .peak(3200, 5 * amount, 0.8)]
        filters = Array(repeating: chain, count: channels)
    }
    mutating func run(_ s: UnsafePointer<UnsafeMutablePointer<Float>>, _ n: Int) {
        guard amount >= 0.005 else { return }
        for i in 0..<n {
            var peak = 0.0
            for c in filters.indices {
                var x = Double(s[c][i])
                for k in 0..<3 { x = filters[c][k].run(x) }
                s[c][i] = Float(x); peak = max(peak, abs(x))
            }
            level += (peak - level) * (peak > level ? attack : release)
            let over = max(0, 20 * log10(max(1e-6, level)) - Self.threshold)
            let gain = pow(10, (makeup - over * (1 - 1 / ratio)) / 20)
            // 出だしの大きな音で割れないよう、上限の手前からなめらかに丸める
            for c in filters.indices { let y = Double(s[c][i]) * gain, a = abs(y); s[c][i] = Float(a < 0.8 ? y : (y < 0 ? -1 : 1) * (0.8 + 0.18 * tanh((a - 0.8) / 0.18))) }
        }
    }
}

/// クリップごとの音の大きさを測り、そろえるための倍率を求める
public enum LevelMatcher {
    /// 話し声として聞きやすい大きさ（LUFS）
    static let target = -18.0
    /// 倍率。上げすぎると背景の雑音が目立ち、山の頭も割れるので、そこで止める。
    static func gain(loudness: Double, peak: Double) -> Double? {
        guard loudness > -55, peak > 0.0005 else { return nil }
        return min(pow(10, (target - loudness) / 20), 4, max(1, 1 / peak)).clamped(to: 0.1...4)
    }
    /// 音が小さすぎて測れないクリップは返さない
    public static func match(_ p: Project, ids: Set<UUID>, progress: @escaping @Sendable (Double) -> Void) async -> [UUID: Double] {
        let clips = p.tracks.flatMap(\.clips).filter { ids.contains($0.id) && p.mediaItem(for: $0)?.hasAudio == true && !$0.isReversed && !$0.isFrozen && !$0.audio.isMuted }
        var out: [UUID: Double] = [:]
        for (i, c) in clips.enumerated() {
            if Task.isCancelled { break }
            progress(Double(i) / Double(clips.count))
            if let m = p.mediaItem(for: c), let (l, peak) = await measure(c, m, p.fps), let g = gain(loudness: l, peak: peak) { out[c.id] = g }
        }
        return out
    }
    static func measure(_ clip: Clip, _ m: MediaItem, _ fps: FrameRate) async -> (Double, Double)? {
        var c = clip
        c.start = 0; c.keyframes = [:]; c.transition = nil; c.isEnabled = true
        c.audio.volume = 1; c.audio.level = nil; c.audio.fadeIn = 0; c.audio.fadeOut = 0; c.audio.role = .voice; c.audio.ducksMusic = false
        var p = Project(name: "", settings: ProjectSettings(width: 320, height: 180, fps: fps))
        p.media = [m]; p.tracks = [Track(kind: .video, name: ""), Track(kind: .audio, name: "")]; p.tracks[1].clips = [c]
        guard let s = try? await Exporter.mixdown(p), !s.isEmpty else { return nil }
        return await Task.detached { var k = LoudnessMeter(); s.withUnsafeBufferPointer { k.add($0) }; return (k.integrated, Double(k.peak)) }.value
    }
}
