import AVFoundation
import CoreImage
import Foundation
import KomaCore
import VideoToolbox

// なめらかなスローと手ぶれ補正のように、無くても映せるが、あとから仕上がりが良くなるものを裏で用意する。

/// 編集上の素材の時刻と、実際に読むファイルの時刻の対応
struct SourceMap: Sendable {
    /// 逆再生ファイルのとき、その 0 秒にあたる素材の時刻
    var upper: Double?
    /// 補間したファイルのとき、その 0 秒にあたる（元のファイルの）時刻
    var base = 0.0
    /// 1コマの間をいくつに分けてあるか
    var steps = 1
    /// 元の素材の1コマの長さ
    var frame = 1.0 / 30

    func file(_ source: Double) -> Double { (upper.map { $0 - source } ?? source) - base }
    func correction(_ plan: StabilizerPlan, file u: Double) -> FrameMotion {
        guard let upper else { return plan.correction(at: u + base, steps: steps) }
        return steps == 1 ? plan.correction(at: upper - u - base) : plan.correction(at: upper - frame - u - base, steps: steps, isBackwards: true)
    }
}

/// クリップのどこで、ファイルのどの時刻が映るか
struct ClipTiming: Sendable {
    struct Span: Sendable { let from, to: Int; let a, b: Double }
    let map: SourceMap
    let spans: [Span]
    func file(at frame: Double) -> Double? {
        guard !spans.isEmpty else { return nil }
        var lo = 0,hi = spans.count-1
        while lo < hi {
            let j = (lo+hi)/2
            if frame < Double(spans[j].to) { hi = j } else { lo = j+1 }
        }
        let s = spans[lo]
        return s.a + (s.b - s.a) * ((frame - Double(s.from)) / Double(max(1, s.to - s.from))).clamped(to: 0...1)
    }
}

public enum Refiner {
    enum Need: Hashable {
        case smooth(path: String, name: String, base: String, range: ClosedRange<Double>, steps: Int, limit: Int)
        case motion(path: String, name: String, range: ClosedRange<Double>)
        case voice(path: String, name: String, range: ClosedRange<Double>, care: VoiceCare, stream:Int)
        var id: String {
            switch self {
            case .smooth(_, _, let base, let r, let n, let limit): Smoother.key(base, r, n, limit)
            case .motion(let path, _, let r): "motion:\(path)#\(r)"
            case .voice(let path, _, let r, let care, let stream): VoiceCleaner.key(path, r, care, stream:stream)
            }
        }
        var isReady: Bool {
            switch self {
            case .smooth, .voice: AssetStore.shared.entry(id) != nil
            case .motion(let path, _, let r): MotionStore.shared.isReady(path, r)
            }
        }
    }
    private static let lock = NSLock()
    /// うまくいかなかったものを、編集のたびにやり直さない
    private static var failed: Set<String> = []
    private static func isFailed(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return failed.contains(id) }
    private static func fail(_ id: String) { lock.lock(); failed.insert(id); lock.unlock() }

