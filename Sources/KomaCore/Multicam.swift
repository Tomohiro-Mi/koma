import Foundation

/// 1 台目の録画開始を 0 とする。正のオフセットのカメラほど撮影が遅く始まった。
/// 各クリップの時刻は、すべてのカメラに映像がある共通区間の先頭から数える。
public struct Multicam: Sendable, Equatable {
    public struct Cut: Sendable, Equatable, Identifiable {
        public var frame: Int
        public var camera: Int
        public var id: Int { frame }
    }
    public static let limit = 25
    public enum SyncPoint: CaseIterable, Sendable { case start, end, recording, zero }
    public var columns: Int { max(2, Int(ceil(sqrt(Double(cameras.count))))) }
    public var rows: Int { (cameras.count + columns - 1) / columns }
    public let cameras: [MediaItem]
    public let fps: FrameRate
    public private(set) var offsets: [Int]
    public private(set) var cuts = [Cut(frame: 0, camera: 0)]
    public private(set) var sound: Int?
    public private(set) var followsPicture = false
    public private(set) var additionalSounds = Set<Int>()
    public var soundChannels: Set<Int> { additionalSounds.union(sound.map { [$0] } ?? []) }
    public mutating func followPicture() {
        followsPicture = true; additionalSounds.removeAll(); sound = nil
    }
    public mutating func mix(_ i: Int) {
        guard cameras.indices.contains(i), cameras[i].hasAudio, i != sound else { return }
        followsPicture = false
        if sound == nil { sound = i; return }
        if additionalSounds.remove(i) == nil { additionalSounds.insert(i) }
    }
    /// 全台の基準点が分かる場合だけ適用。収録日時は壁時計、TC は日付を含まない。
    @discardableResult public mutating func align(to point: SyncPoint) -> Bool {
        switch point {
        case .start, .end:
            let offsets = cameras.map { point == .start ? -$0.useRange.lowerBound : -$0.useRange.upperBound }
            return align(clock: offsets)
        case .recording: return align(clock: cameras.compactMap { $0.createdAt?.timeIntervalSinceReferenceDate })
        case .zero: return align(clock: cameras.map { _ in 0 })
        }
    }
    @discardableResult public mutating func align(clock: [Double], wrap: Bool = false) -> Bool {
        guard cuts.count == 1, clock.count == cameras.count, let base = clock.first else { return false }
        var shifts = [Int]()
        for t in clock {
            var delta = t - base
            if wrap { delta -= (delta / 86400).rounded() * 86400 }
            guard delta.isFinite, abs(delta) <= 30 * 86400 else { return false }
            shifts.append(Int((delta * Double(fps)).rounded()))
        }
        offsets = shifts
        return true
    }

    public init?(_ videos: [MediaItem], fps: FrameRate) {
        guard (2...Self.limit).contains(videos.count), (1...240).contains(fps),
              Set(videos.map(\.id)).count == videos.count,
              videos.allSatisfy({ $0.kind == .video && $0.duration.isFinite && $0.duration > 0 && $0.duration < 86400*30 })
        else { return nil }
        self.cameras = videos; self.fps = fps
        offsets = Array(repeating: 0, count: videos.count)
        sound = videos.firstIndex(where: \.hasAudio)
    }
    public var start: Int {
        cameras.indices.map { offsets[$0] + Int(ceil(cameras[$0].useRange.lowerBound * Double(fps) - 1e-7)) }.max() ?? 0
    }
    public var duration: Int {
        let end = cameras.indices.map { offsets[$0] + Int(floor(cameras[$0].useRange.upperBound * Double(fps) + 1e-7)) }.min() ?? 0
        return max(0, end - start)
    }
    public func sourceFrame(_ camera: Int, at frame: Int) -> Int { start + frame - offsets[camera] }

