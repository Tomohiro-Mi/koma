import AVFoundation
import CoreImage
import Foundation
import ImageIO
import KomaCore
import UniformTypeIdentifiers

public struct ExportSettings: Equatable, Sendable {
    public enum Format: String, CaseIterable, Identifiable, Sendable {
        case h264, hevc, prores, gif, audio
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .h264: "MP4（どこでも再生できる）"
            case .hevc: "MP4 HEVC（小さく高画質）"
            case .prores: "ProRes 422（編集用）"
            case .gif: "アニメーション GIF"
            case .audio: "音だけ（M4A）"
            }
        }
        public var fileExtension: String { switch self { case .h264, .hevc: "mp4"; case .prores: "mov"; case .gif: "gif"; case .audio: "m4a" } }
    }
    public enum Quality: String, CaseIterable, Sendable {
        case light, high, best
        public var label: String { switch self { case .light: "軽め"; case .high: "きれい"; case .best: "最高" } }
        var bits: Double { switch self { case .light: 0.075; case .high: 0.15; case .best: 0.28 } }
    }
    public var format: Format = .h264
    /// 短い辺の長さ。0 ならプロジェクトのまま。
    public var shortSide = 1080
    /// 0 ならプロジェクトのまま
    public var fps = 0
    public var quality: Quality = .high
    /// 配信向けに全体の音の大きさをそろえる
    public var evensLoudness = true
    /// 書き出す範囲（フレーム）。nil なら全体。
    public var range: Range<Int>?
    public init() {}

    public func size(for s: ProjectSettings) -> CGSize {
        let short = Double(min(s.width, s.height)), k = shortSide == 0 ? 1 : Double(shortSide) / max(1, short)
        func even(_ v: Double) -> Double { (v * k / 2).rounded() * 2 }
        return CGSize(width: even(Double(s.width)), height: even(Double(s.height)))
    }
    public func bitRate(for s: ProjectSettings) -> Int {
        let z = size(for: s), rate = Double(fps == 0 ? s.fps : fps)
        return Int(z.width * z.height * (30 + (rate - 30) * 0.6) * quality.bits * (format == .hevc ? 0.6 : 1))
    }
    /// 出来上がりの大きさの目安（バイト）
    public func estimatedBytes(_ p: Project) -> Int? {
        let d = Double(range?.count ?? p.duration) / Double(p.fps)
        switch format {
        case .h264, .hevc: return Int(Double(bitRate(for: p.settings) + 256_000) / 8 * d)
        case .prores: let z = size(for: p.settings); return Int(z.width * z.height * 30 * 2.36 / 8 * d)
        case .audio: return Int(256_000 / 8 * d)
        case .gif: return nil
        }
    }
}

public enum ExportError: LocalizedError {
    case cancelled, empty, failed(String)
    public var errorDescription: String? {
        switch self {
        case .cancelled: "書き出しを中止しました"
        case .empty: "タイムラインに何もありません"
        case .failed(let s): "書き出せませんでした。\(s)"
        }
    }
}

