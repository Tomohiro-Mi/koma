import AVFoundation
import CoreImage
import Foundation
import KomaCore

/// 再生・書き出しに渡せる形に組み立てたタイムライン
public struct BuiltTimeline: @unchecked Sendable {
    public let composition: AVComposition
    public let audioMix: AVAudioMix?
    public let duration: Int
    public let fps: FrameRate
    let audioTracks: [UUID: CMPersistentTrackID]
    let videoTracks: [UUID: CMPersistentTrackID]
    let colorHints:[UUID:VideoSignal]
    let blank: CMPersistentTrackID
    let timings: [UUID: ClipTiming]

    public var time: CMTime { fps.time(duration) }

    /// 見た目の情報だけを差し替えられるよう、映像の合成指示は別に作る
    public func videoComposition(_ plan: RenderPlan, size: CGSize, fps outputFPS: FrameRate? = nil) -> AVVideoComposition {
        var v = AVVideoComposition.Configuration()
        let override = !colorHints.isEmpty || plan.project.usesColorFlow || plan.inputRows.contains { row in row.track.clips.contains { ($0.gradeGraph?.source ?? .auto) != .auto } }
        if plan.master.deep { v.customVideoCompositorClass = DeepCompositor.self }
        else { v.customVideoCompositorClass = override ? InputCompositor.self : KomaCompositor.self }
        v.renderSize = size
        v.frameDuration = (outputFPS ?? fps).time(1)
        v.colorPrimaries = plan.master.color.primaries
        v.colorTransferFunction = plan.master.color.transfer
        v.colorYCbCrMatrix = plan.master.color.matrix
        // 必要な映像の組み合わせが変わるところで区切る
        var cuts: Set<Int> = [0, duration]
        // 同じレーン上のクリップは同時に現れない。境界で終了→開始の順に更新する。
        var starts: [Int: [CMPersistentTrackID]] = [:], stops = starts
        for row in plan.inputRows { for c in row.track.clips { if let id = videoTracks[c.id] {
            let r = plan.visibleRange(c, in: row.byClip[c.id] ?? []).clamped(to: 0..<max(1, duration))
            guard !r.isEmpty else { continue }
            starts[r.lowerBound, default: []].append(id)
            stops[r.upperBound, default: []].append(id)
            cuts.insert(r.lowerBound); cuts.insert(r.upperBound)
        } } }
        let edges = cuts.sorted()
        var active: Set<CMPersistentTrackID> = []
        v.instructions = zip(edges, edges.dropFirst()).map { a, b in
            active.subtract(stops[a] ?? [])
            active.formUnion(starts[a] ?? [])
            let ids = active.sorted()
            return KomaInstruction(CMTimeRange(start: fps.time(a), end: fps.time(b)),
                                   plan: plan, tracks: videoTracks, timings: timings, colorHints:colorHints, required: ids.isEmpty ? [blank] : ids)
        }
        return AVVideoComposition(configuration: v)
    }
}

public enum CompositionBuilder {
    /// 素材を開き、逆再生用のファイルなど時間のかかるものを用意する。読めなかった素材を返す。
    @discardableResult public static func prepare(_ project: Project, progress: (@Sendable (String) -> Void)? = nil) async -> [MediaItem] {
        let project = project.renderTimeline
        await AssetStore.shared.load(BlankVideo.path, url: try? BlankVideo.file())
        var failed: [MediaItem] = []
        let used = Set(project.tracks.lazy.flatMap(\.clips).compactMap(\.mediaID))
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
        for t in project.tracks where !t.isMuted {
            for c in t.clips where c.isEnabled && !c.audio.isMuted && c.usesReverseAudio {
                guard let m = project.mediaItem(for:c),let cache = ReverseSound(c,item:m,fps:project.fps),cache.asset == nil else { continue }
                progress?("「\(m.name)」の音声を逆再生用に準備中")
                do { try await cache.prepare() }
                catch { if !failed.contains(where:{ $0.id == m.id }) { failed.append(m) } }
            }
        }
        return failed
    }

