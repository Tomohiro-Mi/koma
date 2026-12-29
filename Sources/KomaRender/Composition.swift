import AVFoundation
import CoreImage
import Foundation
import KomaCore

/// 再生・書き出しに渡せる形に組み立てたタイムライン
public struct BuiltTimeline: @unchecked Sendable {
    public let composition: AVComposition
    public let audioMix: AVAudioMix?
    public let duration: Int
    public let fps: Int
    let videoTracks: [UUID: CMPersistentTrackID]
    let blank: CMPersistentTrackID
    let timings: [UUID: ClipTiming]

    public var time: CMTime { CMTime(value: CMTimeValue(duration), timescale: CMTimeScale(fps)) }

    /// 見た目の情報だけを差し替えられるよう、映像の合成指示は別に作る
    public func videoComposition(_ plan: RenderPlan, size: CGSize, fps outputFPS: Int? = nil) -> AVVideoComposition {
        var v = AVVideoComposition.Configuration()
        v.customVideoCompositorClass = KomaCompositor.self
        v.renderSize = size
        v.frameDuration = CMTime(value: 1, timescale: CMTimeScale(outputFPS ?? fps))
        v.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        v.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        v.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        // 必要な映像の組み合わせが変わるところで区切る
        var cuts: Set<Int> = [0, duration]
        var spans: [(Range<Int>, CMPersistentTrackID)] = []
        for row in plan.rows { for c in row.track.clips { if let id = videoTracks[c.id] {
            let r = plan.visibleRange(c, in: row.windows).clamped(to: 0..<max(1, duration))
            spans.append((r, id)); cuts.insert(r.lowerBound); cuts.insert(r.upperBound)
        } } }
        let edges = cuts.sorted()
        v.instructions = zip(edges, edges.dropFirst()).filter { $0 < $1 }.map { a, b in
            let ids = Set(spans.filter { $0.0.contains(a) }.map(\.1)).sorted()
            return KomaInstruction(CMTimeRange(start: CMTime(value: CMTimeValue(a), timescale: CMTimeScale(fps)), end: CMTime(value: CMTimeValue(b), timescale: CMTimeScale(fps))),
                                   plan: plan, tracks: videoTracks, timings: timings, required: ids.isEmpty ? [blank] : ids)
        }
        return AVVideoComposition(configuration: v)
    }
}

public enum CompositionBuilder {
    /// 素材を開き、逆再生用のファイルなど時間のかかるものを用意する。読めなかった素材を返す。
    @discardableResult public static func prepare(_ project: Project, progress: (@Sendable (String) -> Void)? = nil) async -> [MediaItem] {
        await AssetStore.shared.load(BlankVideo.path, url: try? BlankVideo.file())
        var failed: [MediaItem] = []
        let used = Set(project.tracks.flatMap(\.clips).compactMap(\.mediaID))
        await withTaskGroup(of: MediaItem?.self) { group in
            for m in project.media where used.contains(m.id) && m.kind != .photo {
                group.addTask { await AssetStore.shared.load(m.path) == nil ? m : nil }
            }
            for await f in group { if let f { failed.append(f) } }
        }
        for t in project.videoTracks { let w = RenderPlan.windows(t); for c in t.clips where c.isReversed {
            guard let m = project.mediaItem(for: c), m.kind == .video else { continue }
            let r = reverseRange(c, m, w, project.fps)
            if AssetStore.shared.entry(Reverser.key(m.path, r)) != nil { continue }
            progress?("「\(m.name)」の逆再生を準備中")
            if let url = try? await Reverser.file(m.path, r) { await AssetStore.shared.load(Reverser.key(m.path, r), url: url) }
        } }
        return failed
    }