    /// near を渡すと、その位置に映る絵だけを調べる
    static func needs(_ p: Project, near: Int? = nil, soundOnly: Bool = false) -> [Need] {
        var out: [Need] = []
        // すぐ済む音のほうを先に用意する
        if near == nil { for t in p.tracks { let w = t.kind == .video ? RenderPlan.windows(t) : []; for c in t.clips {
            if let m = p.mediaItem(for: c), let v = CompositionBuilder.voice(c, m, t, w, p.fps) { out.append(.voice(path: m.path, name: m.name, range: v.range, care: v.care, stream:c.audio.patch.stream)) }
        } } }
        if !soundOnly {
        for t in p.videoTracks where !t.isHidden { let w = RenderPlan.windows(t); for c in t.clips where c.isEnabled {
            if let near, !CompositionBuilder.visible(c, w).contains(near) { continue }
            guard let m = p.mediaItem(for: c), m.kind == .video else { continue }
            if let s = CompositionBuilder.smoothing(c, m, w, p) {
                out.append(.smooth(path: m.path, name: m.name, base: s.base, range: s.range, steps: s.steps, limit: s.limit))
            }
            if let r = motionRange(c, m, p.fps) { out.append(.motion(path: m.path, name: m.name, range: r)) }
        } }
        }
        var seen: Set<String> = []
        return out.filter { seen.insert($0.id).inserted && !$0.isReady && !isFailed($0.id) }
    }
    public static func isNeeded(_ p: Project) -> Bool { !needs(p).isEmpty }
    /// これから用意するものの一覧。変わらなければ、進めている準備を続けてよい。
    public static func signature(_ p: Project) -> Set<String> { Set(needs(p).map(\.id)) }
    /// いまの速さで、足りないコマがあるか
    public static func lacksFrames(_ c: Clip, _ p: Project) -> Bool {
        guard let m = p.mediaItem(for: c) else { return false }
        var c = c; c.isSmooth = true
        return CompositionBuilder.smoothing(c, m, [], p) != nil
    }

    /// 用意できたものは次に組み立てるときから使われる。途中でやめても、できた分は残る。
    public static func run(_ p: Project, near: Int? = nil, soundOnly: Bool = false, progress: (@Sendable (String) -> Void)? = nil) async {
        for n in needs(p, near: near, soundOnly: soundOnly) {
            if Task.isCancelled { return }
            do {
                switch n {
                case .smooth(let path, let name, let base, let r, let steps, let limit):
                    progress?("「\(name)」をなめらかにしています")
                    let url = try await Smoother.file(path, base, r, steps, limit) { progress?("「\(name)」をなめらかにしています \(Int($0 * 100))%") }
                    await AssetStore.shared.load(n.id, url: url)
                case .voice(let path, let name, let r, let care, let stream):
                    progress?("「\(name)」の声を整えています")
                    let url = try await VoiceCleaner.file(path, r, care,stream:stream) { progress?("「\(name)」の声を整えています \(Int($0 * 100))%") }
                    await AssetStore.shared.load(n.id, url: url)
                case .motion(let path, let name, let r):
                    progress?("「\(name)」の揺れを調べています")
                    try await MotionStore.shared.prepare(path, r) { progress?("「\(name)」の揺れを調べています \(Int($0 * 100))%") }
                }
            } catch {
                if Task.isCancelled { return }
                fail(n.id)
            }
        }
    }

    /// 声を整えようとして、うまくいかなかったか
    public static func voiceFailed(_ c: Clip, _ p: Project) -> Bool {
        guard let m = p.mediaItem(for: c), let l = p.locate(c.id), let v = CompositionBuilder.voice(c, m, p.tracks[l.track], p.tracks[l.track].kind == .video ? RenderPlan.windows(p.tracks[l.track]) : [], p.fps) else { return false }
        return isFailed(VoiceCleaner.key(m.path, v.range, v.care,stream:c.audio.patch.stream))
    }

    /// 揺れを調べる範囲。切り替えののりしろの分だけ前後に広げる。
    static func motionRange(_ c: Clip, _ m: MediaItem, _ fps: FrameRate) -> ClosedRange<Double>? {
        guard let s = c.stabilization, s.strength > 0.001 else { return nil }
        let lo = max(0, min(s.from, c.sourceStart) - 1), hi = min(m.duration, max(s.to, c.sourceStart + c.sourceLength(fps: fps)) + 1)
        return hi > lo ? lo...hi : nil
    }

