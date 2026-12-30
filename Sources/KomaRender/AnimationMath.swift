import CoreGraphics
import Foundation
import KomaCore

/// 登場・退場・繰り返しの動きを数値にしたもの。長さは画面の短辺を 1 とする。
struct AnimState {
    var dx = 0.0, dy = 0.0        // 右・下が正
    var scale = 1.0
    var rotation = 0.0            // 度、時計回りが正
    var alpha = 1.0
    var blur = 0.0
    var reveal = 1.0              // 左からの表示割合
    var rise = 0.0                // 自分の高さに対する沈み込み（枠で切り抜く）
    var tracking = 0.0

    var isRest: Bool { dx == 0 && dy == 0 && scale == 1 && rotation == 0 && alpha == 1 && blur == 0 && reveal >= 1 && rise == 0 && tracking == 0 }

    func combined(_ o: AnimState) -> AnimState {
        AnimState(dx: dx + o.dx, dy: dy + o.dy, scale: scale * o.scale, rotation: rotation + o.rotation, alpha: alpha * o.alpha,
                  blur: max(blur, o.blur), reveal: min(reveal, o.reveal), rise: rise + o.rise, tracking: tracking + o.tracking)
    }
}

enum AnimationMath {
    /// 登場の途中 p（0…1）での状態
    static func enter(_ type: String, _ p: Double) -> AnimState {
        var s = AnimState()
        if p >= 1 { return s }
        let x = max(0, p), e = Easing.easeOut(x), r = 1 - e
        s.alpha = min(1, x * 2.5)
        switch type {
        case "slideUp": s.dy = 0.14 * r
        case "slideDown": s.dy = -0.14 * r
        case "slideLeft": s.dx = 0.2 * r
        case "slideRight": s.dx = -0.2 * r
        case "zoomIn": s.scale = 0.55 + 0.45 * e
        case "zoomOut": s.scale = 1 + 0.9 * r
        case "pop": s.scale = max(0.01, Easing.back(x)); s.alpha = min(1, x * 5)
        case "bounce": s.dy = -0.5 * (1 - Easing.bounce(x)); s.alpha = min(1, x * 6)
        case "spin": s.rotation = -120 * r; s.scale = 0.4 + 0.6 * e
        case "blur": s.blur = 0.045 * r; s.alpha = x
        case "wipe": s.reveal = Easing.easeInOut(x); s.alpha = 1
        case "rise": s.rise = r; s.alpha = 1
        case "swing": s.rotation = 22 * exp(-4 * x) * cos(x * 14); s.alpha = min(1, x * 6)
        case "flicker": s.alpha = x > 0.8 ? 1 : (sin(x * 67) > (0.6 - x) ? 1 : 0.12)
        default: s.alpha = Easing.easeInOut(x)
        }
        return s
    }

    static func exit(_ type: String, _ p: Double) -> AnimState {
        if p <= 0 { return AnimState() }
        var s = enter(type, 1 - p)
        // 退場は来た方向の反対へ抜ける
        switch type {
        case "slideUp", "slideDown", "slideLeft", "slideRight": s.dx = -s.dx; s.dy = -s.dy
        case "zoomIn": s.scale = 2 - s.scale
        case "zoomOut": s.scale = max(0.01, 1 - (s.scale - 1) * 0.7)
        case "wipe": s.reveal = 1 - Easing.easeInOut(p)
        default: break
        }
        if p >= 1 { s.alpha = 0 }
        return s
    }

    static func loop(_ type: String, _ t: Double, amount: Double = 1) -> AnimState {
        var s = AnimState()
        switch type {
        case "float": s.dy = 0.012 * sin(t * 2.4) * amount; s.dx = 0.006 * sin(t * 1.7 + 1) * amount
        case "pulse": s.scale = 1 + 0.05 * pow(max(0, sin(t * 5.2)), 3) * amount
        case "shake": s.dx = 0.006 * sin(t * 71) * amount; s.dy = 0.006 * cos(t * 83) * amount; s.rotation = 0.8 * sin(t * 59) * amount
        case "swing": s.rotation = 3.2 * sin(t * 2.6) * amount
        case "jitter":
            let q = (t * 8).rounded(.down)
            s.dx = 0.0028 * sin(q * 12.9) * amount; s.dy = 0.0028 * sin(q * 78.2) * amount; s.rotation = 0.5 * sin(q * 37.7) * amount
        case "neon":
            let q = (t * 14).rounded(.down)
            s.alpha = sin(q * 12.9898) * 43758.5453 - (sin(q * 12.9898) * 43758.5453).rounded(.down) > 0.93 ? 0.72 : 1
        default: break
        }
        return s
    }

    static func layer(_ clip: Clip, local: Double, fps: FrameRate) -> AnimState {
        var s = AnimState()
        let t = local / Double(fps), length = Double(clip.duration) / Double(fps)
        if let a = clip.animIn { s = s.combined(enter(a.type, t / max(0.01, min(a.duration, length)))) }
        if let a = clip.animOut { let d = max(0.01, min(a.duration, length)); s = s.combined(exit(a.type, (t - (length - d)) / d)) }
        if let a = clip.animLoop { s = s.combined(loop(a.type, t, amount: a.duration)) }
        return s
    }
}
