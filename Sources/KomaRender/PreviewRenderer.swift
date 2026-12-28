import CoreImage
import Foundation
import KomaCore

/// 一覧に出す部品の見本を描く
public enum PreviewRenderer {
    public static func transition(_ id: String, progress: Double, size: CGSize, from: Int = 3, to: Int = 6) -> CIImage {
        FrameRenderer.shared.transition(id, SampleScenes.image(from, size: size), SampleScenes.image(to, size: size), progress, size).cropped(to: CGRect(origin: .zero, size: size))
    }
    public static func effect(_ id: String, time: Double, size: CGSize, base: CIImage? = nil) -> CIImage {
        let e = EffectInstance(type: id, amount: Catalog.effect(id)?.value ?? 0.5)
        return FrameRenderer.shared.effect(e, base ?? SampleScenes.image(6, size: size), plan: nil, time: time, size: size)
    }
    public static func filter(_ id: String?, size: CGSize, base: CIImage? = nil) -> CIImage {
        let image = base ?? SampleScenes.image(4, size: size)
        return Filters.preset(id).map { FrameRenderer.shared.grade(image, $0.color, time: 0, size: size) } ?? image
    }
    public static func film(_ id: String?, time: Double = 0, size: CGSize, base: CIImage? = nil, scene: Int = 4) -> CIImage {
        let image = base ?? SampleScenes.image(scene, size: size)
        return Films.stock(id).map { FrameRenderer.shared.film(image, FilmLook($0), time: time, size: size) } ?? image
    }
    public static func overlay(_ id: String, time: Double, size: CGSize, scene: Int = 9) -> CIImage {
        let entry = Catalog.overlay(id)
        let base = SampleScenes.image(["fireworks", "bokeh", "sparkle"].contains(id) ? 8 : scene, size: size)
        var p = Project(name: ""); p.settings.width = Int(size.width); p.settings.height = Int(size.height)
        var m = MediaItem(kind: .photo, path: "", name: ""); m.createdAt = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 10, day: 18, hour: 14, minute: 30).date
        p.media = [m]; p.tracks[0].clips = [Clip(content: .media(m.id), start: 0, duration: 120)]
        let spec = OverlaySpec(id, amount: entry?.value ?? 0.6)
        guard let o = OverlayRenderer.image(spec, size: size, time: time, frame: time * 30, plan: RenderPlan(p), clip: nil) else { return base }
        return o.composited(over: base).cropped(to: CGRect(origin: .zero, size: size))
    }
    public static func title(_ spec: TitleSpec, time: Double, duration: Double, size: CGSize, base: CIImage? = nil) -> CIImage {
        let back = base ?? FrameRenderer.shared.background(BackgroundSpec(.linear, RGBA(hex: "#3E4A5C"), RGBA(hex: "#77879A")), size: size, time: 0)
        return (TitleRenderer.shared.image(spec, size: size, time: time, duration: duration)?.composited(over: back) ?? back).cropped(to: CGRect(origin: .zero, size: size))
    }
    /// 素材を見本の情景に置き換えて、プロジェクトの1コマを描く
    public static func project(_ plan: RenderPlan, frame: Double, size: CGSize) -> CIImage {
        FrameRenderer.shared.render(plan, frame: frame, size: size) { _ in nil }
    }
}