    /// 映っているコマの揺れを打ち消す。画像は素材そのままの向き。
    static func stabilize(_ image: CIImage, _ c: Clip, _ m: MediaItem, _ fps: FrameRate, _ timing: ClipTiming?, frame: Double) -> CIImage {
        guard let timing, let s = c.stabilization, let r = motionRange(c, m, fps), let u = timing.file(at: frame),
              let plan = MotionStore.shared.plan(m.path, r, s.strength) else { return image }
        let k = timing.map.correction(plan, file: u), e = image.extent
        // 解析は下向きが正、画像は上向きが正
        let t = CGAffineTransform(translationX: e.midX, y: e.midY).scaledBy(x: plan.zoom, y: plan.zoom)
            .translatedBy(x: k.dx * e.width, y: -k.dy * e.width).rotated(by: -k.rotation).scaledBy(x: exp(k.zoom), y: exp(k.zoom)).translatedBy(x: -e.midX, y: -e.midY)
        return image.clampedToExtent().transformed(by: t).cropped(to: e)
    }
}

// MARK: - ファイルへの書き込み

/// 作り直した映像を HEVC で書く
final class FrameSink {
    static let color: [String: Any] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
    private let writer: AVAssetWriter, input: AVAssetWriterInput
    private var last = CMTime(value: -1, timescale: 600)

    static func pool(_ size: CGSize, _ format: OSType) throws -> CVPixelBufferPool {
        var p: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: Int(size.width), kCVPixelBufferHeightKey: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary, &p)
        guard let p else { throw CocoaError(.featureUnsupported) }
        return p
    }
    static func buffer(_ p: CVPixelBufferPool) throws -> CVPixelBuffer {
        var b: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, p, &b)
        guard let b else { throw CocoaError(.featureUnsupported) }
        return b
    }

    init(_ url: URL, size: CGSize, bitRate: Double, codec: AVVideoCodecType = .hevc, interval: Int = 15) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var settings: [String:Any] = [AVVideoCodecKey:codec, AVVideoWidthKey:Int(size.width), AVVideoHeightKey:Int(size.height), AVVideoColorPropertiesKey:Self.color]
        if codec == .h264 || codec == .hevc {
            settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey:Int(bitRate), AVVideoMaxKeyFrameIntervalKey:interval]
        }
        guard writer.canApply(outputSettings:settings,forMediaType:.video) else { throw CocoaError(.featureUnsupported) }
        input = AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        guard writer.canAdd(input) else { throw CocoaError(.featureUnsupported) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
    }

    func append(_ b: CVPixelBuffer, at seconds: Double) throws {
        let started = DispatchTime.now().uptimeNanoseconds
        while !input.isReadyForMoreMediaData {
            try Task.checkCancellation()
            guard writer.status == .writing, DispatchTime.now().uptimeNanoseconds-started < 30_000_000_000 else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            usleep(800)
        }
        var at = CMTime(seconds: max(0, seconds), preferredTimescale: 90000)
        if at <= last { at = last + CMTime(value: 1, timescale: 90000) }
        var info = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: at, decodeTimeStamp: .invalid)
        var format: CMVideoFormatDescription?, sample: CMSampleBuffer?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: b, formatDescriptionOut: &format)
        if let format { CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: b, formatDescription: format, sampleTiming: &info, sampleBufferOut: &sample) }
        guard let sample, input.append(sample) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        last = at
    }

    func finish(_ duration: Double) throws {
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 90000))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        guard done.wait(timeout: .now()+90) == .success else { throw CocoaError(.fileWriteUnknown) }
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
    func cancel() { writer.cancelWriting() }
}

// MARK: - なめらかなスロー

/// コマとコマの間の絵を作って、細かいコマの動画にする
enum Smoother {
    static func key(_ base: String, _ r: ClosedRange<Double>, _ steps: Int, _ limit: Int) -> String { "smooth:\(base)#\(r.lowerBound)-\(r.upperBound)x\(steps)@\(limit)" }