    /// 映像と音のつなぎ方に関わる部分だけの指紋。変わらなければ見た目だけの差し替えで済む。
    public static func structure(_ p: Project) -> Int {
        var h = Hasher()
        h.combine(p.fps); h.combine(p.duration)
        for t in p.tracks {
            h.combine(t.kind); h.combine(t.isHidden); h.combine(t.isMuted)
            for w in RenderPlan.windows(t) { h.combine(w.start); h.combine(w.end) }
            for c in t.clips {
                guard let m = p.mediaItem(for: c), m.kind != .photo else { continue }
                h.combine(c.id); h.combine(m.path); h.combine(c.start); h.combine(c.duration); h.combine(c.isEnabled)
                h.combine(c.sourceStart); h.combine(c.speed); h.combine(c.speedCurve); h.combine(c.isReversed)
                h.combine(c.isFrozen)
                if m.kind == .video, let s = smoothing(c, m, RenderPlan.windows(t), p) { h.combine(s.key); h.combine(AssetStore.shared.entry(s.key) != nil) }
                h.combine(m.hasAudio && !c.audio.isMuted)
                h.combine(AssetStore.shared.entry(m.path) != nil)
                if let v = voice(c, m, t, RenderPlan.windows(t), p.fps) { let k = VoiceCleaner.key(m.path, v.range, v.care); h.combine(k); h.combine(AssetStore.shared.entry(k) != nil) }
                if c.isReversed { h.combine(AssetStore.shared.entry(Reverser.key(m.path, reverseRange(c, m, RenderPlan.windows(t), p.fps))) != nil) }
            }
        }
        return h.finalize()
    }

    /// prepare 済みの素材だけで組み立てる。素材が増えてもすぐ終わる。
    public static func build(_ project: Project) -> BuiltTimeline {
        let fps = project.fps, total = max(1, project.duration)
        let comp = AVMutableComposition()
        let scale = CMTimeScale(fps)
        func at(_ f: Int) -> CMTime { CMTime(value: CMTimeValue(f), timescale: scale) }

        // 何も映らない区間でも合成処理が呼ばれるよう、全長の黒い動画を敷いておく
        var blankID = kCMPersistentTrackID_Invalid
        if let b = AssetStore.shared.entry(BlankVideo.path), let bt = b.video, let track = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            track.segments = [AVCompositionTrackSegment(url: b.asset.url, trackID: bt.trackID, sourceTimeRange: b.videoRange, targetTimeRange: CMTimeRange(start: .zero, duration: at(total)))]
            blankID = track.trackID
        }

        var videoLanes: [Lane] = [], audioLanes: [Lane] = []
        var videoTracks: [UUID: CMPersistentTrackID] = [:]
        var timings: [UUID: ClipTiming] = [:]
        var volumes: [Int: [GainPoint]] = [:]
        let ducks = duckRanges(project)

