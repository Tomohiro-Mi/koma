import CoreGraphics
import Foundation
import KomaCore

/// 絵の色の傾向を調べて、クリップ同士の色を合わせる
public enum ColorSampler {
    /// クリップに使う絵を小さくして取り出した、補正前の画素。動画は使う範囲から3か所を見る。
    public static func pixels(_ clip: Clip, _ item: MediaItem, fps: FrameRate, side: Int = 32) async -> [ColorMath.RGB] {
        guard item.kind != .audio else { return [] }
        let spots: [Double] = item.kind == .photo ? [0] : [0.15, 0.5, 0.85].map { clip.sourceTime(atLocal: Double(clip.duration) * $0, fps: fps) }
        var out: [ColorMath.RGB] = []
        for t in spots { if let image = await Thumbnails.shared.image(item, at: t, pixels: 320) { out += shrink(image, to: item.kind == .photo ? side : side * 5 / 8) } }
        return out
    }

    /// 絵の1点（左上が 0,0）のまわりの平均の色
    public static func color(in image: CGImage, at u: CGPoint) -> RGBA? {
        let r = 3, x = Int(u.x * Double(image.width)), y = Int(u.y * Double(image.height))
        guard let spot = image.cropping(to: CGRect(x: x - r, y: y - r, width: r * 2 + 1, height: r * 2 + 1)) else { return nil }
        let p = shrink(spot, to: 4)
        guard !p.isEmpty else { return nil }
        let c = p.reduce(.zero, +) / Float(p.count)
        return RGBA(Double(c.x), Double(c.y), Double(c.z))
    }

    static func shrink(_ image: CGImage, to side: Int) -> [ColorMath.RGB] {
        var raw = [UInt8](repeating: 0, count: side * side * 4)
        let isDrawn = raw.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: ColorSpaces.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard isDrawn else { return [] }
        return stride(from: 0, to: raw.count, by: 4).compactMap { i in
            // 透明な所は絵の色として数えない
            guard raw[i + 3] > 127 else { return nil }
            return ColorMath.RGB(Float(raw[i]), Float(raw[i + 1]), Float(raw[i + 2])) / Float(raw[i + 3])
        }
    }