    /// base は読むもとになるファイル（素材そのもの、または逆再生ファイル）、r はその中の範囲（秒）
    static func file(_ path: String, _ base: String, _ r: ClosedRange<Double>, _ steps: Int, _ limit: Int, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let url = CacheFolder.folder("smooth-v1").appendingPathComponent(CacheFolder.key(CacheFolder.stamp(path) + key(base, r, steps, limit)) + ".mov")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let e = AssetStore.shared.entry(base), let track = e.video else { throw CocoaError(.fileReadCorruptFile) }
        let natural = try await track.load(.naturalSize)
        let k = min(1, Double(limit) / max(natural.width, natural.height))
        let size = CGSize(width: max(2, (natural.width * k / 2).rounded() * 2), height: max(2, (natural.height * k / 2).rounded() * 2))
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mov")
        do { try await make(e, track, size, r, steps, temp, progress) } catch { try? FileManager.default.removeItem(at: temp); throw error }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        return url
    }


    private static func make(_ e: AssetStore.Entry, _ track: AVAssetTrack, _ size: CGSize, _ r: ClosedRange<Double>, _ steps: Int, _ out: URL, _ progress: (Double) -> Void) async throws {
        let wide = try FrameSink.pool(size, kCVPixelFormatType_64RGBAHalf), video = try FrameSink.pool(size, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        // 色の変換はせず、画素の値のまま扱う
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
        let canvas = CGRect(origin: .zero, size: size)
        let engine = Interpolator(size, context)
        defer { engine.end() }
        let sink = try FrameSink(out, size: size, bitRate: size.width * size.height / e.frameDuration * 0.36)
        let origin = e.videoRange.start.seconds, length = r.upperBound - r.lowerBound

        func write(_ b: CVPixelBuffer, _ t: Double) throws {
            let y = try FrameSink.buffer(video)
            for (k, v) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2), (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
                CVBufferSetAttachment(y, k, v, .shouldPropagate)
            }
            context.render(CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()]), to: y, bounds: canvas, colorSpace: nil)
            try sink.append(y, at: t)
        }
        /// 範囲より前のコマは、始まりの時点で映っている1枚だけを使う
        var waiting: CVPixelBuffer?, hasStarted = false
        func emit(_ b: CVPixelBuffer, _ t: Double) throws {
            if !hasStarted {
                if t <= 0.0001 { waiting = b; return }
                if let w = waiting { try write(w, 0) } else { try write(b, 0) }
                waiting = nil; hasStarted = true
            }
            if t < length { try write(b, t) }
        }

        do {
            let reader = try AVAssetReader(asset: e.asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, AVVideoColorPropertiesKey: FrameSink.color])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, origin + r.lowerBound - 0.12), preferredTimescale: 90000), end: CMTime(seconds: origin + r.upperBound + 0.12, preferredTimescale: 90000))
            guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
            var before: (t: Double, b: CVPixelBuffer)?
            while let s = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let raw = s.imageBuffer else { continue }
                let t = s.presentationTimeStamp.seconds - origin - r.lowerBound
                let now = try FrameSink.buffer(wide)
                let image = CIImage(cvPixelBuffer: raw, options: [.colorSpace: NSNull()])
                context.render(image.transformed(by: CGAffineTransform(scaleX: size.width / image.extent.width, y: size.height / image.extent.height), highQualityDownsample: true).clampedToExtent(), to: now, bounds: canvas, colorSpace: nil)
                if let before {
                    try emit(before.b, before.t)
                    // 始まりより前だけで終わる組や、コマ落ちで大きく空いた所では作らない
                    if t > 0, t - before.t < 0.25 {
                        let made = try (1..<steps).map { _ in try FrameSink.buffer(wide) }
                        try await engine.fill(before.b, now, made)
                        for (i, b) in made.enumerated() { try emit(b, before.t + (t - before.t) * Double(i + 1) / Double(steps)) }
                    }
                }
                before = (t, now)
                progress((t / length).clamped(to: 0...1))
                if t >= length { break }
            }
            if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
            reader.cancelReading()
            if let before { try emit(before.b, before.t) }
            if !hasStarted, let w = waiting { try write(w, 0) }
            try sink.finish(length)
        } catch { sink.cancel(); throw error }
    }

    /// 動きを読み取って間の絵を作る。使えない機種では前後の絵を溶け合わせる。
    private final class Interpolator {
        private let processor = VTFrameProcessor()
        private var isRunning = false
        private let context: CIContext
        private var count = 0
        init(_ size: CGSize, _ context: CIContext) {
            self.context = context
            guard VTFrameRateConversionConfiguration.isSupported,
                  let c = VTFrameRateConversionConfiguration(frameWidth: Int(size.width), frameHeight: Int(size.height), usePrecomputedFlow: false, qualityPrioritization: .quality, revision: VTFrameRateConversionConfiguration.defaultRevision) else { return }
            isRunning = (try? processor.startSession(configuration: c)) != nil
        }
        func end() { if isRunning { processor.endSession(); isRunning = false } }

        func fill(_ a: CVPixelBuffer, _ b: CVPixelBuffer, _ out: [CVPixelBuffer]) async throws {
            guard !out.isEmpty else { return }
            let phases = out.indices.map { Float($0 + 1) / Float(out.count + 1) }
            defer { count += 1 }
            if isRunning {
                func time(_ x: Double) -> CMTime { CMTime(seconds: x, preferredTimescale: 90000) }
                let n = Double(count)
                if let from = VTFrameProcessorFrame(buffer: a, presentationTimeStamp: time(n)), let to = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: time(n + 1)) {
                    let made = zip(out, phases).compactMap { VTFrameProcessorFrame(buffer: $0, presentationTimeStamp: time(n + Double($1))) }
                    if made.count == out.count, let p = VTFrameRateConversionParameters(sourceFrame: from, nextFrame: to, opticalFlow: nil, interpolationPhase: phases, submissionMode: count == 0 ? .random : .sequential, destinationFrames: made) {
                        do { _ = try await processor.process(parameters: p); return } catch { end() }
                    }
                }
            }
            let x = CIImage(cvPixelBuffer: a, options: [.colorSpace: NSNull()]), y = CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()])
            for (o, k) in zip(out, phases) {
                context.render(x.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": y, "inputTime": k]), to: o, bounds: x.extent, colorSpace: nil)
            }
        }
    }
}