        for t in project.tracks {
            let windows = t.kind == .video ? RenderPlan.windows(t) : []
            for c in t.clips where c.isEnabled {
                guard let m = project.mediaItem(for: c), m.kind != .photo else { continue }
                let r = visible(c, windows)
                if m.kind == .video, t.kind == .video, !t.isHidden {
                    var source = AssetStore.shared.entry(m.path)
                    var map = SourceMap(frame: source?.frameDuration ?? 1 / 30)
                    if c.isReversed {
                        let rr = reverseRange(c, m, windows, fps)
                        source = AssetStore.shared.entry(Reverser.key(m.path, rr)); map.upper = rr.upperBound
                    }
                    if let s = smoothing(c, m, windows, project), let e = AssetStore.shared.entry(s.key) {
                        source = e; map.base = s.range.lowerBound; map.steps = s.steps
                    }
                    if let s = source, let v = s.video {
                        let lane = Lane.pick(&videoLanes, r)
                        let spans = spans(c, r, fps: fps, media: s.videoRange, frame: s.frameDuration, map: map, isVideo: true)
                        let start = s.videoRange.start.seconds
                        timings[c.id] = ClipTiming(map: map, spans: spans.map { .init(from: $0.from, to: $0.to, a: $0.a - start, b: $0.b - start) })
                        videoLanes[lane].add(c.id, r, segments(spans, fps: fps, url: s.asset.url, track: v.trackID))
                    }
                }
                if m.hasAudio, !c.audio.isMuted, !t.isMuted, !c.isReversed, var s = AssetStore.shared.entry(m.path), var a = s.audio {
                    var map = SourceMap()
                    if let v = voice(c, m, t, windows, fps), let e = AssetStore.shared.entry(VoiceCleaner.key(m.path, v.range, v.care)), let made = e.audio { s = e; a = made; map.base = v.range.lowerBound }
                    let lane = Lane.pick(&audioLanes, r)
                    audioLanes[lane].add(c.id, r, segments(spans(c, r, fps: fps, media: s.audioRange, frame: 0.02, map: map, isVideo: false), fps: fps, url: s.asset.url, track: a.trackID))
                    volumes[lane, default: []] += gains(c, t, project, r, windows, ducks)
                }
            }
        }
        for lane in videoLanes {
            guard let track = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            track.segments = lane.filled(at)
            for id in lane.ids { videoTracks[id] = track.trackID }
        }
        var inputs: [AVAudioMixInputParameters] = []
        for (i, lane) in audioLanes.enumerated() {
            guard let track = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            track.segments = lane.filled(at)
            let p = AVMutableAudioMixInputParameters(track: track)
            p.audioTimePitchAlgorithm = .spectral
            let points = volumes[i] ?? []
            for (a, b) in zip(points, points.dropFirst()) where a.clip == b.clip && b.time > a.time {
                p.setVolumeRamp(fromStartVolume: Float(a.gain), toEndVolume: Float(b.gain),
                                timeRange: CMTimeRange(start: CMTime(seconds: a.time, preferredTimescale: 48000), end: CMTime(seconds: b.time, preferredTimescale: 48000)))
            }
            inputs.append(p)
        }
        let mix = AVMutableAudioMix(); mix.inputParameters = inputs
        return BuiltTimeline(composition: comp, audioMix: inputs.isEmpty ? nil : mix, duration: total, fps: fps, videoTracks: videoTracks, blank: blankID, timings: timings)
    }

    /// 音量だけを作り直す（スライダー操作中に使う）
    public static func audioMix(_ project: Project, like built: BuiltTimeline) -> AVAudioMix? { build(project).audioMix }

    // MARK: 割り付け

    private struct Lane {
        var end = 0
        var ids: [UUID] = []
        var segments: [AVCompositionTrackSegment] = []
        static func pick(_ lanes: inout [Lane], _ r: Range<Int>) -> Int {
            if let i = lanes.firstIndex(where: { $0.end <= r.lowerBound }) { return i }
            lanes.append(Lane()); return lanes.count - 1
        }
        mutating func add(_ id: UUID, _ r: Range<Int>, _ s: [AVCompositionTrackSegment]) { ids.append(id); end = r.upperBound; segments += s }
        /// すき間を空の区間で埋める（先頭から途切れなく並べる必要がある）
        func filled(_ at: (Int) -> CMTime) -> [AVCompositionTrackSegment] {
            var out: [AVCompositionTrackSegment] = [], cursor = CMTime.zero
            for s in segments {
                let t = s.timeMapping.target
                if t.start > cursor { out.append(AVCompositionTrackSegment(timeRange: CMTimeRange(start: cursor, end: t.start))) }
                out.append(s); cursor = t.end
            }
            return out
        }
    }

    static func visible(_ c: Clip, _ windows: [RenderPlan.Window]) -> Range<Int> {
        var lo = c.start, hi = c.end
        for w in windows {
            if w.to.id == c.id { lo = min(lo, w.start) }
            if w.from?.id == c.id { hi = max(hi, w.end) }
        }
        return max(0, lo)..<max(1, lo + 1, hi)
    }

    static func reverseRange(_ c: Clip, _ m: MediaItem, _ windows: [RenderPlan.Window], _ fps: Int) -> ClosedRange<Double> {
        let r = visible(c, windows)
        let a = c.sourceTime(atLocal: Double(r.upperBound - c.start), fps: fps), b = c.sourceTime(atLocal: Double(r.lowerBound - c.start), fps: fps)
        // 少しの調整で作り直さずに済むよう 2 秒刻みに広げる
        let lo = max(0, ((min(a, b)) / 2).rounded(.down) * 2), hi = min(m.duration, (max(a, b) / 2).rounded(.up) * 2)
        return lo...max(lo + 0.1, hi)
    }

    /// 声を整える必要があれば、その範囲と強さ
    static func voice(_ c: Clip, _ m: MediaItem, _ t: Track, _ windows: [RenderPlan.Window], _ fps: Int) -> (range: ClosedRange<Double>, care: VoiceCare)? {
        guard let v = c.audio.voice, !v.isIdle, m.hasAudio, !BuiltInAudio.isBuiltIn(m.path), c.isEnabled, !c.audio.isMuted, !t.isMuted, !c.isReversed, !c.isFrozen else { return nil }
        return (VoiceCleaner.range(c, m, visible(c, windows), fps), v)
    }

    /// コマの間を作る必要があれば、そのもとになるファイルと範囲、1コマをいくつに分けるか
    static func smoothing(_ c: Clip, _ m: MediaItem, _ windows: [RenderPlan.Window], _ p: Project) -> (key: String, base: String, range: ClosedRange<Double>, steps: Int, limit: Int)? {
        guard c.isSmooth, !c.isFrozen, m.kind == .video else { return nil }
        // いちばん遅いところで、1コマにつき何枚ほしいか
        let marks: [Double] = (0...40).map { c.speedCurve.progress(Double($0) / 40) }
        let slow: Double = zip(marks, marks.dropFirst()).map { ($1 - $0) * 40 }.min() ?? 1
        let rate: Double = m.fps > 1 ? m.fps : 30
        let ratio: Double = Double(p.fps) / (rate * max(0.01, c.speed * slow))
        guard ratio > 1.02 else { return nil }
        // ちょうど割り切れない速さでは、細かめに作って進み方のむらを目立たなくする
        let whole = ratio.rounded(), isEven = abs(ratio - whole) < 0.03 && c.speedCurve == .constant
        let want: Double = isEven ? whole : ratio * 2
        let steps: Int = [2, 3, 4, 5, 6, 8, 12].first { Double($0) >= want - 0.01 } ?? 12
        let limit = min(p.settings.width, p.settings.height) > 1080 ? 3840 : 1920
        let used = reverseRange(c, m, windows, p.fps)
        guard c.isReversed else { return (Smoother.key(m.path, used, steps, limit), m.path, used, steps, limit) }
        let base = Reverser.key(m.path, used), all = 0...(used.upperBound - used.lowerBound)
        return (Smoother.key(base, all, steps, limit), base, all, steps, limit)
    }

    /// 1クリップ分の素材と時間の対応。速度カーブは細かく区切り、素材が足りない端は最後のコマで止める。
    private static func spans(_ c: Clip, _ r: Range<Int>, fps: Int, media: CMTimeRange, frame: Double, map: SourceMap, isVideo: Bool) -> [ClipTiming.Span] {
        let begin = media.start.seconds, end = media.end.seconds
        guard end > begin else { return [] }
        func source(_ f: Int) -> Double {
            let s = c.sourceTime(atLocal: Double(f - c.start), fps: fps)
            // 時刻の端数で1つ前のコマが映らないよう、ごくわずかに先を指す
            return begin + map.file(s) + (isVideo ? 0.0004 : 0)
        }
        if c.isFrozen {
            guard isVideo else { return [] }
            // 次のコマにかからないよう、ごく短い区間を引き伸ばす
            let s = source(c.start).clamped(to: begin...max(begin, end - 0.001))
            return [.init(from: r.lowerBound, to: r.upperBound, a: s, b: s + 0.0001)]
        }
        var cuts: Set<Int> = [r.lowerBound, r.upperBound]
        for f in [c.start, c.end] where r.contains(f) { cuts.insert(f) }
        if c.speedCurve != .constant { for f in stride(from: c.start, to: c.end, by: max(2, c.duration / 40)) where r.contains(f) { cuts.insert(f) } }
        // 素材の端をまたぐコマでも区切る（増える向きなので二分探索できる）
        for limit in [begin, end] {
            var lo = r.lowerBound, hi = r.upperBound
            while lo < hi { let m = (lo + hi) / 2; if source(m) < limit { lo = m + 1 } else { hi = m } }
            if r.contains(lo) { cuts.insert(lo) }
            if lo > r.lowerBound { cuts.insert(lo - 1) }
        }
        let edges = cuts.sorted()
        return zip(edges, edges.dropFirst()).compactMap { a, b in
            var s0 = source(a).clamped(to: begin...end), s1 = source(b).clamped(to: begin...end)
            if s1 - s0 < 0.0005 {
                guard isVideo else { return nil }
                s0 = min(s0, end - frame).clamped(to: begin...end); s1 = min(end, s0 + frame)
            }
            return .init(from: a, to: b, a: s0, b: s1)
        }
    }
    private static func segments(_ spans: [ClipTiming.Span], fps: Int, url: URL, track: CMPersistentTrackID) -> [AVCompositionTrackSegment] {
        let scale = CMTimeScale(fps)
        return spans.map { s in
            AVCompositionTrackSegment(url: url, trackID: track, sourceTimeRange: CMTimeRange(start: CMTime(seconds: s.a, preferredTimescale: 90000), end: CMTime(seconds: s.b, preferredTimescale: 90000)),
                                      targetTimeRange: CMTimeRange(start: CMTime(value: CMTimeValue(s.from), timescale: scale), end: CMTime(value: CMTimeValue(s.to), timescale: scale)))
        }
    }

    // MARK: 音量

    struct GainPoint { let clip: UUID; let time: Double; let gain: Double }

    /// BGM を下げる区間（秒）
    static func duckRanges(_ p: Project) -> [ClosedRange<Double>] {
        var raw: [ClosedRange<Double>] = []
        for t in p.tracks where !t.isMuted { for c in t.clips where c.isEnabled && c.audio.ducksMusic && !c.audio.isMuted && c.audio.role != .music {
            guard let m = p.mediaItem(for: c), m.hasAudio else { continue }
            raw.append(p.seconds(c.start)...p.seconds(c.end))
        } }
        var out: [ClosedRange<Double>] = []
        for r in raw.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, r.lowerBound - last.upperBound < 1 { out[out.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound) } else { out.append(r) }
        }
        return out
    }
    static func duck(_ t: Double, _ ranges: [ClosedRange<Double>]) -> Double {
        var g = 1.0
        for r in ranges {
            let down = ((t - (r.lowerBound - 0.3)) / 0.3).clamped(to: 0...1), up = (((r.upperBound + 0.6) - t) / 0.6).clamped(to: 0...1)
            g = min(g, 1 - 0.72 * min(down, up))
        }
        return g
    }

    private static func gains(_ c: Clip, _ t: Track, _ p: Project, _ r: Range<Int>, _ windows: [RenderPlan.Window], _ ducks: [ClosedRange<Double>]) -> [GainPoint] {
        let fps = Double(p.fps)
        let start = Double(c.start), end = Double(c.end)
        var marks: Set<Double> = [Double(r.lowerBound), Double(r.upperBound)]
        func ramp(_ a: Double, _ b: Double, _ n: Int = 4) { for i in 0...n { marks.insert(a + (b - a) * Double(i) / Double(n)) } }
        // つなぎ目のプチッという音を防ぐごく短い上げ下げ
        let tiny = 0.012 * fps
        let fadeIn = max(tiny, Double(c.audio.fadeIn)), fadeOut = max(tiny, Double(c.audio.fadeOut))
        let enter = windows.first { $0.to.id == c.id && $0.from != nil }, leave = windows.first { $0.from?.id == c.id }
        if let w = enter { ramp(Double(w.start), Double(w.end)) } else { ramp(start, start + fadeIn) }
        if let w = leave { ramp(Double(w.start), Double(w.end)) } else { ramp(end - fadeOut, end) }
        if let keys = c.keyframes[AnimProperty.volume.rawValue] {
            for (a, b) in zip(keys, keys.dropFirst()) { ramp(start + Double(a.time), start + Double(b.time), 6) }
            for k in keys { marks.insert(start + Double(k.time)) }
        }
        let ducked = c.audio.role == .music
        if ducked { for d in ducks { ramp((d.lowerBound - 0.3) * fps, d.lowerBound * fps, 2); ramp(d.upperBound * fps, (d.upperBound + 0.6) * fps, 2) } }
        let base = t.volume * p.masterVolume * (c.audio.level ?? 1)
        return marks.filter { $0 >= Double(r.lowerBound) && $0 <= Double(r.upperBound) }.sorted().map { f in
            var g = c.value(.volume, atLocal: f - start) * base
            if let w = enter { g *= sin(((f - Double(w.start)) / Double(w.end - w.start)).clamped(to: 0...1) * .pi / 2) } else { g *= ((f - start) / fadeIn).clamped(to: 0...1) }
            if let w = leave { g *= cos(((f - Double(w.start)) / Double(w.end - w.start)).clamped(to: 0...1) * .pi / 2) } else { g *= ((end - f) / fadeOut).clamped(to: 0...1) }
            if ducked { g *= duck(f / fps, ducks) }
            return GainPoint(clip: c.id, time: f / fps, gain: max(0, g))
        }
    }
}