    /// 映像と音のつなぎ方に関わる部分だけの指紋。変わらなければ見た目だけの差し替えで済む。
    public static func structure(_ p: Project) -> Int {
        let p = p.renderTimeline
        var h = Hasher()
        h.combine(p.fps); h.combine(p.duration)
        let sources = Dictionary(p.media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for t in p.tracks {
            h.combine(t.kind); h.combine(t.isHidden); h.combine(t.isMuted)
            let transitions = t.kind == .video ? RenderPlan.windows(t) : []
            // Only effects that read handles need the per-clip lookup.
            var near: [UUID:[RenderPlan.Window]]?
            for w in transitions { h.combine(w.start); h.combine(w.end); h.combine(w.fromID); h.combine(w.toID) }
            for c in t.clips {
                guard let id = c.mediaID, let m = sources[id], m.kind != .photo else { continue }
                let windows: [RenderPlan.Window]
                if !transitions.isEmpty && (c.isSmooth || c.isReversed || c.audio.voice != nil) {
                    if near == nil { near = RenderPlan.index(transitions) }
                    windows = near?[c.id] ?? []
                } else { windows = [] }
                h.combine(c.id); h.combine(m.path); h.combine(c.start); h.combine(c.duration); h.combine(c.isEnabled)
                h.combine(c.sourceStart); h.combine(c.speed); h.combine(c.speedCurve);h.combine(c.timeMap); h.combine(c.isReversed)
                h.combine(c.isFrozen)
                if m.kind == .video, let s = smoothing(c, m, windows, p) { h.combine(s.key); h.combine(AssetStore.shared.entry(s.key) != nil) }
                h.combine(m.hasAudio && !c.audio.isMuted)
                if m.hasAudio { h.combine(c.audio.role); h.combine(c.audio.routing) }
                h.combine(AssetStore.shared.entry(m.path) != nil)
                if let v = voice(c, m, t, windows, p.fps) { let k = VoiceCleaner.key(m.path, v.range, v.care,stream:c.audio.patch.stream); h.combine(k); h.combine(AssetStore.shared.entry(k) != nil) }
                if let flip = ReverseSound(c,item:m,fps:p.fps) { h.combine(flip.asset?.audio != nil) }
                if c.isReversed { h.combine(AssetStore.shared.entry(Reverser.key(m.path, reverseRange(c, m, windows, p.fps))) != nil) }
            }
        }
        return h.finalize()
    }

    /// prepare 済みの素材だけで組み立てる。素材が増えてもすぐ終わる。
    public static func build(_ project: Project, stem: AudioRole? = nil, previews: PreviewFiles = .init(), onlySound: UUID? = nil) -> BuiltTimeline {
        let project = project.renderTimeline
        let fps = project.fps, total = max(1, project.duration)
        let comp = AVMutableComposition()
        func at(_ f: Int) -> CMTime { fps.time(f) }

        // 何も映らない区間でも合成処理が呼ばれるよう、全長の黒い動画を敷いておく
        var blankID = kCMPersistentTrackID_Invalid
        if let b = AssetStore.shared.entry(BlankVideo.path), let bt = b.video, let track = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            track.segments = [AVCompositionTrackSegment(url: b.asset.url, trackID: bt.trackID, sourceTimeRange: b.videoRange, targetTimeRange: CMTimeRange(start: .zero, duration: at(total)))]
            blankID = track.trackID
        }

        var videoLanes: [Lane] = [], audioLanes: [Lane] = []
        var videoTracks: [UUID: CMPersistentTrackID] = [:]
        var colorHints = [UUID:VideoSignal]()
        var timings: [UUID: ClipTiming] = [:]
        var volumes: [Int: [GainPoint]] = [:]
        let ducks = duckRanges(project)

        let sources = Dictionary(project.media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for t in project.tracks {
            let near = RenderPlan.index(t.kind == .video ? RenderPlan.windows(t) : [])
            for c in t.clips where c.isEnabled && (onlySound == nil || onlySound == c.id) {
                guard let id = c.mediaID, let m = sources[id], m.kind != .photo else { continue }
                let windows = near[c.id] ?? []
                let r = visible(c, windows)
                if stem == nil && onlySound == nil, m.kind == .video, t.kind == .video, !t.isHidden {
                    var source = previews.entry(m) ?? AssetStore.shared.entry(m.path)
                    var map = SourceMap(frame: source?.frameDuration ?? 1 / 30)
                    if c.isReversed {
                        let rr = reverseRange(c, m, windows, fps)
                        source = AssetStore.shared.entry(Reverser.key(m.path, rr)); map.upper = rr.upperBound
                    }
                    if let s = smoothing(c, m, windows, project), let e = AssetStore.shared.entry(s.key) {
                        source = e; map.base = s.range.lowerBound; map.steps = s.steps
                    }
                    if let s = source, let v = s.video {
                        if let hint = s.colorHint { colorHints[c.id] = hint }
                        let lane = Lane.pick(&videoLanes, r)
                        let spans = spans(c, r, fps: fps, media: s.videoRange, frame: s.frameDuration, map: map, isVideo: true)
                        let start = s.videoRange.start.seconds
                        timings[c.id] = ClipTiming(map: map, spans: spans.map { .init(from: $0.from, to: $0.to, a: $0.a - start, b: $0.b - start) })
                        videoLanes[lane].add(c.id, r, segments(spans, fps: fps, url: s.asset.url, track: v.trackID))
                    }
                }
                if stem == nil || c.audio.role == stem, m.hasAudio, !c.audio.isMuted, !t.isMuted, c.audibleTime, var s = previews.sound(m), s.streams.indices.contains(c.audio.patch.stream) {
                    var a = s.streams[c.audio.patch.stream]
                    var map = SourceMap()
                    if let v = voice(c, m, t, windows, fps), let e = AssetStore.shared.entry(VoiceCleaner.key(m.path, v.range, v.care,stream:c.audio.patch.stream)), let made = e.audio { s = e; a = made; map.base = v.range.lowerBound }
                    let sound = soundSegments(c,r,fps:fps,media:s.range(a),map:map,url:s.asset.url,track:a.trackID,reverse:ReverseSound(c,item:m,fps:fps))
                    guard !sound.isEmpty else { continue }
                    let lane = Lane.pick(&audioLanes, r, role: c.audio.role, patch:c.audio.patch.lane)
                    audioLanes[lane].add(c.id, r, sound)
                    volumes[lane, default: []] += gains(c, t, project, r, windows, ducks)
                }
            }
        }
        for lane in videoLanes {
            guard let track = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            track.segments = lane.filled(at)
            for id in lane.ids { videoTracks[id] = track.trackID }
        }
        var audioTracks: [UUID: CMPersistentTrackID] = [:]
        var levels: [CMPersistentTrackID: [GainPoint]] = [:], strips: [CMPersistentTrackID: ChannelStrip] = [:], patches = [CMPersistentTrackID: AudioPatch]()
        for (i, lane) in audioLanes.enumerated() {
            guard let track = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            track.segments = lane.filled(at)
            for id in lane.ids { audioTracks[id] = track.trackID }
            levels[track.trackID] = volumes[i] ?? []
            if let role = lane.role { strips[track.trackID] = project.mix[role] }
            patches[track.trackID] = lane.patch
        }
        return BuiltTimeline(composition: comp, audioMix: mix(levels, strips, patches, in: comp), duration: total, fps: fps, audioTracks: audioTracks, videoTracks: videoTracks, colorHints:colorHints, blank: blankID, timings: timings)
    }

    private static func mix(_ levels: [CMPersistentTrackID: [GainPoint]], _ strips: [CMPersistentTrackID: ChannelStrip], _ patches: [CMPersistentTrackID:AudioPatch], in composition: AVComposition) -> AVAudioMix? {
        guard !levels.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = composition.tracks(withMediaType: .audio).compactMap { track in
            guard let points = levels[track.trackID] else { return nil }
            let p = AVMutableAudioMixInputParameters(track: track)
            let patch = patches[track.trackID] ?? .init()
            p.audioTimePitchAlgorithm = patch.varispeed ? .varispeed : .spectral
            if points.allSatisfy({ $0.gain == 0 }) {
                p.setVolume(0, at: .zero)
                return p
            }
            let strip = strips[track.trackID] ?? ChannelStrip()
            if points.count > 96 || strip.hasProcessing || patch.processing, let processor = ChannelTap.make(strip, patch:patch, points: points) {
                p.audioTapProcessor = processor
                return p
            }
            for (a, b) in zip(points, points.dropFirst()) where a.clip == b.clip && b.time > a.time {
                p.setVolumeRamp(fromStartVolume: Float(a.gain), toEndVolume: Float(b.gain),
                                timeRange: CMTimeRange(start: CMTime(seconds: a.time, preferredTimescale: 48000), end: CMTime(seconds: b.time, preferredTimescale: 48000)))
            }
            return p
        }
        return mix
    }

    /// 構造が一致する場合だけ呼ぶ。新しい AVComposition を生成せず既存レーンの音量を更新する。
    public static func audioMix(_ project: Project, like built: BuiltTimeline) -> AVAudioMix? {
        guard !built.audioTracks.isEmpty else { return nil }
        let project = project.renderTimeline
        let ducks = duckRanges(project)
        var levels: [CMPersistentTrackID: [GainPoint]] = [:], strips: [CMPersistentTrackID: ChannelStrip] = [:], patches = [CMPersistentTrackID: AudioPatch]()
        for t in project.tracks {
            let near = RenderPlan.index(t.kind == .video ? RenderPlan.windows(t) : [])
            for c in t.clips {
                guard let id = built.audioTracks[c.id] else { continue }
                let windows = near[c.id] ?? []
                if strips[id] == nil { strips[id] = project.mix[c.audio.role]; patches[id] = c.audio.patch.lane }
                levels[id, default: []] += gains(c, t, project, visible(c, windows), windows, ducks)
            }
        }
        return mix(levels, strips, patches, in: built.composition)
    }

    /// 見た目だけを変える操作で音声のゲインカーブを再生成しない。
    public static func sameMix(_ a: Project, _ b: Project) -> Bool {
        guard a.masterVolume == b.masterVolume, a.mixer == b.mixer, a.tracks.count == b.tracks.count else { return false }
        for (l, r) in zip(a.tracks, b.tracks) {
            guard l.volume == r.volume, l.clips.count == r.clips.count else { return false }
            for i in l.clips.indices where l.clips[i].mediaID != nil || r.clips[i].mediaID != nil {
                let x = l.clips[i], y = r.clips[i]
                if x.id != y.id || x.audio != y.audio || x.keyframes["volume"] != y.keyframes["volume"] { return false }
            }
        }
        return true
    }

    // MARK: 割り付け

    private struct Lane {
        var end = 0
        var role: AudioRole?
        var patch = AudioPatch()
        var ids: [UUID] = []
        var segments: [AVCompositionTrackSegment] = []
        static func pick(_ lanes: inout [Lane], _ r: Range<Int>, role: AudioRole? = nil, patch: AudioPatch = .init()) -> Int {
            if let i = lanes.firstIndex(where: { $0.role == role && $0.patch == patch && $0.end <= r.lowerBound }) { return i }
            lanes.append(Lane(role: role,patch:patch)); return lanes.count - 1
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
            if w.toID == c.id { lo = min(lo, w.start) }
            if w.fromID == c.id { hi = max(hi, w.end) }
        }
        return max(0, lo)..<max(1, lo + 1, hi)
    }

    static func reverseRange(_ c: Clip, _ m: MediaItem, _ windows: [RenderPlan.Window], _ fps: FrameRate) -> ClosedRange<Double> {
        let r = visible(c, windows)
        let range = c.sourceWindow(r,fps:fps)
        let a = range.lowerBound,b = range.upperBound
        // 少しの調整で作り直さずに済むよう 2 秒刻みに広げる
        let lo = max(0, ((min(a, b)) / 2).rounded(.down) * 2), hi = min(m.duration, (max(a, b) / 2).rounded(.up) * 2)
        return lo...max(lo + 0.1, hi)
    }

    /// 声を整える必要があれば、その範囲と強さ
    static func voice(_ c: Clip, _ m: MediaItem, _ t: Track, _ windows: [RenderPlan.Window], _ fps: FrameRate) -> (range: ClosedRange<Double>, care: VoiceCare)? {
        guard let v = c.audio.voice, !v.isIdle, m.hasAudio, !BuiltInAudio.isBuiltIn(m.path), c.isEnabled, !c.audio.isMuted, !t.isMuted, !c.isReversed, !c.isFrozen else { return nil }
        return (VoiceCleaner.range(c, m, visible(c, windows), fps), v)
    }

    /// コマの間を作る必要があれば、そのもとになるファイルと範囲、1コマをいくつに分けるか
    static func smoothing(_ c: Clip, _ m: MediaItem, _ windows: [RenderPlan.Window], _ p: Project) -> (key: String, base: String, range: ClosedRange<Double>, steps: Int, limit: Int)? {
        guard c.isSmooth, !c.isFrozen, m.kind == .video else { return nil }
        // いちばん遅いところで、1コマにつき何枚ほしいか
        let marks: [Double] = (0...40).map { c.speedCurve.progress(Double($0) / 40) }
        var slow = zip(marks,marks.dropFirst()).map { ($1-$0)*40 }.min() ?? 1
        if let curve = c.timeMap {
            let ratios = (0..<72).map { abs(curve.speed(at:(Double($0)+0.5)/72,duration:Double(c.duration)/Double(p.fps))) }
            guard let positive = ratios.filter({$0 > 0.0001}).min() else { return nil }
            slow = positive/max(c.speed,0.0001)
        }
        let rate: Double = m.fps > 1 ? m.fps : 30
        let ratio: Double = Double(p.fps) / (rate * max(0.01, c.speed * slow))
        guard ratio > 1.02 else { return nil }
        // ちょうど割り切れない速さでは、細かめに作って進み方のむらを目立たなくする
        let whole = ratio.rounded(), isEven = abs(ratio - whole) < 0.03 && !c.hasTimeCurve
        let want: Double = isEven ? whole : ratio * 2
        let steps: Int = [2, 3, 4, 5, 6, 8, 12].first { Double($0) >= want - 0.01 } ?? 12
        let limit = min(p.settings.width, p.settings.height) > 1080 ? 3840 : 1920
        let used = reverseRange(c, m, windows, p.fps)
        guard c.isReversed else { return (Smoother.key(m.path, used, steps, limit), m.path, used, steps, limit) }
        let base = Reverser.key(m.path, used), all = 0...(used.upperBound - used.lowerBound)
        return (Smoother.key(base, all, steps, limit), base, all, steps, limit)
    }

    /// 1クリップ分の素材と時間の対応。速度カーブは細かく区切り、素材が足りない端は最後のコマで止める。
    private static func spans(_ c: Clip, _ r: Range<Int>, fps: FrameRate, media: CMTimeRange, frame: Double, map: SourceMap, isVideo: Bool) -> [ClipTiming.Span] {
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
        if c.timeMap != nil { return timeMappedVideo(c,range:r,fps:fps,media:media,map:map,frame:frame) }
        var cuts: Set<Int> = [r.lowerBound, r.upperBound]
        for f in [c.start, c.end] where r.contains(f) { cuts.insert(f) }
        if c.speedCurve != .constant { for i in c.mappingCuts(fps:fps) where r.contains(c.start+i) { cuts.insert(c.start+i) } }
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
    private static func segments(_ spans: [ClipTiming.Span], fps: FrameRate, url: URL, track: CMPersistentTrackID) -> [AVCompositionTrackSegment] {
        // CMTime(seconds:) truncates a Double a tick either side of a frame boundary.
        // A tiny mismatch is enough for AVFoundation to insert a pitch processor at a cut.
        // Use an integral tick per 48 kHz sample and per project frame, with one rounding.
        let ticks = fps.soundScale
        func sourceTime(_ seconds: Double) -> CMTime {
            CMTime(value: CMTimeValue((seconds * Double(ticks)).rounded()), timescale: CMTimeScale(ticks))
        }
        return spans.map { s in
            AVCompositionTrackSegment(url: url, trackID: track, sourceTimeRange: CMTimeRange(start: sourceTime(s.a), end: sourceTime(s.b)),
                                      targetTimeRange: CMTimeRange(start: fps.time(s.from), end: fps.time(s.to)))
        }
    }

    // MARK: 音量

    struct GainPoint { let clip: UUID; let time: Double; let gain: Double }

    /// BGM を下げる区間（秒）
    static func duckRanges(_ p: Project) -> [ClosedRange<Double>] {
        var raw: [ClosedRange<Double>] = []
        let settings = p.mix
        guard settings.duckAmount > 0 else { return [] }
        let audio = Set(p.media.lazy.filter(\.hasAudio).map(\.id))
        for t in p.tracks where !t.isMuted && t.volume > 0 { for c in t.clips where c.isEnabled && c.audio.ducksMusic && !c.audio.isMuted && c.audio.role != .music {
            guard let id = c.mediaID, audio.contains(id), c.audibleTime,
                  settings.isAudible(c.audio.role), c.audio.volume > 0 || c.hasKeyframes(.volume) else { continue }
            let d = c.audio.patch.seconds
            raw.append(max(p.seconds(c.start),p.seconds(c.start)+d)...max(p.seconds(c.start),p.seconds(c.start)+d,p.seconds(c.end)+min(0,d)))
        } }
        var out: [ClosedRange<Double>] = []
        for r in raw.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, r.lowerBound - last.upperBound < settings.lead + settings.tail + 0.1 { out[out.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound) } else { out.append(r) }
        }
        return out
    }
    static func duck(_ t: Double, _ ranges: [ClosedRange<Double>], _ settings: MixerSettings = MixerSettings()) -> Double {
        var g = 1.0
        for r in ranges {
            let down = ((t - (r.lowerBound - settings.lead)) / settings.lead).clamped(to: 0...1)
            let up = (((r.upperBound + settings.tail) - t) / settings.tail).clamped(to: 0...1)
            g = min(g, 1 - settings.duckAmount.clamped(to: 0...1) * min(down, up))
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
        let enter = windows.first { $0.toID == c.id && $0.fromID != nil }, leave = windows.first { $0.fromID == c.id }
        if let w = enter { ramp(Double(w.start), Double(w.end)) } else { ramp(start, start + fadeIn) }
        if let w = leave { ramp(Double(w.start), Double(w.end)) } else { ramp(end - fadeOut, end) }
        let volumeKeys = c.keyframes[AnimProperty.volume.rawValue]
        if let keys = volumeKeys {
            for (a, b) in zip(keys, keys.dropFirst()) {
                if b.easing == .hold && b.bezier == nil {
                    marks.insert(start + Double(b.time) - fps / 48000)
                } else {
                    let subdivisions = b.bezier != nil || b.easing == .bounce ? 32 : 10
                    ramp(start + Double(a.time), start + Double(b.time), subdivisions)
                }
            }
            for k in keys { marks.insert(start + Double(k.time)) }
        }
        let settings = p.mix
        let ducked = c.audio.role == .music && !ducks.isEmpty
        if ducked { for d in ducks where (d.upperBound + settings.tail) * fps >= Double(r.lowerBound) && (d.lowerBound - settings.lead) * fps <= Double(r.upperBound) {
            ramp((d.lowerBound - settings.lead) * fps, d.lowerBound * fps, 2)
            ramp(d.upperBound * fps, (d.upperBound + settings.tail) * fps, 2)
        } }
        let base = t.volume * p.masterVolume * (c.audio.level ?? 1) * settings.gain(c.audio.role)
        return marks.filter { $0 >= Double(r.lowerBound) && $0 <= Double(r.upperBound) }.sorted().map { f in
            var g = (volumeKeys.flatMap { KeyframeMath.value($0, at: f - start) } ?? c.audio.volume) * base
            if let w = enter { g *= sin(((f - Double(w.start)) / Double(w.end - w.start)).clamped(to: 0...1) * .pi / 2) } else { g *= ((f - start) / fadeIn).clamped(to: 0...1) }
            if let w = leave { g *= cos(((f - Double(w.start)) / Double(w.end - w.start)).clamped(to: 0...1) * .pi / 2) } else { g *= ((end - f) / fadeOut).clamped(to: 0...1) }
            if ducked { g *= duck(f / fps, ducks, settings) }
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
    let colorHints:[UUID:VideoSignal]
    let timings: [UUID: ClipTiming]
    init(_ range: CMTimeRange, plan: RenderPlan, tracks: [UUID: CMPersistentTrackID], timings: [UUID: ClipTiming], colorHints:[UUID:VideoSignal], required: [CMPersistentTrackID]) {
        timeRange = range; self.plan = plan; self.tracks = tracks;self.colorHints = colorHints; self.timings = timings; requiredSourceTrackIDs = required.map { NSNumber(value: $0) }
    }
}

class KomaCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    // HDR や広色域の素材は、受け取る前に AVFoundation に標準の色へ変換してもらう
    var supportsWideColorSourceFrames:Bool { false }
    var supportsHDRSourceFrames:Bool { false }
    var sourcePixelBufferAttributes: [String: any Sendable]? { [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ] }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true,
    ] }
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
                let profile = job.plan.master
                let renderer = profile.deep ? FrameRenderer.wide : FrameRenderer.shared
                let image = renderer.render(job.plan, frame: frame, size: size) { clip in
                    guard let id = job.tracks[clip.id] else { return nil }
                    guard let raw = request.sourceFrame(byTrackID:id) else { return CIImage(color:.black).cropped(to:CGRect(origin:.zero,size:size)) }
                    let image = SourceColor.image(raw,clip:clip,master:profile,hint:job.colorHints[clip.id],managed:supportsHDRSourceFrames,coded:job.plan.project.flowInput(clip) != nil)
                    guard clip.stabilization != nil, let item = clip.mediaID.flatMap({ job.plan.media[$0] }) else { return image }
                    return Refiner.stabilize(image, clip, item, job.plan.project.fps, job.timings[clip.id], frame: frame)
                }
                FrameRenderer.shared.prefetch(job.plan, from: frame, seconds: 1.5, size: size)
                let target = CIRenderDestination(pixelBuffer: out)
                target.colorSpace = profile.color.space
                target.alphaMode = profile.alpha ? .premultiplied : .none
                profile.color.tag(out)
                inFlight.wait()
                do {
                    let task = try renderer.context.startTask(toRender: image, to: target)
                    finishing.async { [self] in
                        defer { inFlight.signal() }
                        do {
                            _ = try task.waitUntilCompleted()
                            request.finish(withComposedVideoFrame:out)
                        } catch { request.finish(with:error) }
                    }
                } catch { inFlight.signal(); request.finish(with: error) }
            }
        }
    }
}