// MARK: - 揺れの記録

/// 素材を2秒ずつに分けて動きを調べ、結果を残しておく
final class MotionStore: @unchecked Sendable {
    static let shared = MotionStore()
    static let span = 2.0
    struct Chunk: Codable, Sendable { var aspect: Double; var times: [Double]; var motions: [FrameMotion] }
    private var chunks: [String: Chunk] = [:]
    private var plans: [String: StabilizerPlan] = [:]
    private let lock = NSLock()

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    private static func indices(_ r: ClosedRange<Double>) -> ClosedRange<Int> { Int(r.lowerBound / span)...max(Int(r.lowerBound / span), Int((r.upperBound - 0.001) / span)) }

    func isReady(_ path: String, _ r: ClosedRange<Double>) -> Bool { locked { Self.indices(r).allSatisfy { chunks["\(path)#\($0)"] != nil } } }

    /// 調べ終わっていなければ nil
    func plan(_ path: String, _ r: ClosedRange<Double>, _ strength: Double) -> StabilizerPlan? {
        let key = "\(path)#\(r)#\(strength)"
        if let p = locked({ plans[key] }) { return p }
        let parts = locked { Self.indices(r).compactMap { chunks["\(path)#\($0)"] } }
        guard parts.count == Self.indices(r).count else { return nil }
        var times: [Double] = [], motions: [FrameMotion] = []
        for p in parts { for (t, m) in zip(p.times, p.motions) where t >= r.lowerBound - 0.05 && t <= r.upperBound + 0.05 { times.append(t); motions.append(m) } }
        let made = StabilizerPlan(times: times, motions: motions, aspect: parts[0].aspect, strength: strength)
        locked { if plans.count > 60 { plans.removeAll() }; plans[key] = made }
        return made
    }