// MARK: - 合成処理

final class KomaInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let plan: RenderPlan
    let tracks: [UUID: CMPersistentTrackID]
    let timings: [UUID: ClipTiming]
    init(_ range: CMTimeRange, plan: RenderPlan, tracks: [UUID: CMPersistentTrackID], timings: [UUID: ClipTiming], required: [CMPersistentTrackID]) {
        timeRange = range; self.plan = plan; self.tracks = tracks; self.timings = timings; requiredSourceTrackIDs = required.map { NSNumber(value: $0) }
    }
}

final class KomaCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    // HDR や広色域の素材は、受け取る前に AVFoundation に標準の色へ変換してもらう
    let supportsWideColorSourceFrames = false
    let supportsHDRSourceFrames = false
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    private let drawing = DispatchQueue(label: "koma.compositor", qos: .userInitiated)
    private let finishing = DispatchQueue(label: "koma.compositor.finish", qos: .userInitiated)
    /// GPU に積む枚数を抑える
    private let inFlight = DispatchSemaphore(value: 3)
    private let lock = NSLock()
    private var generation = 0

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
    func cancelAllPendingVideoCompositionRequests() { lock.lock(); generation += 1; lock.unlock() }
    private var current: Int { lock.lock(); defer { lock.unlock() }; return generation }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let mine = current
        drawing.async { [self] in
            autoreleasepool {
                guard mine == current else { return request.finishCancelledRequest() }
                guard let job = request.videoCompositionInstruction as? KomaInstruction, let out = request.renderContext.newPixelBuffer() else {
                    return request.finish(with: NSError(domain: "Koma", code: 1, userInfo: [NSLocalizedDescriptionKey: "描画の準備に失敗しました"]))
                }
                let size = request.renderContext.size
                let raw = request.compositionTime.seconds * Double(job.plan.project.fps)
                let frame = abs(raw - raw.rounded()) < 0.001 ? raw.rounded() : raw
                let image = FrameRenderer.shared.render(job.plan, frame: frame, size: size) { clip in
                    guard let id = job.tracks[clip.id] else { return nil }
                    guard let image = request.sourceFrame(byTrackID: id).map({ CIImage(cvPixelBuffer: $0) }) else { return CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)) }
                    guard clip.stabilization != nil, let item = clip.mediaID.flatMap({ job.plan.media[$0] }) else { return image }
                    return Refiner.stabilize(image, clip, item, job.plan.project.fps, job.timings[clip.id], frame: frame)
                }
                FrameRenderer.shared.prefetch(job.plan, from: frame, seconds: 1.5, size: size)
                let target = CIRenderDestination(pixelBuffer: out)
                target.colorSpace = ColorSpaces.video
                target.alphaMode = .none
                for (k, v) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2), (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
                    CVBufferSetAttachment(out, k, v, .shouldPropagate)
                }
                inFlight.wait()
                do {
                    let task = try FrameRenderer.shared.context.startTask(toRender: image, to: target)
                    finishing.async { [self] in
                        _ = try? task.waitUntilCompleted()
                        inFlight.signal()
                        request.finish(withComposedVideoFrame: out)
                    }
                } catch { inFlight.signal(); request.finish(with: error) }
            }
        }
    }
}

