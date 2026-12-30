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
    private(set) var shuttle:Float = 0
    @ObservationIgnored private var stepping:Task<Void,Never>?
    /// 時間のかかる準備をしているときの説明
    private var note: String?
    /// 映しながら裏で進めている準備の説明
    private var refining: String?
    var status: String? { note ?? refining }
    var isLooping = false
    private(set) var audition: Range<Int>?
    /// 録音中のように、再生位置を動かしてはいけない間
    @ObservationIgnored var isLocked = false
    /// 出力先の色。外部モニターだけ、HDR や P3 にする。
    var master = MasterSignal() { didSet { if master != oldValue { shownLook = nil; if let p = project { show(p) } } } }
    /// 主画面とは別に動くとき、画質を設定に残さない
    @ObservationIgnored var isSecondary = false
    var quality = Quality.saved { didSet { if !isSecondary { UserDefaults.standard.set(quality.rawValue, forKey: "previewQuality") }; shownLook = nil; if let p = project { show(p) } } }

    private(set) var previews = PreviewFiles()
    var prefersProxies = UserDefaults.standard.object(forKey: "useProxy") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(prefersProxies, forKey: "useProxy")
            if let project { show(project) }
        }
    }
    var usingProxies: Bool { prefersProxies && previews.count > 0 && quality != .full }
    var proxyOnScreen:Bool {
        guard usingProxies,let project else { return false }
        return project.tracks.contains { t in
            guard t.kind == .video, !t.isHidden, let c = t.clip(at:frame),c.isEnabled,!c.isReversed,
                  let item = project.mediaItem(for:c) else { return false }
            return previews.contains(item)
        }
    }
    var offlineProxyOnScreen: Bool {
        guard usingProxies,let project else { return false }
        return project.tracks.contains { t in
            guard t.kind == .video,!t.isHidden,let c = t.clip(at:frame),c.isEnabled,let m = project.mediaItem(for:c) else { return false }
            return previews.offline(m)
        }
    }
    @ObservationIgnored private var list = [String]()
    @ObservationIgnored private var linking: Task<Void, Never>?
    @ObservationIgnored private var builtPreviews = PreviewFiles()

    func reloadProxies() {
        linking?.cancel(); linking = nil
        guard let media = project?.media, !list.isEmpty else { previews = .init(); return }
        let policy = project?.previewOptions ?? ProxyOptions()
        let chosen = project?.previewOptions?.longEdge ?? UserDefaults.standard.integer(forKey:"proxyEdge")
        linking = Task { [weak self] in
            let selected = PreviewFiles.Preset(rawValue:chosen) ?? .standard
            let found = await PreviewFiles.find(media,preset:selected,allowFallback:true,options:policy)
            guard let self, !Task.isCancelled else { return }
            self.linking = nil
            guard found != self.previews else { return }
            self.previews = found
            if let p = self.project { self.show(p) }
        }
    }

    enum Quality: Int, CaseIterable { case light = 360, normal = 540, high = 720, full = 1080
        var label: String { switch self { case .light: "軽い"; case .normal: "ふつう"; case .high: "きれい"; case .full: "そのまま" } }
        static var saved: Quality { Quality(rawValue: UserDefaults.standard.integer(forKey: "previewQuality")) ?? .high }
    }

    @ObservationIgnored private var project: Project?
    @ObservationIgnored private var total = 0
    @ObservationIgnored private var pending: Project?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var built: BuiltTimeline?
    @ObservationIgnored private var structure: Int?
    @ObservationIgnored private var shownLook: Project?
    @ObservationIgnored private var target: Int?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var endObserver: Any?
    @ObservationIgnored private var refiner: (task: Task<Void, Never>, needs: Set<String>, token: UUID)?
    /// 組み立て直しの間に再生位置が動かないようにする
    @ObservationIgnored private var isSwapping = false

    init() {
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            MainActor.assumeIsolated { if item === self?.player.currentItem { self?.reachedEnd() } }
        }
    }

    var duration: Int { total }
    /// 頼まれた内容をすべて映し終えたか
    var isSettled: Bool { worker == nil && linking == nil && refiner == nil && !isSeeking && target == nil }

    private func tick(_ t: CMTime) {
        guard stepping == nil,isPlaying, !isSwapping, !isSeeking, let p = project, t.isNumeric else { return }
        if let r = audition, t.seconds * Double(p.fps) >= Double(r.upperBound) - 0.001 {
            finishAudition(r)
            return
        }
        frame = min(max(0, total - 1), Int((t.seconds * Double(p.fps) + 0.001).rounded(.down)))
    }
    private func reachedEnd() {
        if let r = audition { finishAudition(r); return }
        if stepping != nil { return }
        let reverse = shuttle < 0
        if isLooping,!isLocked {
            seek(reverse ? max(0,duration-1):0)
            if shuttle != 0 { player.playImmediately(atRate:shuttle) } else { player.play() }
        } else { isPlaying = false;shuttle = 0;frame = reverse ? 0:max(0,duration-1) }
    }

    // MARK: 操作

    func toggle() { isPlaying ? pause() : play() }
    func play() {
        guard duration > 0, !isLocked else { return }
        endShuttle()
        if frame >= duration - 1 { seek(0) }
        isPlaying = true
        player.play()
    }
    func pause() { if isLocked { return };endShuttle();audition = nil;player.pause();isPlaying = false }

    private func endShuttle() { stepping?.cancel();stepping = nil;shuttle = 0 }
    /// Ask AVFoundation first. For compositions that cannot play at a negative
    /// rate, advance by the playback clock and coalesce seeks to the newest one.
    func transport(_ speed:Float) {
        guard duration > 0,!isLocked,let fps = project?.fps,abs(speed) <= 16,abs(speed) >= 0.25 else { return }
        pause()
        if speed < 0 && frame == 0 { seek(duration-1) }
        if speed > 0 && frame >= duration-1 { seek(0) }
        shuttle = speed;isPlaying = true
        let item = player.currentItem
        let native:Bool
        if speed < -1 { native = item?.canPlayFastReverse == true }
        else if speed < 0 { native = speed == -1 ? item?.canPlayReverse == true:item?.canPlaySlowReverse == true }
        else if speed > 1 { native = item?.canPlayFastForward == true }
        else { native = true }
        if native { player.playImmediately(atRate:speed);return }
        let anchor = frame,origin = DispatchTime.now().uptimeNanoseconds
        stepping = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(12))
                guard !Task.isCancelled,let self,self.isPlaying,self.shuttle == speed,self.duration > 0 else { return }
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds-origin)/1_000_000_000
                let count = Int(elapsed*Double(fps)*Double(abs(speed)))
                let wanted = anchor+(speed < 0 ? -count:count)
                if !self.isLooping && (wanted < 0 || wanted >= self.duration) {
                    self.pause();self.seek(speed < 0 ? 0:self.duration-1);return
                }
                let f = (wanted%self.duration+self.duration)%self.duration
                if f != self.frame { self.seek(f) }
            }
        }
    }
    func audition(_ r: Range<Int>) {
        guard !r.isEmpty, !isLocked else { return }
        pause(); seek(r.lowerBound); audition = r
        isPlaying = true; player.play()
    }
    private func finishAudition(_ r: Range<Int>) {
        if isLooping { seek(r.lowerBound); audition = r; player.play() }
        else { pause(); seek(r.upperBound - 1) }
    }

    /// 別のプレイヤーの時刻に合わせて再生する。少し先の時刻を指定し、両方の頭をそろえる。
    func follow(_ time: CMTime) { guard !isSwapping, player.currentItem?.status == .readyToPlay else { return }; endShuttle(); audition = nil; isPlaying = true; player.synchronize(time) }

    /// 素早く動かしても固まらないよう、最後に頼まれた位置だけを追いかける
    func seek(_ f: Int) {
        if isLocked { return }
        audition = nil
        let to = min(max(0, f), max(0, duration))
        frame = to; target = to
        chase()
    }
    private func chase() {
        guard !isSeeking, !isSwapping, let t = target, let p = project, let item = player.currentItem else { return }
        target = nil; isSeeking = true
        let time = p.fps.time(min(t, max(0, p.duration - 1)))
        item.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.isSeeking = false; self?.chase() } }
        }
    }

    // MARK: 反映

    func close() { linking?.cancel(); linking = nil; list = []; previews = .init(); builtPreviews = .init(); isLocked = false; pause(); refiner?.task.cancel(); refiner = nil; refining = nil; worker?.cancel(); worker = nil; pending = nil; project = nil; total = 0; target = nil; isSeeking = false; isSwapping = false; built = nil; structure = nil; shownLook = nil; player.replaceCurrentItem(with: nil); frame = 0; note = nil }

    /// 一時的な再生画面を閉じる。メイン画面では close() 後も同じプレイヤーを使う。
    func dispose() {
        close()
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
    }

    /// 続けて呼ばれても、いちばん新しい内容だけを反映する
    func show(_ p: Project) {
        let p = p.renderTimeline
        let videos = p.media.lazy.filter { $0.attachedProxy != nil || PreviewFiles.Preset.compact.applies($0) }
            .map { $0.attachedProxy == nil ? $0.path : $0.path + "\0" + ($0.attachedProxy ?? "") }
        let relink = project?.id != p.id || project?.previewOptions != p.previewOptions || !list.elementsEqual(videos)
        project = p; total = p.duration; pending = p
        if relink { list = Array(videos); reloadProxies() }
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let next = self.pending, !Task.isCancelled {
                self.pending = nil
                await self.apply(next)
                guard !Task.isCancelled else { return }
                if self.project?.id == next.id { self.refine(next) }
                try? await Task.sleep(for: .milliseconds(30))
            }
            if !Task.isCancelled { self?.worker = nil }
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
        let size = renderSize, files = usingProxies ? previews : PreviewFiles()
        if let built, builtPreviews == files, structure == CompositionBuilder.structure(p), let item = player.currentItem {
            if let last = shownLook, last == p { return }
            let updateAudio = shownLook.map { !CompositionBuilder.sameMix($0, p) } ?? true, master = master
            let look = await Task.detached(priority: .userInitiated) { () -> (AVVideoComposition, AVAudioMix?) in
                (built.videoComposition(RenderPlan(p, master: master), size: size), updateAudio ? CompositionBuilder.audioMix(p, like: built) : nil)
            }.value
            guard player.currentItem === item, !Task.isCancelled else { return }
            item.videoComposition = look.0
            if updateAudio { item.audioMix = look.1 }
            shownLook = p
            if !isPlaying { target = frame; chase() }
            return
        }
        let slow = Task { [weak self] in try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { self?.note = "素材を準備しています" } }
        await CompositionBuilder.prepare(p) { [weak self] s in Task { @MainActor in self?.note = s } }
        let plan = RenderPlan(p, master: master)
        let made = await Task.detached(priority: .userInitiated) { () -> (BuiltTimeline, AVVideoComposition) in let b = CompositionBuilder.build(p, previews: files); return (b, b.videoComposition(plan, size: size)) }.value
        slow.cancel(); note = nil
        guard !Task.isCancelled, project?.id == p.id else { return }
        let item = AVPlayerItem(asset: made.0.composition)
        item.videoComposition = made.1
        item.audioMix = made.0.audioMix
        item.audioTimePitchAlgorithm = .spectral
        #if DEBUG
        // UI テストでは AVPlayer が実際に表示するフレームを確認できるようにする。
        if TestDriver.shared != nil {
            item.add(AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]))
        }
        #endif
        let wasPlaying = isPlaying
        isSwapping = true
        player.pause()
        built = made.0; builtPreviews = files; structure = CompositionBuilder.structure(p); shownLook = p
        let at = min(frame, max(0, p.duration - 1))
        await item.seek(to: p.fps.time(at), toleranceBefore: .zero, toleranceAfter: .zero)
        guard !Task.isCancelled,project?.id == p.id else { isSwapping = false;return }
        player.replaceCurrentItem(with: item)
        isSwapping = false; isSeeking = false
        if wasPlaying && isPlaying {
            if target == at { target = nil }
            chase()
            if stepping == nil {
                if shuttle == 0 { player.play() } else { player.playImmediately(atRate:shuttle) }
            }
        } else { target = frame; chase() }
    }
}

extension AVPlayer {
    func synchronize(_ time: CMTime, lead: Double = 0.1) {
        let gap = CMTime(seconds: lead, preferredTimescale: 48000)
        setRate(1, time: time + gap, atHostTime: CMClockGetTime(CMClockGetHostTimeClock()) + gap)
    }
}