    /// クリップごとの色合わせを求める。
    /// reference を渡すとそのクリップの見た目に、渡さなければ全体の中央値に寄せる。ids が空ならメイン全体が対象。
    public static func match(_ project: Project, ids: Set<UUID> = [], reference: UUID? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> [UUID: ColorMatch] {
        let all = project.tracks.filter { $0.kind == .video }.flatMap(\.clips), fps = project.fps
        func picture(_ c: Clip) -> MediaItem? { project.mediaItem(for: c).flatMap { $0.kind == .audio ? nil : $0 } }
        let model = reference.flatMap { id in all.first { $0.id == id } }
        let targets = (ids.isEmpty ? project.mainTrack?.clips ?? [] : all.filter { ids.contains($0.id) }).filter { c in
            // 題字の背景など、わざと大きく暗くしてあるものは、まとめてならすときには触らない
            c.id != reference && picture(c) != nil && !(ids.isEmpty && c.color.exposure <= -0.4)
        }
        guard !targets.isEmpty, model != nil || (reference == nil && targets.count > 1) else { return [:] }

        let clips = targets + (model.map { [$0] } ?? [])
        let samples = await gather(clips.map { ($0, picture($0)) }, fps: fps) { progress($0 * 0.8) }
        let goal: ColorStats
        if let model {
            guard let p = samples[model.id], !p.isEmpty else { return [:] }
            goal = stats(p, model.look(), finish(model))
        } else {
            goal = .median(targets.compactMap { c in samples[c.id].flatMap { $0.isEmpty ? nil : stats($0, c.color, nil) } })
        }
        let reach: ColorMatcher.Reach = model != nil && !ids.isEmpty ? .full : .gentle
        let job = Job(samples: samples, goal: goal, reach: reach, source: model?.name)
        let found = solve(targets, job)
        progress(1)
        return Dictionary(uniqueKeysWithValues: zip(targets, found).compactMap { c, m in m.map { (c.id, $0) } })
    }

    private struct Job: Sendable { let samples: [UUID: [ColorMath.RGB]], goal: ColorStats, reach: ColorMatcher.Reach, source: String? }

    private static func solve(_ targets: [Clip], _ job: Job) -> [ColorMatch?] {
        let lock = NSLock()
        nonisolated(unsafe) var found = [ColorMatch?](repeating: nil, count: targets.count)
        DispatchQueue.concurrentPerform(iterations: targets.count) { (i: Int) -> Void in
            let m = solve(targets[i], job)
            lock.lock(); found[i] = m; lock.unlock()
        }
        return found
    }
    private static func solve(_ c: Clip, _ job: Job) -> ColorMatch? {
        guard let p = job.samples[c.id], !p.isEmpty else { return nil }
        // 1つの基準に合わせるときは見た目どうしを、全体をならすときはフィルターをかける前の色を比べる
        let base = job.source == nil ? c.color : c.look(withMatch: false)
        let last = job.source == nil ? nil : finish(c)
        let goal = job.reach == .full ? job.goal : stats(p, base, last).eased(toward: job.goal)
        var m = ColorMatcher.solve(p, base: base, goal: goal, reach: job.reach, finish: last)
        m.source = job.source ?? ""
        return m
    }

    private static func stats(_ p: [ColorMath.RGB], _ c: ColorAdjust, _ last: ((ColorMath.RGB) -> ColorMath.RGB)?) -> ColorStats {
        let math = ColorMath(c), out = p.map { math($0) }
        return ColorStats(last.map { out.map($0) } ?? out)
    }

    /// 補正のあとにかかる LUT とフィルムの色
    private static func finish(_ c: Clip) -> (@Sendable (ColorMath.RGB) -> ColorMath.RGB)? {
        let film = c.film
        let list: [(LUTStore.Table, Float)] = [(c.lutPath.flatMap { LUTStore.shared.table($0) }, c.lutAmount), (film.flatMap { LUTStore.shared.film($0) }, film?.amount ?? 0)]
            .compactMap { t, k in t.flatMap { k > 0 ? ($0, Float(min(1, k))) : nil } }
        guard !list.isEmpty else { return nil }
        return { list.reduce($0) { v, x in v * (1 - x.1) + x.0.color(at: v) * x.1 } }
    }

    private static func gather(_ list: [(Clip, MediaItem?)], fps: FrameRate, progress: @escaping @Sendable (Double) -> Void) async -> [UUID: [ColorMath.RGB]] {
        await withTaskGroup(of: (UUID, [ColorMath.RGB]).self) { group in
            var next = 0, out: [UUID: [ColorMath.RGB]] = [:]
            func push() { while next < list.count { let (c, m) = list[next]; next += 1; if let m { group.addTask { (c.id, await pixels(c, m, fps: fps)) }; return } } }
            for _ in 0..<6 { push() }
            for await (id, p) in group { out[id] = p; progress(Double(out.count) / Double(list.count)); push() }
            return out
        }
    }
}

extension LUTStore.Table {
    /// 格子の間をならして読む
    func color(at c: ColorMath.RGB) -> ColorMath.RGB {
        data.withUnsafeBytes { raw in
            let v = raw.bindMemory(to: Float.self), p = c.clamped(lowerBound: .zero, upperBound: .one) * Float(size - 1)
            let lo = SIMD3<Int>(min(Int(p.x), size - 2), min(Int(p.y), size - 2), min(Int(p.z), size - 2)), f = p - ColorMath.RGB(Float(lo.x), Float(lo.y), Float(lo.z))
            var out = ColorMath.RGB.zero
            for i in 0..<8 {
                let r = i & 1, g = i >> 1 & 1, b = i >> 2
                let at = ((lo.z + b) * size * size + (lo.y + g) * size + lo.x + r) * 4
                out += ColorMath.RGB(v[at], v[at + 1], v[at + 2]) * (r == 1 ? f.x : 1 - f.x) * (g == 1 ? f.y : 1 - f.y) * (b == 1 ? f.z : 1 - f.z)
            }
            return out
        }
    }
}