// MARK: - 下敷きの黒い動画

enum BlankVideo {
    static let path = "koma:blank"
    private static let lock = NSLock()
    static func file() throws -> URL {
        lock.lock(); defer { lock.unlock() }
        let url = CacheFolder.folder("parts").appendingPathComponent("blank-v1.mov")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mov")
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
        for i in 0...10 {
            while !input.isReadyForMoreMediaData { usleep(1000) }
            guard let b = PixelBuffers.make(64, 64) else { continue }
            CVPixelBufferLockBaseAddress(b, []); memset(CVPixelBufferGetBaseAddress(b), 0, CVPixelBufferGetDataSize(b)); CVPixelBufferUnlockBaseAddress(b, [])
            adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 10))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        return url
    }
}

// MARK: - 逆再生用のファイル

/// 動画を後ろから読んで並べ替えたファイルを作る
enum Reverser {
    static func key(_ path: String, _ r: ClosedRange<Double>) -> String { "reverse:\(path)#\(r.lowerBound)-\(r.upperBound)" }

    static func file(_ path: String, _ r: ClosedRange<Double>) async throws -> URL {
        let url = CacheFolder.folder("reverse-v1").appendingPathComponent(CacheFolder.key(CacheFolder.stamp(path) + "\(r)") + ".mov")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let e = await AssetStore.shared.load(path), let track = e.video else { throw CocoaError(.fileReadCorruptFile) }
        let size = try await track.load(.naturalSize)
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mov")
        try await Task.detached(priority: .userInitiated) { try make(e, track, size, r, temp) }.value
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        return url
    }

