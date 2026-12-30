import Foundation

/// 端点 (0,0) → (1,1) の補間。表示時間からパラメーターを逆算する。
public struct BezierTiming: Codable, Hashable, Sendable {
    public var x1: Double, y1: Double, x2: Double, y2: Double
    public init(_ x1: Double = 0.36, _ y1: Double = 0, _ x2: Double = 0.64, _ y2: Double = 1) {
        self.x1 = x1; self.y1 = y1; self.x2 = x2; self.y2 = y2
    }
    public func value(_ x: Double) -> Double {
        if x <= 0 { return 0 }; if x >= 1 { return 1 }
        func bezier(_ a: Double, _ b: Double, _ t: Double) -> Double {
            let u = 1 - t
            return 3 * t * u * (u * a + t * b) + t * t * t
        }
        let a = x1.clamped(to: 0...1), b = x2.clamped(to: 0...1)
        var lo = 0.0, hi = 1.0
        for _ in 0..<22 {
            let mid = (lo + hi) * 0.5
            if bezier(a, b, mid) < x { lo = mid } else { hi = mid }
        }
        return bezier(y1.clamped(to: -2...3), y2.clamped(to: -2...3), (lo + hi) * 0.5)
    }
}

/// 解像度に依存しないシェイプレイヤー。大きさは短辺比。線の進みと配置は独立して動かせる。
public struct GraphicSpec: Codable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case ring, bars, line, badge, arrow, orbit, burst, rectangle, ellipse, polygon, star, path
        public var label: String {
            switch self {
            case .ring: "進捗リング"
            case .bars: "棒グラフ"
            case .line: "折れ線"
            case .badge: "名前と肩書き"
            case .arrow: "矢印"
            case .orbit: "軌道"
            case .burst: "放射線"
            case .rectangle: "角丸四角"
            case .ellipse: "円"
            case .polygon: "多角形"
            case .star: "星"
            case .path: "自由な線"
            }
        }
        public var hasData: Bool { self == .bars || self == .line }
        public var hasText: Bool { self == .ring || self == .badge }
    }
    public struct Point: Codable, Hashable, Sendable {
        public var x: Double, y: Double
        public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    }
    public var kind: Kind
    public var art:VectorArtwork?
    public var width = 0.48, height = 0.48
    public var fill = RGBA(hex: "#71E3CD")
    public var accent = RGBA(hex: "#9475FF")
    public var stroke = RGBA.white
    public var strokeWidth = 0.008
    public var radius = 0.04
    public var sides = 6
    public var progress = 1.0
    public var primary = ""
    public var secondary = ""
    public var values = [24.0, 40, 33, 68, 56, 86]
    public var points: [Point] = [.init(0.05, 0.75), .init(0.32, 0.28), .init(0.62, 0.57), .init(0.95, 0.14)]
    public var isClosed = false
    public var gradient = true
    public var bpmResponse = 0.0
    public var spin = 0.0

    public init(_ kind: Kind) {
        self.kind = kind
        switch kind {
        case .ring:
            strokeWidth = 0.032; progress = 0.78; primary = "%"; secondary = "PROGRESS"
        case .badge:
            width = 0.69; height = 0.17; fill = RGBA(hex: "#15212F"); accent = RGBA(hex: "#79E1D0")
            primary = "名前を入力"; secondary = "肩書き・所属"; radius = 0.018
        case .bars, .line: width = 0.78; height = 0.42; strokeWidth = 0.009
        case .arrow: width = 0.55; height = 0.18; strokeWidth = 0.023; stroke = RGBA(hex: "#FFBE49")
        case .orbit: sides = 8; width = 0.54; height = 0.54; spin = 35; bpmResponse = 0.32
        case .burst: sides = 18; spin = 12; bpmResponse = 0.7
        case .rectangle: width = 0.62; height = 0.32; strokeWidth = 0
        case .ellipse: strokeWidth = 0
        case .star: sides = 5; fill = RGBA(hex: "#FFD360"); accent = RGBA(hex: "#FF6774"); strokeWidth = 0
        case .polygon: strokeWidth = 0
        case .path: width = 0.72; height = 0.52; strokeWidth = 0.016
        }
    }

    public func clip(start: Int, duration: Int, fps: FrameRate) -> Clip {
        var c = Clip(content: .graphic(self), start: start, duration: duration, name: kind.label)
        let last = min(max(0, duration - 1), max(1, Int(1.15 * Double(fps))))
        if kind == .badge { c.transform.y = 0.28 }
        if last > 0 && ![.orbit, .burst].contains(kind) {
            c.setKeyframe(.draw, at: 0, value: 0)
            c.setKeyframe(.draw, at: last, value: progress, easing: .easeOut)
        }
        return c
    }
}