/// Color-managed camera sources and half-float output are negotiated only for
/// high-bit-depth masters. Existing real-time previews keep their cheaper path.
class InputCompositor:KomaCompositor,@unchecked Sendable {
    @objc var canConformColorOfSourceFrames:Bool { true }
    override var supportsWideColorSourceFrames:Bool { true }
    override var supportsHDRSourceFrames:Bool { true }
    override var sourcePixelBufferAttributes:[String:any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String:[kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_64RGBAHalf,kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,kCVPixelFormatType_32BGRA],
            kCVPixelBufferMetalCompatibilityKey as String:true]
    }
}
final class DeepCompositor:InputCompositor,@unchecked Sendable {
    override var requiredPixelBufferAttributesForRenderContext:[String:any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_64RGBAHalf,kCVPixelBufferMetalCompatibilityKey as String:true]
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
        defer { try? FileManager.default.removeItem(at: temp) }
        try await MediaWork.perform { flag in try make(e, track, size, r, temp, flag) }
        try Task.checkCancellation()
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        return url
    }

    private static func make(_ e: AssetStore.Entry, _ track: AVAssetTrack, _ size: CGSize, _ r: ClosedRange<Double>, _ out: URL,
                             _ flag: MediaWork.Cancellation) throws {
        let sink = try FrameSink(out, size: size, bitRate: size.width * size.height / e.frameDuration * 0.22)
        var finished = false
        defer { if !finished { sink.cancel() } }
        // 4K/60p の逆再生でも一度に保持する復号フレームの合計をおおむね 96 MB に抑える。
        let pixelBytes = max(1, size.width * size.height * 1.5)
        let step = min(0.8, max(1, floor(96*1024*1024/pixelBytes)) * max(e.frameDuration, 1.0/240))
        var hi = r.upperBound
        let origin = e.videoRange.start.seconds
        while hi > r.lowerBound + 0.0001 {
            try flag.check()
            let lo = max(r.lowerBound, hi - step)
            let reader = try AVAssetReader(asset: e.asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, AVVideoColorPropertiesKey: FrameSink.color])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: origin + lo, preferredTimescale: 90000), end: CMTime(seconds: origin + hi, preferredTimescale: 90000))
            guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
            defer { if reader.status == .reading { reader.cancelReading() } }
            var frames: [(Double, CVPixelBuffer)] = []
            while let s = output.copyNextSampleBuffer() {
                try flag.check()
                let t = s.presentationTimeStamp.seconds - origin
                if t >= lo - 0.0001, t < hi - 0.0001, let b = s.imageBuffer { frames.append((t, b)) }
            }
            guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
            for (t, b) in frames.reversed() {
                try flag.check()
                // 逆向きにすると、コマは「次のコマが始まるまで」の側に表示時刻が来る
                try sink.append(b, at: r.upperBound - t - e.frameDuration)
            }
            hi = lo
        }
        try sink.finish(r.upperBound - r.lowerBound)
        finished = true
    }
}