    private static func make(_ e: AssetStore.Entry, _ track: AVAssetTrack, _ size: CGSize, _ r: ClosedRange<Double>, _ out: URL) throws {
        let sink = try FrameSink(out, size: size, bitRate: size.width * size.height / e.frameDuration * 0.22)
        let step = 0.8
        var hi = r.upperBound
        let origin = e.videoRange.start.seconds
        while hi > r.lowerBound + 0.0001 {
            let lo = max(r.lowerBound, hi - step)
            let reader = try AVAssetReader(asset: e.asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, AVVideoColorPropertiesKey: FrameSink.color])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: origin + lo, preferredTimescale: 90000), end: CMTime(seconds: origin + hi, preferredTimescale: 90000))
            reader.startReading()
            var frames: [(Double, CVPixelBuffer)] = []
            while let s = output.copyNextSampleBuffer() {
                let t = s.presentationTimeStamp.seconds - origin
                if t >= lo - 0.0001, t < hi - 0.0001, let b = s.imageBuffer { frames.append((t, b)) }
            }
            for (t, b) in frames.reversed() {
                // 逆向きにすると、コマは「次のコマが始まるまで」の側に表示時刻が来る
                try sink.append(b, at: r.upperBound - t - e.frameDuration)
            }
            hi = lo
        }
        try sink.finish(r.upperBound - r.lowerBound)
    }
}
