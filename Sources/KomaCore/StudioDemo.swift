import Foundation

/// 通常のレイヤーだけで組んだ、外部素材不要の練習用プロジェクト。
public enum StudioDemo {
    public static func make() -> Project {
        var p = Project(name: "Orbit・モーションの練習")
        p.settings.fps = 30
        p.settings.background = .init(.linear, RGBA(hex: "#100F25"), RGBA(hex: "#252148"), angle: 124)
        let shots = ["Orbit", "Pulse", "Form"]
        let subtitles = ["立体とカメラ", "データとリズム", "形と光"]
        let accents = ["#FFB85B", "#56E5CD", "#C6AAFF"].map { RGBA(hex: $0) }
        let white = RGBA(hex: "#FAF7F1")
        let total = 270
        var objects = [Clip](), details = [Clip](), titles = [Clip]()
        for i in shots.indices {
            let start = i * 90, accent = accents[i]
            let line = TitleElement.shape(.rectangle, w: 0.052, h: 0.008, dx: 0.026, dy: -0.15, color: accent)
            let label = TitleElement.text("0\(i+1)    /    \(subtitles[i])", font: "HiraginoSans-W6", size: 0.026,
                                          dx: 0.078, dy: -0.15, color: accent) {
                $0.tracking = 0.05; $0.align = .left; $0.animIn = LayerAnimation("fade", 0.35)
            }
            let word = TitleElement.text(shots[i], font: "AvenirNext-Heavy", size: 0.224, dx: -0.008, dy: 0.005, color: white) {
                $0.align = .left; $0.tracking = -0.015; $0.animIn = LayerAnimation("charMask", 0.62)
            }
            let note = TitleElement.text(["CAMERA    /    3D", "CHART    /    MOTION", "MATERIAL    /    LIGHT"][i],
                                         font: "Menlo-Bold", size: 0.021, dy: 0.17, color: white) {
                $0.align = .left; $0.tracking = 0.12; $0.opacity = 0.7
                $0.animIn = LayerAnimation("charFade", 0.6); $0.delay = 0.25
            }
            var c = Clip(content: .title(TitleSpec(anchorX: 0.085, elements: [line, label, word, note])),
                         start: start, duration: 90, name: shots[i])
            c.animOut = LayerAnimation("fade", 0.25)
            titles.append(c)
            if i == 1 {
                var bars = GraphicSpec(.bars)
                bars.fill = accent; bars.accent = RGBA(hex: "#6988FE")
                bars.width = 0.71; bars.height = 0.46; bars.bpmResponse = 1
                bars.values = [12, 37, 29, 59, 47, 77, 43, 58, 85, 68, 90, 100]
                var graph = bars.clip(start: start, duration: 90, fps: 30)
                graph.transform.x = 0.215; graph.transform.y = 0.05
                graph.keyframes["draw"]?[1].bezier = BezierTiming(0.25, 0.06, 0.1, 0.99)
                graph.animOut = LayerAnimation("fade", 0.25)
                objects.append(graph)
                var path = GraphicSpec(.line)
                path.values = [24, 35, 39, 24, 54, 60, 62, 84, 78, 77, 90, 95]
                path.strokeWidth = 0.006; path.width = 0.71; path.height = 0.58
                path.fill = white; path.accent = accents[0]; path.stroke = accents[0]
                var curve = path.clip(start: start + 10, duration: 80, fps: 30)
                curve.transform.x = 0.215; curve.transform.y = -0.01
                curve.animOut = LayerAnimation("fade", 0.25)
                details.append(curve)
            } else {
                var model = Model3D(i == 0 ? .knot : .diamond)
                model.tint = RGBA(hex: i == 0 ? "#A99FFF" : "#FF995E")
                model.metal = 0.36; model.roughness = 0.21; model.spin = i == 0 ? -15 : 36
                var scene = Scene3D(model)
                scene.yaw = -16; scene.pitch = 14; scene.rim = 0.85; scene.ambient = 0.43
                scene.distance = 4.75; scene.bpmResponse = 0.22
                if i == 2 {
                    var ring = Model3D(.torus)
                    ring.scale = 1.22; ring.pitch = 64; ring.roll = -20; ring.tint = accents[1]; ring.metal = 0.6
                    scene.models.append(ring)
                }
                for j in 0..<3 {
                    var dot = Model3D(.sphere)
                    dot.scale = [0.148, 0.083, 0.057][j]
                    dot.x = [0.94, -1.05, -0.8][j]
                    dot.y = [0.81, -0.74, 1.05][j]; dot.z = [-0.14, 0.22, 0.64][j]
                    dot.tint = j == 0 ? accent : accents[1]
                    scene.models.append(dot)
                }
                var object = scene.clip(start: start, duration: 90)
                object.keyframes["orbit"]?[1].value = i == 0 ? 62 : 120
                object.keyframes["orbit"]?[1].bezier = BezierTiming(0.19, 0.36, 0.26, 0.96)
                object.setKeyframe(.lightAngle, at: 0, value: -78)
                object.setKeyframe(.lightAngle, at: 89, value: 22, easing: .linear)
                object.setKeyframe(.distance, at: 0, value: 6.8)
                object.setKeyframe(.distance, at: 25, value: 4.7, easing: .easeOut)
                object.setKeyframe(.distance, at: 89, value: 4.2, easing: .linear)
                object.transform.x = 0.211
                object.animOut = LayerAnimation("fade", 0.27)
                objects.append(object)
                var spokes = GraphicSpec(.burst)
                spokes.width = 0.775; spokes.height = 0.775; spokes.sides = 48
                spokes.strokeWidth = 0.0015; spokes.spin = 4; spokes.fill = accent; spokes.accent = white
                var halo = spokes.clip(start: start, duration: 90, fps: 30)
                halo.transform.x = 0.211; halo.opacity = 0.22
                halo.animOut = LayerAnimation("fade", 0.27)
                details.append(halo)
            }
            p.markers.append(Marker(frame: start, kind: .chapter, name: shots[i]))
        }
        // 見出しと時間の目盛りは 3 カットをまたぐ共通レイヤー。
        let header = TitleElement.text("KOMA     /     MOTION STUDIES", font: "Menlo-Bold", size: 0.021, dx: -0.735, dy: -0.407,
                                       color: white) { $0.tracking = 0.1; $0.align = .left }
        let footer = TitleElement.shape(.rectangle, w: 1.47, h: 0.002, dy: 0.41, color: white) { $0.opacity = 0.22 }
        let framing = Clip(content: .title(TitleSpec(elements: [header, footer])), start: 0, duration: total, name: "見出し")
        var progress = GraphicSpec(.rectangle)
        progress.fill = accents[0]; progress.accent = accents[1]; progress.height = 0.01; progress.width = 1.47
        var line = progress.clip(start: 0, duration: total, fps: 30)
        line.keyframes["draw"] = [Keyframe(time: 0, value: 0), Keyframe(time: total - 1, value: 1, easing: .linear)]
        line.transform.y = 0.41; line.name = "時間の目盛り"
        p.tracks = [Track(kind: .video, name: "立体とグラフ", clips: objects),
                    Track(kind: .video, name: "装飾", clips: details),
                    Track(kind: .video, name: "タイトル", clips: titles),
                    Track(kind: .video, name: "見出し", clips: [framing]),
                    Track(kind: .video, name: "時間", clips: [line]),
                    Track(kind: .audio, name: "音楽")]
        for beat in stride(from: 0, to: total, by: 15) { p.markers.append(Marker(frame: beat, kind: .beat)) }
        p.markers.sort { $0.frame < $1.frame }
        return p
    }
}
