import AVFoundation
import CoreImage
import Foundation
import KomaCore
import Vision

/// 写り・見どころ・拍を端末の中だけで調べる
public enum Analyzer {
    struct Look { var score: Double; var isUtility: Bool; var x: Double; var y: Double }

    public static func analyze(_ item: MediaItem) async -> MediaItem {
        var m = item
        switch m.kind {
        case .photo:
            let path = m.path
            guard let look = await Task.detached(priority: .utility, operation: { ImageStore.load(path, maxPixel: 900).flatMap(look) }).value else { break }
            m.score = look.score; m.isUtility = look.isUtility; m.focusX = look.x; m.focusY = look.y
        case .video:
            await video(&m)
        case .audio:
            if m.beatMap == nil, let s = await AudioReader.samples(m, rate: 22050) {
                m.beatMap = await Task.detached(priority: .utility) { BeatDetector.detect(samples: s, sampleRate: 22050) }.value
            }
        }
        return m
    }

    /// まとめて調べる。結果は1件ずつ返す。
    public static func analyze(_ items: [MediaItem], each: @escaping @Sendable (MediaItem) -> Void) async {
        var next = 0
        await withTaskGroup(of: MediaItem.self) { group in
            func push() { if next < items.count, !Task.isCancelled { let m = items[next]; next += 1; group.addTask { await analyze(m) } } }
            for _ in 0..<3 { push() }
            for await m in group { each(m); push() }
        }
    }

    static func look(_ image: CGImage) -> Look? {
        let beauty = VNCalculateImageAestheticsScoresRequest(), face = VNDetectFaceRectanglesRequest(), gaze = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        // 1つが失敗しても残りの結果は使う
        for r in [beauty, face, gaze] as [VNRequest] { try? handler.perform([r]) }
        var out = Look(score: 0.5, isUtility: false, x: 0.5, y: 0.5)
        if let b = beauty.results?.first { out.score = (Double(b.overallScore) + 1) / 2; out.isUtility = b.isUtility }
        let faces = (face.results ?? []).filter { $0.confidence > 0.5 }
        if !faces.isEmpty {
            // 顔がある写真は、大きい顔に重みを置いた中心へ寄せる
            let weight = faces.map { Double($0.boundingBox.width * $0.boundingBox.height) }
            let sum = max(1e-9, weight.reduce(0, +))
            out.x = zip(faces, weight).reduce(0) { $0 + Double($1.0.boundingBox.midX) * $1.1 } / sum
            out.y = 1 - zip(faces, weight).reduce(0) { $0 + Double($1.0.boundingBox.midY) * $1.1 } / sum
            out.score = min(1, out.score + 0.08)
        } else if let boxes = gaze.results?.first?.salientObjects, let b = boxes.max(by: { $0.confidence < $1.confidence })?.boundingBox {
            out.x = Double(b.midX); out.y = 1 - Double(b.midY)
        }
        out.x = out.x.clamped(to: 0.05...0.95); out.y = out.y.clamped(to: 0.05...0.95)
        return out
    }

    /// 動画は等間隔に絵を取り出し、写りがよく動きのある所を見どころにする
    private static func video(_ m: inout MediaItem) async {
        let n = min(14, max(3, Int(m.duration / 1.5)))
        var looks: [(Double, Look)] = []
        for i in 0..<n {
            let t = m.duration * (Double(i) + 0.5) / Double(n)
            guard let image = await Thumbnails.shared.image(m, at: t, pixels: 640) else { continue }
            if let l = await Task.detached(priority: .utility, operation: { look(image) }).value { looks.append((t, l)) }
        }
        guard !looks.isEmpty else { return }
        // 出だしと終わりは手ぶれや操作が入りやすいので少し下げる
        func value(_ i: Int) -> Double {
            let near = looks[max(0, i - 1)...min(looks.count - 1, i + 1)].map(\.1.score)
            let edge = (i == 0 || i == looks.count - 1) && looks.count > 3 ? 0.08 : 0
            return near.reduce(0, +) / Double(near.count) + looks[i].1.score * 0.5 - edge
        }
        let best = looks.indices.max { value($0) < value($1) }!
        m.score = looks[best].1.score; m.highlight = looks[best].0
        m.focusX = looks[best].1.x; m.focusY = looks[best].1.y
        m.isUtility = looks.filter { $0.1.isUtility }.count > looks.count / 2
    }

    /// 声のある区間（秒）。無音を詰める操作に使う。
    public static func voicedRanges(_ m: MediaItem) async -> [ClosedRange<Double>]? {
        guard let w = await Waveforms.shared.load(m) else { return nil }
        return SilenceDetector.voicedRanges(levels: w, rate: Waveforms.rate)
    }
}