    private func file(_ path: String, _ i: Int) -> URL { CacheFolder.folder("motion-v1").appendingPathComponent(CacheFolder.key(CacheFolder.stamp(path) + "#\(i)") + ".json") }

    func prepare(_ path: String, _ r: ClosedRange<Double>, progress: @escaping @Sendable (Double) -> Void) async throws {
        var missing: [Int] = []
        for i in Self.indices(r) where locked({ chunks["\(path)#\(i)"] == nil }) {
            if let d = try? Data(contentsOf: file(path, i)), let c = try? JSONDecoder().decode(Chunk.self, from: d) { locked { chunks["\(path)#\(i)"] = c } } else { missing.append(i) }
        }
        // 続いている所はまとめて読む
        var runs: [ClosedRange<Int>] = []
        for i in missing { if let l = runs.last, l.upperBound == i - 1 { runs[runs.count - 1] = l.lowerBound...i } else { runs.append(i...i) } }
        let total = Double(max(1, missing.count))
        var done = 0.0
        for run in runs {
            try await analyze(path, run) { [done] in progress((done + $0 * Double(run.count)) / total) }
            done += Double(run.count)
        }
    }

    private func analyze(_ path: String, _ run: ClosedRange<Int>, _ progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let e = await AssetStore.shared.load(path), let track = e.video else { throw CocoaError(.fileReadCorruptFile) }
        let natural = try await track.load(.naturalSize)
        try await MediaWork.perform { token in
            try self.measureMotion(path, run, e, track, natural, token, progress)
        }
    }

    private func measureMotion(_ path: String, _ run: ClosedRange<Int>, _ e: AssetStore.Entry, _ track: AVAssetTrack,
                               _ natural: CGSize, _ token: MediaWork.Cancellation, _ progress: (Double) -> Void) throws {
        let k = min(1, 480 / max(natural.width, natural.height))
        let w = max(2, Int(natural.width * k / 2) * 2), h = max(2, Int(natural.height * k / 2) * 2)
        let reader = try AVAssetReader(asset: e.asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        let origin = e.videoRange.start.seconds, from = Double(run.lowerBound) * Self.span, to = Double(run.upperBound + 1) * Self.span
        // 最初のコマの動きを知るため、少し手前から読む
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, origin + from - 0.12), preferredTimescale: 90000), end: CMTime(seconds: origin + to, preferredTimescale: 90000))
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var made: [Int: Chunk] = [:]
        for i in run { made[i] = Chunk(aspect: natural.height / max(1, natural.width), times: [], motions: []) }
        let tracker = MotionTracker(width: w, height: h)
        defer { if reader.status == .reading { reader.cancelReading() } }
        while let s = output.copyNextSampleBuffer() {
            try token.check()
            guard let b = s.imageBuffer else { continue }
            let t = s.presentationTimeStamp.seconds - origin
            CVPixelBufferLockBaseAddress(b, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            guard CVPixelBufferGetWidth(b) == w, CVPixelBufferGetHeight(b) == h, let y = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { throw CocoaError(.fileReadCorruptFile) }
            let m = tracker.add(y.assumingMemoryBound(to: UInt8.self), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(b, 0))
            guard t >= from - 0.0001 else { continue }
            let i = Int((t + 0.0001) / Self.span).clamped(to: run)
            made[i]?.times.append(t); made[i]?.motions.append(m)
            progress(((t - from) / (to - from)).clamped(to: 0...1))
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
        for (i, c) in made {
            try? JSONEncoder().encode(c).write(to: file(path, i), options: .atomic)
            locked { chunks["\(path)#\(i)"] = c }
        }
    }
}
