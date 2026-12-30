import AVFoundation
import Foundation
import KomaCore

/// 先頭 75 秒の音の強弱を照合する。同期点を一つに絞れない場合は推測で動かさない。
public enum CameraSync {
    public struct Match: Equatable, Sendable {
        public let offset: Int
        public let correlation: Double
    }
    private static let rate = 100
    private static let maxLag = 15 * rate
    private static let limit = 75 * rate

    public static func analyze(_ group: Multicam) async -> [Int: Match] {
        guard let ref = await energy(group.cameras[0]) else { return [:] }
        var matches = [Int: Match]()
        for i in group.cameras.indices.dropFirst() {
            if Task.isCancelled { break }
            if let second = await energy(group.cameras[i]), let match = align(ref, second, fps: group.fps) {
                matches[i] = match
            }
        }
        return matches
    }

    /// 各ブロックの表示時刻を使う。録画開始と録音開始に差があっても先頭の無音を残す。
    static func energy(_ camera: MediaItem) async -> [Double]? {
        guard camera.hasAudio, let entry = await AssetStore.shared.load(camera.path), let audio = entry.audio else { return nil }
        return try? await MediaWork.perform { flag -> [Double]? in
            let reader = try AVAssetReader(asset: entry.asset)
            reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(value: CMTimeValue(limit), timescale: CMTimeScale(rate)))
            let output = AVAssetReaderTrackOutput(track: audio, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8000.0, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
            ])
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            guard reader.startReading() else { return nil }
            defer { if reader.status == .reading { reader.cancelReading() } }
            var peaks = Array(repeating: 0.0, count: limit), used = 0
            while let block = output.copyNextSampleBuffer() {
                try flag.check()
                guard let data = block.dataBuffer, block.presentationTimeStamp.isNumeric else { return nil }
                let first = Int((block.presentationTimeStamp.seconds * 8000).rounded())
                try data.withUnsafeMutableBytes { bytes in
                    let samples = bytes.bindMemory(to: Float.self)
                    for i in samples.indices where first+i >= 0 {
                        let n = (first+i)/80
                        if n >= limit { break }
                        peaks[n] += Double(samples[i]*samples[i])
                    }
                    used = max(used, min(limit, (first+samples.count)/80))
                }
            }
            guard reader.status != .failed else { return nil }
            return peaks.prefix(used).map { sqrt($0/80) }
        }
    }

    /// 10 ms ごとの音量を対数にして、ゲインが違う録音を比較する。無音、定常音、周期的な一致は除く。
    static func align(_ reference: [Double], _ other: [Double], fps: FrameRate) -> Match? {
        func normalize(_ raw: [Double]) -> [Double]? {
            let v = raw.prefix(limit)
            guard v.count >= 200, v.allSatisfy({ $0.isFinite && $0 >= 0 }), let peak = v.max(), peak > 0.001 else { return nil }
            let a = v.map { log1p(80 * $0 / peak) }
            let mean = a.reduce(0, +)/Double(a.count)
            guard a.reduce(0, { $0 + ($1-mean)*($1-mean) }) > 0.03*Double(a.count) else { return nil }
            return a
        }
        guard let a = normalize(reference), let b = normalize(other) else { return nil }
        let required = max(200, min(600, min(a.count, b.count)/2))
        let minD = max(-maxLag, required-b.count), maxD = min(maxLag, a.count-required)
        var scores = [(lag: Int, score: Double)]()
        for d in minD...maxD {
            if Task.isCancelled { return nil }
            let lo = max(0, d), hi = min(a.count, b.count+d), n = Double(hi-lo)
            var ax = 0.0, bx = 0.0, aa = 0.0, bb = 0.0, ab = 0.0
            for i in lo..<hi {
                let x = a[i], y = b[i-d]
                ax += x; bx += y; aa += x*x; bb += y*y; ab += x*y
            }
            let va = aa-ax*ax/n, vb = bb-bx*bx/n
            guard va > n*0.03, vb > n*0.03 else { continue }
            scores.append((d, (ab-ax*bx/n) / sqrt(va*vb)))
        }
        guard let best = scores.max(by: { $0.score < $1.score }), best.score >= 0.62,
              !scores.contains(where: { abs($0.lag-best.lag) >= 15 && $0.score > best.score-0.08 }) else { return nil }
        return Match(offset: Int((Double(best.lag)*Double(fps)/Double(rate)).rounded()), correlation: min(best.score, 1))
    }
}