    /// 既に打った切り替えがずれたり、消えたりしないよう同期確定後は切り替えをリセットしてから変更する。
    public mutating func align(_ camera: Int, frames: Int) {
        guard cuts.count == 1, camera > 0, cameras.indices.contains(camera) else { return }
        let limit = 86400*30*fps
        offsets[camera] = frames.clamped(to: -limit...limit)
    }
    public mutating func listen(to camera: Int?) {
        if let i = camera, !cameras.indices.contains(i) || !cameras[i].hasAudio { return }
        sound = camera; followsPicture = false; additionalSounds.removeAll()
    }
    public func current(at frame: Int) -> Cut { cuts.last(where: { $0.frame <= frame }) ?? cuts[0] }
    public mutating func select(_ camera: Int, at frame: Int) {
        guard cameras.indices.contains(camera), frame >= 0, frame < duration else { return }
        let i = cuts.firstIndex { $0.frame >= frame } ?? cuts.count
        let cut = Cut(frame: frame, camera: camera)
        if i < cuts.count, cuts[i].frame == frame { cuts[i] = cut } else { cuts.insert(cut, at: i) }
        simplify()
    }
    public mutating func removeCut(at frame: Int) {
        let cut = current(at: frame)
        guard cut.frame > 0 else { return }
        cuts.removeAll { $0.frame == cut.frame }; simplify()
    }
    /// Whole passes may contain thousands of edits. Validate first and install in
    /// a single pass so generating a program does not repeatedly sort every cut.
    public mutating func replaceCuts(_ events:[(frame:Int,camera:Int)]) throws {
        guard events.first?.frame == 0, events.count <= 160000 else { throw StudioError("最初の切り替え位置または件数が不正です。") }
        var last = -1
        let end = duration
        var result = [Cut]()
        for (frame,camera) in events {
            guard frame > last, frame < end,cameras.indices.contains(camera) else { throw StudioError("カメラ番号と切り替え位置を確認してください。") }
            if result.last?.camera != camera { result.append(Cut(frame:frame,camera:camera)) }
            last = frame
        }
        cuts = result
    }
    public mutating func reset() { cuts = [Cut(frame: 0, camera: 0)] }
    private mutating func simplify() {
        var previous: Int?
        cuts = cuts.filter { item in defer { previous = item.camera }; return previous != item.camera }
    }

    private func clip(_ camera: Int, at base: Int, from: Int, to: Int) -> Clip {
        let m = cameras[camera]
        var c = Clip(content: .media(m.id), start: base+from, duration: to-from, name: "\(camera+1) · \(m.name)")
        c.sourceStart = Double(sourceFrame(camera, at: from)) / Double(fps)
        c.audio.isMuted = true
        return c
    }
    private func audio(_ sound: Int, at base: Int) -> Clip {
        var c = clip(sound, at: base, from: 0, to: duration)
        c.name = "音声 \(sound+1) · \(cameras[sound].name)"; c.audio.isMuted = false
        c.audio.volume = 1.0 / Double(max(soundChannels.count, 1))
        return c
    }

    /// 映像は通常のクリップなのでトリムやカラー調整をそのまま使える。
    @discardableResult public func place(in p: inout Project, at base: Int) -> [UUID] {
        guard base >= 0, p.fps == fps, duration > 0, base < Int.max-duration,
              cameras.allSatisfy({ cam in p.media(cam.id)?.path == cam.path }) else { return [] }
        let r = base..<(base+duration)
        let video: Int
        if let main = p.mainIndex, !p.tracks[main].isLocked, !p.tracks[main].isHidden, p.tracks[main].isFree(r) {
            video = main
        } else {
            video = p.addTrack(.video, name: "マルチカム")
        }
        let list = cuts.indices.map { i in
            let a = cuts[i], b = i+1 < cuts.count ? cuts[i+1].frame : r.count
            var cut = clip(a.camera, at: base, from: a.frame, to: b)
            cut.audio.isMuted = !followsPicture || !cameras[a.camera].hasAudio
            cut.takes = cameras.indices.filter { $0 != a.camera }.map {
                SourceTake(media: cameras[$0].id, start: Double(sourceFrame($0, at: a.frame)) / Double(fps))
            }
            return cut
        }
        p.tracks[video].clips.append(contentsOf: list)
        p.tracks[video].clips.sort { $0.start < $1.start }
        for i in soundChannels.sorted() {
            let clip = audio(i, at: base)
            let t = p.tracks.firstIndex { $0.kind == .audio && !$0.isLocked && !$0.isMuted && $0.volume == 1 && $0.clips.isEmpty } ?? p.addTrack(.audio, name: "マルチカム音声")
            p.tracks[t].clips.append(clip)
        }
        return list.map(\.id)
    }

    /// 共通の時計で複数の映像を再生する。確認モードは本編と同じ画面比とカット。
    public func preview(output: ProjectSettings? = nil) -> Project {
        let grid = ProjectSettings(width: 1280, height: 2 * (360 * rows / columns), fps: fps)
        var p = Project(name: "マルチカム", settings: output ?? grid)
        p.media = cameras
        guard duration > 0 else { return p }
        if output != nil { place(in: &p, at: 0); return p }
        p.tracks.removeAll()
        let h = 1.0 / Double(rows), w = 1.0 / Double(columns)
        for i in cameras.indices {
            var c = clip(i, at: 0, from: 0, to: duration)
            c.fit = .fit; c.cell = UnitRect(Double(i%columns)*w, Double(i/columns)*h, w, h)
            c.audio.isMuted = followsPicture ? (i != cuts[0].camera || !cameras[i].hasAudio) : !soundChannels.contains(i)
            c.audio.volume = 1.0 / Double(max(soundChannels.count, 1))
            p.tracks.append(Track(kind: .video, name: c.name, clips: [c]))
        }
        return p
    }
}
