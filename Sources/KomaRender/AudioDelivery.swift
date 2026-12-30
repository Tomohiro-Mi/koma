import AVFoundation
import Foundation
import KomaCore

public struct MixReport: Sendable, Equatable {
    public let lufs: Double?
    public let leftPeak: Double?
    public let rightPeak: Double?
    public let truePeak, rangeLU, maxShortTerm:Double?
    public let frames: Int
}

/// 書き出しと同じ音声ミックスを 48 kHz で読み出す。部分書き出しの起点、レーン前後の無音をすべてのファイルで揃える。
public enum AudioDelivery {
    public static let sampleRate = 48000

    static func prepare(_ p: Project, _ wanted: Range<Int>?) async throws -> CMTimeRange {
        let r = (wanted ?? 0..<p.duration).clamped(to: 0..<p.duration)
        guard !r.isEmpty else { throw ExportError.empty }
        guard !p.soundingRoles.isEmpty else { throw ExportError.failed("再生できる音がありません。ミュートとソロを確認してください。") }
        try Task.checkCancellation()
        var settings = ExportSettings()
        settings.format = .audio; settings.range = r
        // 全体の音源があれば、範囲内が無音でも長さをそろえて渡す。
        let inspection = ExportInspection(p, settings, allowSilence: true)
        if let issue = inspection.issue { throw ExportError.failed(issue) }
        let failed = await CompositionBuilder.prepare(p)
        if let m = failed.first(where: { inspection.required.contains($0.id) }) { throw ExportError.failed("「\(m.name)」の音声を開けません。") }
        try CompositionBuilder.validateSound(p,range:r)
        await Refiner.run(p, soundOnly: true)
        try Task.checkCancellation()
        return CMTimeRange(start: p.fps.time(r.lowerBound),
                           end: p.fps.time(r.upperBound))
    }

    static func samples(_ time: CMTime) -> Int {
        Int(CMTimeConvertScale(time, timescale: CMTimeScale(sampleRate), method: .roundHalfAwayFromZero).value)
    }

    static func stream(_ timeline: BuiltTimeline, range: CMTimeRange, flag: MediaWork.Cancellation, progress: @Sendable (Double) -> Void,
                               _ accept: (UnsafeBufferPointer<Float>) throws -> Void) throws {
        let total = samples(range.duration)
        guard let (reader, output) = try Exporter().audioReader(timeline, range) else { throw ExportError.failed("音声を読み出せません。") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let silence = [Float](repeating: 0, count: 8192 * 2)
        var cursor = 0, reported = -1
        func report() {
            let mark = cursor * 200 / max(1, total)
            if reported != mark { reported = mark; progress(Double(cursor) / Double(max(1, total))) }
        }
        func pad(until frame: Int) throws {
            while cursor < min(frame, total) {
                try flag.check()
                let n = min(8192, min(frame, total) - cursor)
                try silence.withUnsafeBufferPointer { try accept(UnsafeBufferPointer(rebasing: $0.prefix(2*n))) }
                cursor += n; report()
            }
        }
        while cursor < total, let block = output.copyNextSampleBuffer() {
            try flag.check()
            let pts = block.presentationTimeStamp
            let start = pts.isNumeric ? samples(pts-range.start) : cursor
            try pad(until: start)
            guard let buffer = block.dataBuffer else { throw ExportError.failed("音声データに欠損があります。") }
            try buffer.withUnsafeMutableBytes { raw in
                let s = raw.bindMemory(to: Float.self)
                let drop = max(0, cursor-start)
                let count = min(s.count / 2 - drop, total-cursor)
                guard count > 0 else { return }
                try accept(UnsafeBufferPointer(rebasing: s[drop*2..<(drop+count)*2]))
                cursor += count
            }
            report()
        }
        if reader.status == .failed { throw reader.error ?? ExportError.failed("音声を読み出せません。") }
        try pad(until: total)
    }

    public static func measure(_ p: Project, range: Range<Int>? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> MixReport {
        let p = p.renderTimeline
        let r = try await prepare(p, range)
        return try await MediaWork.perform { flag in
            try measureSamples(p, r, flag, progress)
        }
    }

    private static func measureSamples(_ p: Project, _ r: CMTimeRange, _ flag: MediaWork.Cancellation, _ progress: @Sendable (Double) -> Void) throws -> MixReport {
        var meter = LoudnessMeter(), tp = TruePeakMeter()
        var left: Float = 0, right: Float = 0
        try stream(CompositionBuilder.build(p), range: r, flag: flag, progress: progress) { samples in
            meter.add(samples); tp.add(samples)
            var i = 0
            while i+1 < samples.count {
                left = max(left, abs(samples[i])); right = max(right, abs(samples[i+1])); i += 2
            }
        }
        func db(_ peak: Float) -> Double? { peak > 0 ? 20*log10(Double(peak)) : nil }
        let loudness = meter.integrated
        return MixReport(lufs: loudness > -70 ? loudness : nil, leftPeak: db(left), rightPeak: db(right), truePeak:tp.finish(),rangeLU:meter.rangeLU,maxShortTerm:meter.maxShortTerm, frames: samples(r.duration))
    }

    /// 指定先は新しいフォルダー。成功するまで一時フォルダー内で書き、同名の作業は上書きしない。
    @discardableResult
    public static func stems(_ p: Project, to folder: URL, range: Range<Int>? = nil,
                             progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [URL] {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: folder.path) else { throw CocoaError(.fileWriteFileExists) }
        let p = p.renderTimeline
        let r = try await prepare(p, range)
        guard samples(r.duration) < (Int(UInt32.max)-1024)/8 else {
            throw ExportError.failed("WAV が 4 GB を超えます。範囲を 3 時間以内に分けてください。")
        }
        let tmp = folder.deletingLastPathComponent().appendingPathComponent(".koma-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: tmp) }
        let roles = p.soundingRoles
        var files = [URL]()
        for (index, role) in roles.enumerated() {
            try Task.checkCancellation()
            let name = role.rawValue + ".wav"
            try await MediaWork.perform { flag in
                let timeline = CompositionBuilder.build(p, stem: role)
                try write(timeline, r, tmp.appendingPathComponent(name), flag) { v in progress((Double(index) + v) / Double(roles.count)) }
            }
            files.append(folder.appendingPathComponent(name))
        }
        try Task.checkCancellation()
        try fm.moveItem(at: tmp, to: folder)
        return files
    }

    static func write(_ timeline: BuiltTimeline, _ range: CMTimeRange, _ url: URL, _ flag: MediaWork.Cancellation, progress: @Sendable (Double) -> Void) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
                                      AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                                      AVLinearPCMIsNonInterleaved: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
        defer { file.close() }
        guard let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192), let ptr = pcm.floatChannelData?[0]
        else { throw ExportError.failed("WAV の準備に失敗しました。") }
        try stream(timeline, range: range, flag: flag, progress: progress) { s in
            guard let source = s.baseAddress else { return }
            var offset = 0
            while offset < s.count {
                let n = min(s.count-offset, Int(pcm.frameCapacity)*2)
                pcm.frameLength = AVAudioFrameCount(n/2)
                ptr.update(from: source + offset, count: n)
                try file.write(from: pcm)
                offset += n
            }
        }
    }
}
