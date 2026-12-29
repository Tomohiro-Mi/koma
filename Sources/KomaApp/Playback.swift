import AVFoundation
import KomaCore
import KomaRender
import Observation
import SwiftUI

/// 編集内容を再生できる形にして映す
@MainActor @Observable final class Playback {
    @ObservationIgnored let player = AVPlayer()
    private(set) var isPlaying = false
    private(set) var frame = 0
    /// 時間のかかる準備をしているときの説明
    private var note: String?
    /// 映しながら裏で進めている準備の説明
    private var refining: String?
    var status: String? { note ?? refining }
    var isLooping = false
    /// 録音中のように、再生位置を動かしてはいけない間
    @ObservationIgnored var isLocked = false
    var quality = Quality.saved { didSet { UserDefaults.standard.set(quality.rawValue, forKey: "previewQuality"); shownLook = nil; if let p = project { show(p) } } }

    enum Quality: Int, CaseIterable { case light = 360, normal = 540, high = 720, full = 1080
        var label: String { switch self { case .light: "軽い"; case .normal: "ふつう"; case .high: "きれい"; case .full: "そのまま" } }
        static var saved: Quality { Quality(rawValue: UserDefaults.standard.integer(forKey: "previewQuality")) ?? .high }
    }

    @ObservationIgnored private var project: Project?
    @ObservationIgnored private var pending: Project?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var built: BuiltTimeline?
    @ObservationIgnored private var structure: Int?
    @ObservationIgnored private var shownLook: Project?
    @ObservationIgnored private var target: Int?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var refiner: (task: Task<Void, Never>, needs: Set<String>, token: UUID)?
    /// 組み立て直しの間に再生位置が動かないようにする
    @ObservationIgnored private var isSwapping = false

    init() {
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t) }
        }
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            MainActor.assumeIsolated { if item === self?.player.currentItem { self?.reachedEnd() } }
        }
    }

    var duration: Int { project?.duration ?? 0 }
    /// 頼まれた内容をすべて映し終えたか
    var isSettled: Bool { worker == nil && refiner == nil && !isSeeking && target == nil }

    private func tick(_ t: CMTime) {
        guard isPlaying, !isSwapping, !isSeeking, let p = project, t.isNumeric else { return }
        frame = min(max(0, p.duration - 1), Int((t.seconds * Double(p.fps) + 0.001).rounded(.down)))
    }
    private func reachedEnd() {
        if isLooping, !isLocked { seek(0); player.play() } else { isPlaying = false; frame = max(0, duration - 1) }
    }

    // MARK: 操作

    func toggle() { isPlaying ? pause() : play() }
    func play() {
        guard duration > 0, !isLocked else { return }
        if frame >= duration - 1 { seek(0) }
        isPlaying = true
        player.play()
    }
    func pause() { if isLocked { return }; player.pause(); isPlaying = false }

    /// 素早く動かしても固まらないよう、最後に頼まれた位置だけを追いかける
    func seek(_ f: Int) {
        if isLocked { return }
        let to = min(max(0, f), max(0, duration))
        frame = to; target = to
        chase()
    }
    private func chase() {
        guard !isSeeking, !isSwapping, let t = target, let p = project, let item = player.currentItem else { return }
        target = nil; isSeeking = true
        let time = CMTime(value: CMTimeValue(min(t, max(0, p.duration - 1))), timescale: CMTimeScale(p.fps))
        item.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.isSeeking = false; self?.chase() } }
        }
    }

    // MARK: 反映

    func close() { isLocked = false; pause(); refiner?.task.cancel(); refiner = nil; refining = nil; worker?.cancel(); worker = nil; pending = nil; project = nil; built = nil; structure = nil; shownLook = nil; player.replaceCurrentItem(with: nil); frame = 0; note = nil }

    /// 続けて呼ばれても、いちばん新しい内容だけを反映する
    func show(_ p: Project) {
        project = p; pending = p
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let next = self.pending, !Task.isCancelled {
                self.pending = nil
                await self.apply(next)
                self.refine(next)
                try? await Task.sleep(for: .milliseconds(30))
            }
            self?.worker = nil
        }
    }

    /// なめらかなスローと手ぶれ補正は、そのまま映しながら裏で用意し、できたら映し直す
    private func refine(_ p: Project) {
        let needs = Refiner.signature(p)
        if let r = refiner { if !needs.isEmpty, needs.isSubset(of: r.needs) { return }; r.task.cancel(); refiner = nil; refining = nil }
        guard !needs.isEmpty else { return }
        let token = UUID()
        let task = Task { [weak self] in
            // つまみを動かしている間は始めない
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await Refiner.run(p) { s in Task { @MainActor in if self?.refiner?.token == token { self?.refining = s } } }
            guard let self, self.refiner?.token == token else { return }
            self.refiner = nil; self.refining = nil; self.shownLook = nil
            if let now = self.project { self.show(now) }
        }
        refiner = (task, needs, token)
    }

    private var renderSize: CGSize {
        guard let s = project?.settings else { return .zero }
        let short = Double(min(s.width, s.height)), k = quality == .full ? 1 : min(1, Double(quality.rawValue) / short)
        return CGSize(width: (Double(s.width) * k / 2).rounded() * 2, height: (Double(s.height) * k / 2).rounded() * 2)
    }

    private func apply(_ p: Project) async {
        let size = renderSize
        if let built, structure == CompositionBuilder.structure(p), let item = player.currentItem {
            if let last = shownLook, last == p { return }
            let plan = RenderPlan(p)
            let look = await Task.detached(priority: .userInitiated) { () -> (AVVideoComposition, AVAudioMix?) in (built.videoComposition(plan, size: size), CompositionBuilder.build(p).audioMix) }.value
            guard player.currentItem === item, !Task.isCancelled else { return }
            item.videoComposition = look.0
            item.audioMix = look.1
            shownLook = p
            if !isPlaying { target = frame; chase() }
            return
        }
        let slow = Task { [weak self] in try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { self?.note = "素材を準備しています" } }
        await CompositionBuilder.prepare(p) { [weak self] s in Task { @MainActor in self?.note = s } }
        let plan = RenderPlan(p)
        let made = await Task.detached(priority: .userInitiated) { () -> (BuiltTimeline, AVVideoComposition) in let b = CompositionBuilder.build(p); return (b, b.videoComposition(plan, size: size)) }.value
        slow.cancel(); note = nil
        guard !Task.isCancelled, project?.id == p.id else { return }
        let item = AVPlayerItem(asset: made.0.composition)
        item.videoComposition = made.1
        item.audioMix = made.0.audioMix
        item.audioTimePitchAlgorithm = .spectral
        let wasPlaying = isPlaying
        isSwapping = true
        player.pause()
        built = made.0; structure = CompositionBuilder.structure(p); shownLook = p
        let at = min(frame, max(0, p.duration - 1))
        await item.seek(to: CMTime(value: CMTimeValue(at), timescale: CMTimeScale(p.fps)), toleranceBefore: .zero, toleranceAfter: .zero)
        player.replaceCurrentItem(with: item)
        isSwapping = false; isSeeking = false
        if wasPlaying { player.play() } else { target = frame; chase() }
    }
}