/// シーンの物体は共通のカメラと深度バッファを使う。
public struct Model3D: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case cube, sphere, torus, cylinder, cone, diamond, knot, obj
        public var label: String {
            switch self {
            case .cube: "立方体"
            case .sphere: "球"
            case .torus: "リング"
            case .cylinder: "円柱"
            case .cone: "円すい"
            case .diamond: "結晶"
            case .knot: "結び目"
            case .obj: "OBJ モデル"
            }
        }
    }
    public var id = UUID()
    public var kind: Kind
    public var mesh: ObjectMesh?
    public var animation: ModelMotion?
    public var maps:SurfaceMaps?
    public var poses:[ModelPose]?
    public var smoothPoses:Bool?
    public var particles:ParticleEmitter?
    public var x = 0.0, y = 0.0, z = 0.0
    public var scale = 1.0
    public var pitch = 0.0, yaw = 0.0, roll = 0.0
    public var spin = 0.0
    public var tint = RGBA(hex: "#52C9E7")
    public var metal = 0.32, roughness = 0.28
    public var label: String { mesh?.name ?? kind.label }
    public init(_ kind: Kind, mesh: ObjectMesh? = nil) {
        self.kind = kind; self.mesh = mesh
        switch kind {
        case .torus: tint = RGBA(hex: "#FDB862"); metal = 0.78; pitch = 26
        case .diamond: tint = RGBA(hex: "#847BFF"); metal = 0.56; roughness = 0.17
        case .knot: tint = RGBA(hex: "#A28BFF"); metal = 0.55
        case .sphere: tint = RGBA(hex: "#FE8669"); roughness = 0.2
        case .cylinder: tint = RGBA(hex: "#81E4BD")
        case .cone: tint = RGBA(hex: "#FFC888")
        case .obj: tint = RGBA(hex: "#E0E5EF")
        case .cube: break
        }
    }
}

public struct Scene3D: Codable, Equatable, Sendable {
    public var models: [Model3D]
    public var studio:Stage3D?
    public var yaw = 28.0, pitch = 18.0, distance = 4.6, fieldOfView = 42.0
    public var lightAngle = -42.0, lightHeight = 50.0, intensity = 1.2
    public var lightColor = RGBA(hex: "#FFF5E9")
    public var ambient = 0.36, rim = 0.8
    public var bpmResponse = 0.0
    public init(_ model: Model3D) { models = [model] }

    public func clip(start: Int, duration: Int) -> Clip {
        var c = Clip(content: .scene(self), start: start, duration: duration, name: models.first?.label ?? "3D シーン")
        if duration > 1 {
            c.setKeyframe(.orbit, at: 0, value: yaw)
            c.setKeyframe(.orbit, at: duration - 1, value: yaw + 120, easing: .easeInOut)
        }
        return c
    }
}

public extension Clip {
    var graphic: GraphicSpec? {
        get { if case .graphic(let g) = content { return g }; return nil }
        set { if let newValue { content = .graphic(newValue) } }
    }
    var scene: Scene3D? {
        get { if case .scene(let s) = content { return s }; return nil }
        set { if let newValue { content = .scene(newValue) } }
    }
    /// 軌道、回転、繰り返しはカットしてもそのフレームから連続させる。
    func designTime(_ frame: Double, fps: FrameRate) -> Double {
        (designOffset ?? 0) + frame / Double(fps)
    }
    mutating func moveKey(_ property: AnimProperty, from time: Int, to target: Int, value: Double) {
        var keys = keyframes[property.rawValue] ?? []
        guard let index = keys.firstIndex(where: { $0.time == time }) else { return }
        let lo = index > 0 ? max(0, keys[index - 1].time + 1) : 0
        let hi = index + 1 < keys.count ? min(duration - 1, keys[index + 1].time - 1) : max(0, duration - 1)
        guard lo <= hi else { return }
        keys[index].time = target.clamped(to: lo...hi); keys[index].value = value
        keyframes[property.rawValue] = keys
    }
}