public final class Exporter: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var preparing: Task<Void, Never>?
    public init() {}
    public func cancel() { lock.lock(); stopped = true; let p = preparing; lock.unlock(); p?.cancel() }
    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// 途中で失敗しても、書き出し先に作りかけのファイルを残さない
    public func run(_ project: Project, _ settings: ExportSettings, to url: URL, note: (@Sendable (String) -> Void)? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard project.duration > 0 else { throw ExportError.empty }
        await CompositionBuilder.prepare(project, progress: note)
        let refining = Task { await Refiner.run(project, soundOnly: settings.format == .audio, progress: note) }
        lock.withLock { preparing = refining }
        await withTaskCancellationHandler { await refining.value } onCancel: { cancel() }
        if isStopped { throw ExportError.cancelled }
        note?("")
        let built = CompositionBuilder.build(project)
        let plan = RenderPlan(project)
        let temp = CacheFolder.folder("export").appendingPathComponent(UUID().uuidString + "." + settings.format.fileExtension)
        defer { try? FileManager.default.removeItem(at: temp) }
        let work = Task.detached(priority: .userInitiated) { [self] in
            switch settings.format {
            case .gif: try gif(project, built, plan, settings, temp, progress)
            default: try movie(project, built, plan, settings, temp, progress)
            }
        }
        try await withTaskCancellationHandler { try await work.value } onCancel: { cancel() }
        if isStopped { throw ExportError.cancelled }
        if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: temp) } else { try FileManager.default.moveItem(at: temp, to: url) }
        progress(1)
    }

    private func range(_ p: Project, _ s: ExportSettings) -> CMTimeRange {
        let r = (s.range ?? 0..<p.duration).clamped(to: 0..<p.duration), scale = CMTimeScale(p.fps)
        return CMTimeRange(start: CMTime(value: CMTimeValue(r.lowerBound), timescale: scale), duration: CMTime(value: CMTimeValue(max(1, r.count)), timescale: scale))
    }

    private func videoReader(_ built: BuiltTimeline, _ plan: RenderPlan, size: CGSize, fps: Int, range: CMTimeRange) throws -> (AVAssetReader, AVAssetReaderVideoCompositionOutput) {
        let reader = try AVAssetReader(asset: built.composition)
        let out = AVAssetReaderVideoCompositionOutput(videoTracks: built.composition.tracks(withMediaType: .video), videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        out.alwaysCopiesSampleData = false
        out.videoComposition = built.videoComposition(plan, size: size, fps: fps)
        reader.add(out)
        reader.timeRange = range
        guard reader.startReading() else { throw ExportError.failed(reader.error?.localizedDescription ?? "") }
        return (reader, out)
    }

    private func audioReader(_ built: BuiltTimeline, _ range: CMTimeRange) throws -> (AVAssetReader, AVAssetReaderAudioMixOutput)? {
        let tracks = built.composition.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let reader = try AVAssetReader(asset: built.composition)
        let out = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        out.audioMix = built.audioMix
        out.audioTimePitchAlgorithm = .spectral
        reader.add(out)
        reader.timeRange = range
        guard reader.startReading() else { throw ExportError.failed(reader.error?.localizedDescription ?? "") }
        return (reader, out)
    }

    /// 先に全体を通して測り、かける倍率を決める
    private func loudnessGain(_ built: BuiltTimeline, _ range: CMTimeRange) throws -> Float {
        guard let (_, out) = try audioReader(built, range) else { return 1 }
        var meter = LoudnessMeter()
        while let s = out.copyNextSampleBuffer() {
            if isStopped { throw ExportError.cancelled }
            try? s.dataBuffer?.withUnsafeMutableBytes { meter.add(UnsafeBufferPointer($0.bindMemory(to: Float.self))) }
        }
        let now = meter.integrated
        return now < -50 ? 1 : Float(pow(10, ((-14 - now).clamped(to: -14...12)) / 20))
    }

    private func movie(_ project: Project, _ built: BuiltTimeline, _ plan: RenderPlan, _ settings: ExportSettings, _ url: URL, _ progress: @escaping @Sendable (Double) -> Void) throws {
        let range = range(project, settings), size = settings.size(for: project.settings), fps = settings.fps == 0 ? project.fps : settings.fps
        let hasVideo = settings.format != .audio
        let type: AVFileType = switch settings.format { case .prores: .mov; case .audio: .m4a; default: .mp4 }
        let gain = settings.evensLoudness ? try loudnessGain(built, range) : 1
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        writer.shouldOptimizeForNetworkUse = true
        var jobs: [Job] = []

        if hasVideo {
            let color = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
            var v: [String: Any] = [AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height), AVVideoColorPropertiesKey: color]
            switch settings.format {
            case .prores: v[AVVideoCodecKey] = AVVideoCodecType.proRes422
            default:
                v[AVVideoCodecKey] = settings.format == .hevc ? AVVideoCodecType.hevc : .h264
                var c: [String: Any] = [AVVideoAverageBitRateKey: settings.bitRate(for: project.settings), AVVideoMaxKeyFrameIntervalDurationKey: 2, AVVideoExpectedSourceFrameRateKey: fps]
                if settings.format == .h264 { c[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel; c[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC }
                v[AVVideoCompressionPropertiesKey] = c
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: v)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw ExportError.failed("この大きさでは書き出せません") }
            writer.add(input)
            let (reader, out) = try videoReader(built, plan, size: size, fps: fps, range: range)
            let start = range.start.seconds, total = range.duration.seconds
            jobs.append(Job(input: input, reader: reader, label: "video") {
                guard let s = out.copyNextSampleBuffer() else { return nil }
                progress(min(0.99, (s.presentationTimeStamp.seconds - start) / total))
                return s
            })
        }
        if let (reader, out) = try audioReader(built, range) {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings.format == .prores
                ? [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
                : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            var limiter = Limiter()
            jobs.append(Job(input: input, reader: reader, label: "audio") {
                guard let s = out.copyNextSampleBuffer() else { return nil }
                try? s.dataBuffer?.withUnsafeMutableBytes { limiter.run(UnsafeMutableBufferPointer(rebasing: $0.bindMemory(to: Float.self)[...]), amount: gain) }
                return s
            })
        } else if !hasVideo { throw ExportError.failed("音の入ったクリップがありません") }

        guard writer.startWriting() else { throw ExportError.failed(writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: range.start)
        let group = DispatchGroup()
        for job in jobs {
            group.enter()
            job.input.requestMediaDataWhenReady(on: job.queue) { [self] in
                while job.input.isReadyForMoreMediaData, !job.done {
                    let ok: Bool = autoreleasepool {
                        guard !isStopped, writer.status == .writing, let s = job.next() else { return false }
                        return job.input.append(s)
                    }
                    if !ok { job.done = true; job.input.markAsFinished(); group.leave() }
                }
            }
        }
        group.wait()
        if isStopped { jobs.forEach { $0.reader.cancelReading() }; writer.cancelWriting(); throw ExportError.cancelled }
        if let bad = jobs.first(where: { $0.reader.status == .failed }) { writer.cancelWriting(); throw ExportError.failed(bad.reader.error?.localizedDescription ?? "素材を読めませんでした") }
        writer.endSession(atSourceTime: range.end)
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        guard writer.status == .completed else { throw ExportError.failed(writer.error?.localizedDescription ?? "") }
    }

    private final class Job: @unchecked Sendable {
        let input: AVAssetWriterInput, reader: AVAssetReader, queue: DispatchQueue, next: () -> CMSampleBuffer?
        var done = false
        init(input: AVAssetWriterInput, reader: AVAssetReader, label: String, next: @escaping () -> CMSampleBuffer?) {
            self.input = input; self.reader = reader; self.next = next; queue = DispatchQueue(label: "koma.export." + label, qos: .userInitiated)
        }
    }

    private func gif(_ project: Project, _ built: BuiltTimeline, _ plan: RenderPlan, _ settings: ExportSettings, _ url: URL, _ progress: @escaping @Sendable (Double) -> Void) throws {
        var s = settings; s.shortSide = min(settings.shortSide == 0 ? 480 : settings.shortSide, 540)
        let fps = settings.fps == 0 ? 15 : min(settings.fps, 25), range = range(project, settings)
        let (_, out) = try videoReader(built, plan, size: s.size(for: project.settings), fps: fps, range: range)
        let count = max(1, Int((range.duration.seconds * Double(fps)).rounded()))
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else { throw ExportError.failed("GIF を作れません") }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        var n = 0
        while n < count, let sample = out.copyNextSampleBuffer() {
            if isStopped { throw ExportError.cancelled }
            autoreleasepool {
                guard let b = sample.imageBuffer, let cg = FrameRenderer.shared.cgImage(CIImage(cvPixelBuffer: b), size: s.size(for: project.settings)) else { return }
                CGImageDestinationAddImage(d, cg, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 1 / Double(fps), kCGImagePropertyGIFDelayTime: 1 / Double(fps)]] as CFDictionary)
            }
            n += 1; progress(min(0.95, Double(n) / Double(count)))
        }
        guard CGImageDestinationFinalize(d) else { throw ExportError.failed("GIF を保存できません") }
    }

    // MARK: 静止画

    /// 1コマを画像にする
    public static func still(_ project: Project, frame: Int, size: CGSize? = nil) async throws -> CGImage {
        // 絵だけでよいので、音の準備は待たない（映像より後ろの、音だけの部分は除く）
        var silent = project
        for i in silent.tracks.indices where silent.tracks[i].kind == .audio { silent.tracks[i].clips = [] }
        let project = frame < silent.duration ? silent : project
        await CompositionBuilder.prepare(project)
        await Refiner.run(project, near: frame)
        let built = CompositionBuilder.build(project), size = size ?? project.settings.size
        let g = AVAssetImageGenerator(asset: built.composition)
        g.videoComposition = built.videoComposition(RenderPlan(project), size: size)
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        return try await g.image(at: CMTime(value: CMTimeValue(frame.clamped(to: 0...max(0, project.duration - 1))), timescale: CMTimeScale(project.fps))).image
    }

    /// 音だけを読み出す（48kHz ステレオの連続した標本）
    public static func mixdown(_ project: Project) async throws -> [Float] {
        await CompositionBuilder.prepare(project)
        await Refiner.run(project, soundOnly: true)
        let built = CompositionBuilder.build(project)
        guard let (_, out) = try Exporter().audioReader(built, CMTimeRange(start: .zero, duration: built.time)) else { return [] }
        var all: [Float] = []
        while let s = out.copyNextSampleBuffer() { try? s.dataBuffer?.withUnsafeMutableBytes { all.append(contentsOf: UnsafeBufferPointer($0.bindMemory(to: Float.self))) } }
        return all
    }
}
