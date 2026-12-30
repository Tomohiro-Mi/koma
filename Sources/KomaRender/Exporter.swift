import AVFoundation
import CoreImage
import Foundation
import ImageIO
import KomaCore
import UniformTypeIdentifiers
import VideoToolbox

public struct ExportSettings: Codable, Equatable, Sendable {
    public enum Format: String, CaseIterable, Identifiable, Codable, Sendable {
        case h264, hevc, prores, alpha, gif, audio
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .h264: "MP4（どこでも再生できる）"
            case .hevc: "MP4 HEVC（小さく高画質）"
            case .prores: "ProRes（編集・マスター用）"
            case .alpha: "HEVC 透過（MOV）"
            case .gif: "アニメーション GIF"
            case .audio: "音だけ（M4A）"
            }
        }
        public var fileExtension: String { switch self { case .h264, .hevc: "mp4"; case .prores, .alpha: "mov"; case .gif: "gif"; case .audio: "m4a" } }
    }
    public enum Quality: String, CaseIterable, Codable, Sendable {
        case light, high, best
        public var label: String { switch self { case .light: "軽め"; case .high: "きれい"; case .best: "最高" } }
        var bits: Double { switch self { case .light: 0.075; case .high: 0.15; case .best: 0.28 } }
    }
    public var format: Format = .h264
    public var signal:VideoSignal = .standard
    public var transparent = false
    public var stamp:ReviewStamp?
    public var kilobits:Int?
    public var keySeconds:Double?
    public var proRes:ProResFlavor = .standard
    /// 短い辺の長さ。0 ならプロジェクトのまま。
    public var shortSide = 1080
    public var aspect: AspectPreset?
    public var layout: DeliveryLayout = .reflow
    /// 0 ならプロジェクトのまま
    public var fps: FrameRate = 0
    public var quality: Quality = .high
    /// 配信向けに全体の音の大きさをそろえる
    public var evensLoudness = true
    public var loudnessTarget: LoudnessTarget?
    /// 書き出す範囲（フレーム）。nil なら全体。
    public var range: Range<Int>?
    public init() {}

    public func size(for s: ProjectSettings) -> CGSize {
        let (width, height) = aspect?.size ?? (s.width, s.height)
        let short = Double(min(width, height)), k = shortSide == 0 ? 1 : Double(shortSide) / max(1, short)
        func even(_ v: Double) -> Double { (v * k / 2).rounded() * 2 }
        return CGSize(width: even(Double(width)), height: even(Double(height)))
    }
    public func bitRate(for s: ProjectSettings) -> Int {
        if let rate=kilobits { return rate.clamped(to:64...600000)*1000 }
        let z = size(for: s), rate = Double(fps == 0 ? s.fps : fps)
        return Int(z.width * z.height * (30 + (rate - 30) * 0.6) * quality.bits * (format == .hevc ? 0.6 : 1))
    }
    /// 出来上がりの大きさの目安（バイト）
    public func estimatedBytes(_ p: Project) -> Int? {
        let d = Double(range?.count ?? p.duration) / Double(p.fps)
        switch format {
        case .h264, .hevc, .alpha: return Int(Double(bitRate(for: p.settings) + 256_000) / 8 * d)
        case .prores: let z = size(for: p.settings); return Int(z.width * z.height * Double(fps == 0 ? p.fps : fps) * 2.36 * proRes.compression / 8 * d)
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
    private var captions: BroadcastCaptions?
    public init() {}
    init(captions:BroadcastCaptions) { self.captions = captions }
    public func cancel() { lock.lock(); stopped = true; let p = preparing; lock.unlock(); p?.cancel() }
    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// 途中で失敗しても、書き出し先に作りかけのファイルを残さない
    public func run(_ project: Project, _ settings: ExportSettings, to url: URL, note: (@Sendable (String) -> Void)? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        let project = project.renderTimeline
        try Task.checkCancellation()
        guard !isStopped else { throw ExportError.cancelled }
        guard project.duration > 0 else { throw ExportError.empty }
        let inspection = ExportInspection(project, settings)
        try inspection.check(project, destination: url)
        let failed = await CompositionBuilder.prepare(project, progress: note)
        if let unusable = failed.first(where: { inspection.required.contains($0.id) }) {
            throw ExportError.failed("「\(unusable.name)」を読み込めません。ファイルの場所と形式を確認してください。")
        }
        try CompositionBuilder.validateSound(project,range:settings.range)
        let refining = Task { await Refiner.run(project, soundOnly: settings.format == .audio, progress: note) }
        lock.withLock { preparing = refining }
        await withTaskCancellationHandler { await refining.value } onCancel: { cancel() }
        if isStopped { throw ExportError.cancelled }
        note?("")
        let built = CompositionBuilder.build(project)
        let plan = RenderPlan(project, layout: settings.layout, master:settings.master,stamp:settings.stamp)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".koma-export-" + UUID().uuidString + "." + settings.format.fileExtension)
        defer { try? FileManager.default.removeItem(at: temp) }
        try await withTaskCancellationHandler {
            try await MediaWork.perform { [self] _ in
                guard !isStopped else { throw ExportError.cancelled }
                switch settings.format {
                case .gif: try gif(project, built, plan, settings, temp, progress)
                default: try movie(project, built, plan, settings, temp, progress)
                }
            }
        } onCancel: { cancel() }
        if isStopped { throw ExportError.cancelled }
        if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: temp) } else { try FileManager.default.moveItem(at: temp, to: url) }
        progress(1)
    }

    private func range(_ p: Project, _ s: ExportSettings) -> CMTimeRange {
        let r = (s.range ?? 0..<p.duration).clamped(to: 0..<p.duration)
        return CMTimeRange(start: p.fps.time(r.lowerBound), duration: p.fps.time(max(1, r.count)))
    }

    func videoReader(_ built: BuiltTimeline, _ plan: RenderPlan, size: CGSize, fps: FrameRate, range: CMTimeRange) throws -> (AVAssetReader, AVAssetReaderVideoCompositionOutput) {
        let reader = try AVAssetReader(asset: built.composition)
        let out = AVAssetReaderVideoCompositionOutput(videoTracks: built.composition.tracks(withMediaType: .video), videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: plan.master.pixel, kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        out.alwaysCopiesSampleData = false
        out.videoComposition = built.videoComposition(plan, size: size, fps: fps)
        reader.add(out)
        reader.timeRange = range
        guard reader.startReading() else { throw ExportError.failed(reader.error?.localizedDescription ?? "") }
        return (reader, out)
    }

    func audioReader(_ built: BuiltTimeline, _ range: CMTimeRange) throws -> (AVAssetReader, AVAssetReaderAudioMixOutput)? {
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
    private func loudnessGain(_ built: BuiltTimeline, _ range: CMTimeRange, _ target:LoudnessTarget) throws -> Float {
        guard let (reader, out) = try audioReader(built, range) else { return 1 }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var meter = LoudnessMeter(), tp = TruePeakMeter()
        while let s = out.copyNextSampleBuffer() {
            if isStopped { throw ExportError.cancelled }
            try? s.dataBuffer?.withUnsafeMutableBytes { let a = UnsafeBufferPointer($0.bindMemory(to:Float.self)); meter.add(a); tp.add(a) }
        }
        if reader.status == .failed { throw reader.error ?? ExportError.failed("音声を測定できません。") }
        return target.gain(measured:meter.integrated,truePeak:tp.finish())
    }

    /// HEVC の SEI 137。緑・青・赤・白の座標は 0.00002 刻み、明るさは 0.0001 nit 刻みのビッグエンディアン。
    static let masteringDisplay: Data = {
        var d = Data()
        for v in [13250,34500,7500,3000,34000,16000,15635,16450] as [UInt16] { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        for v in [10_000_000,1] as [UInt32] { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        return d
    }()

    private func movie(_ project: Project, _ built: BuiltTimeline, _ plan: RenderPlan, _ settings: ExportSettings, _ url: URL, _ progress: @escaping @Sendable (Double) -> Void) throws {
        let range = range(project, settings), size = settings.size(for: project.settings), fps = settings.fps == 0 ? project.fps : settings.fps
        let hasVideo = settings.format != .audio
        let type: AVFileType = switch settings.format { case .prores, .alpha: .mov; case .audio: .m4a; default: .mp4 }
        let gain = settings.evensLoudness ? try loudnessGain(built, range, settings.loudnessTarget ?? .init()) : 1
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        writer.shouldOptimizeForNetworkUse = true
        var jobs: [Job] = []

        if hasVideo {
            let color = settings.signal.color
            var v: [String: Any] = [AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height), AVVideoColorPropertiesKey: color]
            switch settings.format {
            case .prores: v[AVVideoCodecKey] = settings.proRes.codec
            default:
                v[AVVideoCodecKey] = settings.format == .alpha ? AVVideoCodecType.hevcWithAlpha : settings.format == .hevc ? AVVideoCodecType.hevc : .h264
                var c: [String: Any] = [AVVideoAverageBitRateKey: settings.bitRate(for: project.settings), AVVideoMaxKeyFrameIntervalDurationKey: settings.keySeconds ?? 2, AVVideoExpectedSourceFrameRateKey: fps.base]
                if settings.format == .alpha { c[kVTCompressionPropertyKey_TargetQualityForAlpha as String] = 0.98 }
                if settings.format == .h264 { c[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel; c[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC }
                if settings.format == .hevc && settings.master.deep { c[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
                if settings.format == .hevc && settings.signal.hdr {
                    // HLG は Dolby Vision 8.4 の情報をコマごとに付ける。PQ には基準の画面（P3 D65、0.0001〜1000 nit）を書く。
                    c[kVTCompressionPropertyKey_HDRMetadataInsertionMode as String] = kVTHDRMetadataInsertionMode_Auto
                    if settings.signal == .pq { c[kVTCompressionPropertyKey_MasteringDisplayColorVolume as String] = Self.masteringDisplay }
                }
                v[AVVideoCompressionPropertiesKey] = c
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: v)
            // 既定の 1/600 秒では 1001/24000 を表せず、コマごとに長さがばらつく
            if fps.isNTSC { input.mediaTimeScale = CMTimeScale(fps.timescale) }
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw ExportError.failed("この大きさでは書き出せません") }
            writer.add(input)
            let frames = try ComposedSamples(exporter:self,built:built,plan:plan,size:size,fps:fps,range:range)
            let start = range.start.seconds, total = range.duration.seconds
            jobs.append(Job(input: input, reader: frames.reader, label: "video") {
                guard let s = try frames.next() else { return nil }
                progress(min(0.99, (s.presentationTimeStamp.seconds - start) / total))
                return s
            })
        }
        if let captions {
            guard type == .mov, fps == 30, settings.range == nil else { throw StudioError("この設定では CC1 を埋め込めません。") }
            let cc = try CaptionSamples(captions,frames:project.duration)
            guard writer.canAdd(cc.input) else { throw StudioError("字幕トラックを追加できません。") }
            writer.add(cc.input)
            jobs.append(Job(input:cc.input,reader:nil,label:"caption") { try cc.next() })
        }
        if let (reader, out) = try audioReader(built, range) {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings.format == .prores
                ? [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
                : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000])
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw ExportError.failed("音声トラックを作成できません。") }
            writer.add(input)
            var limiter = Limiter(settings.evensLoudness ? Float(pow(10,(settings.loudnessTarget?.ceiling ?? -1).clamped(to:-12...0)/20)) : 1)
            jobs.append(Job(input: input, reader: reader, label: "audio") {
                guard let s = out.copyNextSampleBuffer() else { return nil }
                if !hasVideo { progress(min(0.99, max(0, (s.presentationTimeStamp.seconds-range.start.seconds)/range.duration.seconds))) }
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
                        guard !isStopped, writer.status == .writing, let s = job.read() else { return false }
                        let ok = job.input.append(s)
                        job.record(ok)
                        return ok
                    }
                    if !ok { job.done = true; if writer.status == .writing { job.input.markAsFinished() }; group.leave() }
                }
            }
        }
        // 読み込みや保存が途中で止まると ready のコールバックが再び来る保証はない。
        while group.wait(timeout: .now() + 0.2) == .timedOut {
            let stalled = jobs.allSatisfy { $0.inactive }
            if isStopped || writer.status != .writing || stalled {
                jobs.forEach { if $0.reader?.status == .reading { $0.reader?.cancelReading() } }
                if writer.status == .writing { writer.cancelWriting() }
                if isStopped { throw ExportError.cancelled }
                throw ExportError.failed(writer.error?.localizedDescription ?? "書き出しが停止しました。素材と保存先を確認してください。")
            }
        }
        if isStopped { jobs.forEach { $0.reader?.cancelReading() }; writer.cancelWriting(); throw ExportError.cancelled }
        if let error=jobs.compactMap(\.error).first { if writer.status == .writing { writer.cancelWriting() };throw error }
        guard writer.status == .writing, !jobs.contains(where: { $0.appendFailed }) else {
            if writer.status == .writing { writer.cancelWriting() }
            throw ExportError.failed(writer.error?.localizedDescription ?? "映像または音声を保存できません。")
        }
        if let bad = jobs.first(where: { $0.reader?.status == .failed }) { writer.cancelWriting(); throw ExportError.failed(bad.reader?.error?.localizedDescription ?? "素材を読めませんでした") }
        writer.endSession(atSourceTime: range.end)
        let sem = DispatchSemaphore(value: 0)
        let until = DispatchTime.now() + .seconds(180)
        writer.finishWriting { sem.signal() }
        while sem.wait(timeout: .now() + 0.2) == .timedOut {
            if isStopped || DispatchTime.now() >= until {
                if writer.status == .writing { writer.cancelWriting() }
                if isStopped { throw ExportError.cancelled }
                throw ExportError.failed("ファイルの仕上げが完了しませんでした。保存先の接続と空き容量を確認してください。")
            }
        }
        guard writer.status == .completed else { throw ExportError.failed(writer.error?.localizedDescription ?? "") }
    }

    private final class Job: @unchecked Sendable {
        let input: AVAssetWriterInput, reader: AVAssetReader?, queue: DispatchQueue, next: () throws -> CMSampleBuffer?
        var error:Error?
        func read() -> CMSampleBuffer? {
            do { return try next() }
            catch { self.error=error;return nil }
        }
        var done = false
        private let lock = NSLock()
        private var lastSample = DispatchTime.now().uptimeNanoseconds
        private(set) var appendFailed = false
        func record(_ success: Bool) {
            lock.withLock { lastSample = DispatchTime.now().uptimeNanoseconds; appendFailed = !success }
        }
        var inactive: Bool { lock.withLock { DispatchTime.now().uptimeNanoseconds - lastSample > 180_000_000_000 } }
        init(input: AVAssetWriterInput, reader: AVAssetReader?, label: String, next: @escaping () throws -> CMSampleBuffer?) {
            self.input = input; self.reader = reader; self.next = next; queue = DispatchQueue(label: "koma.export." + label, qos: .userInitiated)
        }
    }

    private func gif(_ project: Project, _ built: BuiltTimeline, _ plan: RenderPlan, _ settings: ExportSettings, _ url: URL, _ progress: @escaping @Sendable (Double) -> Void) throws {
        var s = settings; s.shortSide = min(settings.shortSide == 0 ? 480 : settings.shortSide, 540)
        let fps = settings.fps == 0 ? 15 : min(settings.fps, 25), range = range(project, settings)
        let frames=try ComposedSamples(exporter:self,built:built,plan:plan,size:s.size(for:project.settings),fps:fps,range:range)
        let reader=frames.reader
        let monitor=reader.map { VideoReadMonitor($0,stopped:{ [self] in isStopped }) }
        defer { monitor?.end();if reader?.status == .reading { reader?.cancelReading() } }
        let count = max(1, Int((range.duration.seconds * Double(fps)).rounded()))
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else { throw ExportError.failed("GIF を作れません") }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        // GIF は 1/100 秒単位。15 fps で毎回 0.07 秒に丸めると 1 分あたり
        // 3 秒ずれるため、累積時刻を丸めてから差分を求める。
        let ticks = max(2*count, Int((range.duration.seconds*100).rounded()))
        var n = 0, previous = 0
        while n < count, let sample = try frames.next() {
            monitor?.received()
            if isStopped { throw ExportError.cancelled }
            let next = Int((Double(ticks) * Double(n+1) / Double(count)).rounded())
            let delay = Double(next-previous)/100
            try autoreleasepool {
                guard let b = sample.imageBuffer, let cg = FrameRenderer.shared.cgImage(CIImage(cvPixelBuffer: b), size: s.size(for: project.settings))
                else { throw ExportError.failed("GIF に入れる映像を読み取れませんでした。") }
                CGImageDestinationAddImage(d, cg, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: delay, kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
            }
            previous = next
            n += 1; progress(min(0.95, Double(n) / Double(count)))
        }
        if isStopped { throw ExportError.cancelled }
        if reader?.status == .failed || n<count { throw reader?.error ?? ExportError.failed("映像を読めません。") }
        guard CGImageDestinationFinalize(d) else { throw ExportError.failed("GIF を保存できません") }
    }

    // MARK: 静止画

    /// 1コマを画像にする
    public static func still(_ project: Project, frame: Int, size: CGSize? = nil, layout: DeliveryLayout = .reflow, stamp:ReviewStamp? = nil,isolate:UUID? = nil) async throws -> CGImage {
        // 絵だけでよいので、音の準備は待たない（映像より後ろの、音だけの部分は除く）
        let expanded = project.renderTimeline
        let originalPlan = RenderPlan(expanded, layout: layout,stamp:stamp,isolate:isolate)
        var silent = expanded
        for i in silent.tracks.indices where silent.tracks[i].kind == .audio { silent.tracks[i].clips = [] }
        let project = frame < silent.duration ? silent : expanded
        await CompositionBuilder.prepare(project)
        await Refiner.run(project, near: frame)
        let built = CompositionBuilder.build(project), size = size ?? project.settings.size
        let g = AVAssetImageGenerator(asset: built.composition)
        g.videoComposition = built.videoComposition(originalPlan, size: size)
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        return try await g.image(at: project.fps.time(frame.clamped(to: 0...max(0, project.duration - 1)))).image
    }

    /// 何コマかをまとめて画像にする。準備は 1 回で済ませる。
    public static func stills(_ project: Project, frames: [Int], size: CGSize) async throws -> [CGImage] {
        let project = project.renderTimeline
        await CompositionBuilder.prepare(project)
        await Refiner.run(project)
        let built = CompositionBuilder.build(project), g = AVAssetImageGenerator(asset: built.composition)
        g.videoComposition = built.videoComposition(RenderPlan(project), size: size)
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        var out: [CGImage] = []
        for f in frames { out.append(try await g.image(at: project.fps.time(f)).image) }
        return out
    }

    /// 音だけを読み出す（48kHz ステレオの連続した標本）
    public static func mixdown(_ project: Project) async throws -> [Float] {
        let project = project.renderTimeline
        await CompositionBuilder.prepare(project)
        try CompositionBuilder.validateSound(project)
        await Refiner.run(project, soundOnly: true)
        return try await MediaWork.perform { flag in
            let built = CompositionBuilder.build(project)
            guard let (reader, out) = try Exporter().audioReader(built, CMTimeRange(start: .zero, duration: built.time)) else { return [] }
            defer { if reader.status == .reading { reader.cancelReading() } }
            var all: [Float] = []
            while let s = out.copyNextSampleBuffer() {
                try flag.check()
                try s.dataBuffer?.withUnsafeMutableBytes { all.append(contentsOf: UnsafeBufferPointer($0.bindMemory(to: Float.self))) }
            }
            if reader.status == .failed { throw reader.error ?? ExportError.failed("音声を読めません。") }
            return all
        }
    }
}
