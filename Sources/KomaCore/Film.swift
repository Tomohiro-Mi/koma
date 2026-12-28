import Foundation

// MARK: - クリップにかけるフィルムの設定

/// 色は「撮る → 現像 → 焼き付け」の順に計算し、粒子や光のにじみは描くときに足す
public struct FilmLook: Codable, Equatable, Hashable, Sendable {
    public var stock: String
    public var print: String
    /// 色の強さ
    public var amount = 1.0
    public var grain = 0.0
    /// 粒の大きさ（0…1）
    public var grainSize = 0.0
    /// 明るい所の縁が赤くにじむ量
    public var halation = 0.0
    /// 映写機の中でフィルムが揺れる量
    public var weave = 0.0
    /// 明るさのちらつき
    public var flicker = 0.0

    /// そのフィルムらしい初期値
    public init(_ s: FilmStock) {
        stock = s.id; print = s.print; grain = s.grain; grainSize = s.grainSize; halation = s.halation; weave = s.weave; flicker = s.flicker
    }
}

// MARK: - フィルムの種類

/// 公開されている特性の傾向に寄せた近似。実物を測ったものではない。
public struct FilmStock: Identifiable, Sendable {
    public let id: String, label: String, group: String, note: String

    // 質感の初期値
    public var print = "scan"
    public var grain = 0.25, grainSize = 0.2, halation = 0.15, weave = 0.0, flicker = 0.0
    /// 粒子や揺れが変わる速さ（1秒あたりのコマ数）
    public var rate = 24.0

    // 撮影と現像
    /// 特性曲線の傾き（赤・緑・青の層）。層ごとに少し変えると、影と光で色味がずれる。
    var gamma = SIMD3(0.60, 0.60, 0.60)
    /// 黒つぶれと白飛びが始まる位置（中間の灰色から数えた露光の桁）
    var toe = -1.95, shoulder = 1.35
    /// 各層がほかの色も感じてしまう割合
    var bleed = 0.06
    /// 現像で層どうしが抑え合い、色が冴える強さ
    var couple = 0.25
    /// 光の色への感じ方（露光の桁）。電球用のフィルムは青をよく感じる。
    var balance = SIMD3(0.0, 0.0, 0.0)
    /// 色ごとの癖
    var bands = ColorBands()
    /// 白黒フィルムの、赤・緑・青の感じ方
    var mono: SIMD3<Double>?
    public var isMono: Bool { mono != nil }

    init(_ id: String, _ label: String, _ group: String, _ note: String, _ configure: (inout FilmStock) -> Void) {
        self.id = id; self.label = label; self.group = group; self.note = note
        configure(&self)
    }
}

/// 焼き付け。同じネガでも、何に焼くかで仕上がりが変わる。
public struct FilmPrint: Identifiable, Sendable {
    public let id: String, label: String
    /// 中間の濃さでの傾きと、いちばん濃い黒
    var slope = SIMD3(1.65, 1.65, 1.65), depth = 2.9
    /// 黒と白の色（画面の値）
    var black = SIMD3(0.008, 0.008, 0.010), white = SIMD3(0.985, 0.985, 0.985)
    /// 中間の明るさ（画面の値）と色味
    var middle = 0.465, tint = SIMD3(0.0, 0.0, 0.0)
    init(_ id: String, _ label: String, _ configure: (inout FilmPrint) -> Void) { self.id = id; self.label = label; configure(&self) }
}

public enum Films {
    public static let prints: [FilmPrint] = [
        .init("scan", "スキャン") { _ in },
        .init("paper", "印画紙") { $0.slope = .init(1.80, 1.80, 1.76); $0.depth = 2.1; $0.black = .init(0.040, 0.034, 0.040); $0.white = .init(0.985, 0.975, 0.955); $0.tint = .init(0.006, 0, -0.004) },
        .init("cinema", "映画のプリント") { $0.slope = .init(2.10, 2.02, 1.90); $0.depth = 3.1; $0.white = .init(0.985, 0.970, 0.930); $0.middle = 0.45; $0.tint = .init(0.008, 0.002, -0.006) },
        .init("faded", "色あせたプリント") { $0.slope = .init(1.42, 1.58, 1.52); $0.depth = 2.1; $0.black = .init(0.095, 0.068, 0.082); $0.white = .init(0.975, 0.925, 0.850); $0.middle = 0.49; $0.tint = .init(0.030, -0.012, -0.012) },
    ]
    public static func print(_ id: String) -> FilmPrint { prints.first { $0.id == id } ?? prints[0] }

    public static let all: [FilmStock] = [
        .init("portra400", "ポートラ 400 風", "カラーネガ", "肌がやわらかく、明るい所が粘る。人物や日常に") {
            $0.gamma = .init(0.565, 0.560, 0.535); $0.shoulder = 1.6; $0.couple = 0.12; $0.balance = .init(0.014, 0, -0.012); $0.grain = 0.22
            $0.bands = .init([.red: .init(0.12, -0.05, 0.03), .orange: .init(-0.06, -0.08, 0.02), .yellow: .init(-0.08, -0.05, 0), .green: .init(-0.15, -0.22, 0), .aqua: .init(0.05, -0.12, 0.04), .blue: .init(-0.12, -0.15, 0.05)])
        },
        .init("gold200", "ゴールド 200 風", "カラーネガ", "黄みのあるあたたかい色。昔の家族写真のように") {
            $0.gamma = .init(0.62, 0.60, 0.55); $0.couple = 0.16; $0.balance = .init(0.042, 0.006, -0.052); $0.grain = 0.3; $0.grainSize = 0.28; $0.print = "paper"
            $0.bands = .init([.orange: .init(0, 0.02, 0), .yellow: .init(-0.20, 0.06, 0), .green: .init(-0.28, -0.20, -0.08), .blue: .init(-0.15, -0.12, 0)])
        },
        .init("superia400", "スーペリア 400 風", "カラーネガ", "緑と青がすっきり。影にわずかな緑") {
            $0.gamma = .init(0.615, 0.590, 0.595); $0.couple = 0.16; $0.balance = .init(-0.022, 0.022, 0.018); $0.grain = 0.32; $0.grainSize = 0.28
            $0.bands = .init([.red: .init(-0.08, 0.10, 0), .yellow: .init(0.10, 0, 0), .green: .init(0.20, 0.0, -0.06), .aqua: .init(0.05, 0.05, 0), .blue: .init(-0.05, 0.05, -0.05)])
        },
        .init("ektar100", "エクター 100 風", "カラーネガ", "粒が細かく、赤と青が濃い。風景や旅行に") {
            $0.gamma = .init(0.665, 0.655, 0.660); $0.shoulder = 1.25; $0.couple = 0.30; $0.balance = .init(0.018, 0, 0); $0.grain = 0.1; $0.grainSize = 0.08; $0.halation = 0.1
            $0.bands = .init([.red: .init(0.05, 0.14, -0.06), .green: .init(0.08, -0.14, -0.12), .aqua: .init(0.10, 0.10, -0.06), .blue: .init(-0.05, 0.16, -0.12)])
        },
        .init("disposable", "使い捨てカメラ風", "カラーネガ", "粒が粗く、黒が浮いた気軽な写り") {
            $0.gamma = .init(0.70, 0.655, 0.615); $0.toe = -1.55; $0.shoulder = 1.1; $0.couple = 0.18; $0.balance = .init(0.028, 0.016, -0.026); $0.grain = 0.55; $0.grainSize = 0.45; $0.halation = 0.28; $0.print = "paper"
            $0.bands = .init([.green: .init(-0.12, 0.05, -0.05), .blue: .init(-0.25, -0.05, -0.05)])
        },

        .init("vision250d", "映画用 昼光 250D 風", "映画", "落ち着いた色と深い黒。昼の屋外に") {
            $0.gamma = .init(0.540, 0.540, 0.545); $0.shoulder = 1.75; $0.couple = 0.22; $0.grain = 0.18; $0.halation = 0.12; $0.weave = 0.08; $0.print = "cinema"
            $0.bands = .init([.green: .init(0.05, -0.18, -0.04), .aqua: .init(0, -0.05, -0.03), .blue: .init(-0.18, -0.08, -0.05)])
        },
        .init("vision500t", "映画用 電球光 500T 風", "映画", "青みがかった影とあたたかい明かり。夜や室内に") {
            $0.gamma = .init(0.565, 0.540, 0.520); $0.shoulder = 1.75; $0.couple = 0.2; $0.balance = .init(-0.055, 0, 0.075); $0.grain = 0.34; $0.grainSize = 0.25; $0.halation = 0.22; $0.weave = 0.08; $0.print = "cinema"
            $0.bands = .init([.orange: .init(0, 0.12, 0.05), .green: .init(0.22, -0.2, 0), .blue: .init(-0.22, 0, -0.02)])
        },
        .init("cine800", "シネマ 800T 風", "映画", "街の灯が赤くにじむ。夜景やイルミネーションに") {
            $0.gamma = .init(0.600, 0.565, 0.545); $0.shoulder = 1.6; $0.couple = 0.26; $0.balance = .init(-0.045, 0.004, 0.080); $0.grain = 0.42; $0.grainSize = 0.32; $0.halation = 0.85
            $0.bands = .init([.red: .init(0, 0.12, 0.04), .green: .init(0.25, -0.1, 0), .aqua: .init(0, 0.1, 0)])
        },

        .init("velvia50", "ベルビア 50 風", "リバーサル", "空も花もとびきり濃い。風景や紅葉に") {
            $0.gamma = .init(0.800, 0.790, 0.815); $0.toe = -1.75; $0.shoulder = 1.0; $0.bleed = 0.03; $0.couple = 0.30; $0.balance = .init(0.015, -0.012, 0.012); $0.grain = 0.08; $0.grainSize = 0.08; $0.halation = 0.08
            $0.bands = .init([.red: .init(-0.05, 0.10, -0.04), .yellow: .init(0.04, 0.06, 0), .green: .init(0.10, 0.02, -0.20), .blue: .init(0.08, 0.14, -0.12), .purple: .init(0.05, 0.10, 0)])
        },
        .init("provia100", "プロビア 100 風", "リバーサル", "見たままに近い、澄んだ色") {
            $0.gamma = .init(0.705, 0.705, 0.725); $0.toe = -1.85; $0.shoulder = 1.15; $0.bleed = 0.04; $0.couple = 0.14; $0.balance = .init(-0.010, 0, 0.018); $0.grain = 0.09; $0.grainSize = 0.1; $0.halation = 0.08
            $0.bands = .init([.green: .init(0.05, -0.12, -0.08), .blue: .init(0, 0.04, -0.05)])
        },
        .init("kodachrome", "コダクローム 64 風", "リバーサル", "深い赤と締まった影。雑誌の写真のように") {
            $0.gamma = .init(0.780, 0.735, 0.690); $0.toe = -1.75; $0.shoulder = 1.1; $0.bleed = 0.05; $0.couple = 0.16; $0.balance = .init(0.028, 0, -0.022); $0.grain = 0.16; $0.grainSize = 0.15; $0.halation = 0.12
            $0.bands = .init([.red: .init(-0.12, 0.22, -0.12), .orange: .init(-0.08, 0.05, 0), .yellow: .init(-0.12, 0.05, 0), .green: .init(0.12, -0.24, -0.10), .aqua: .init(0.12, 0, -0.10), .blue: .init(-0.15, 0.06, -0.15)])
        },

        .init("trix400", "トライ X 400 風", "白黒", "しっかりした粒と力強い濃淡") {
            $0.gamma = .init(repeating: 0.70); $0.mono = .init(0.30, 0.42, 0.28); $0.grain = 0.48; $0.grainSize = 0.35
        },
        .init("acros100", "アクロス 100 風", "白黒", "粒が細かく、なめらかな階調") {
            $0.gamma = .init(repeating: 0.625); $0.mono = .init(0.18, 0.54, 0.28); $0.shoulder = 1.5; $0.grain = 0.12; $0.grainSize = 0.1; $0.halation = 0.08
        },
        .init("bw3200", "高感度 3200 風", "白黒", "粗い粒とふわりとした光。夜や屋内に") {
            $0.gamma = .init(repeating: 0.645); $0.toe = -1.6; $0.mono = .init(0.40, 0.36, 0.24); $0.grain = 0.85; $0.grainSize = 0.62; $0.halation = 0.35; $0.print = "paper"
        },

        .init("super8", "8ミリ風", "小さなフィルム", "大きな粒、揺れ、ちらつき。昔のホームムービーに") {
            $0.gamma = .init(0.715, 0.680, 0.610); $0.toe = -1.45; $0.shoulder = 1.0; $0.couple = 0.18; $0.balance = .init(0.044, 0.008, -0.042); $0.rate = 18
            $0.grain = 0.8; $0.grainSize = 0.85; $0.halation = 0.45; $0.weave = 0.6; $0.flicker = 0.4; $0.print = "paper"
            $0.bands = .init([.red: .init(0.10, 0.10, 0), .green: .init(-0.20, -0.18, 0), .blue: .init(-0.30, -0.18, 0)])
        },
        .init("film16", "16ミリ風", "小さなフィルム", "ざらりとした粒と、かすかな揺れ。記録映画のように") {
            $0.gamma = .init(0.590, 0.580, 0.555); $0.couple = 0.18; $0.balance = .init(0.012, 0.008, -0.018); $0.grain = 0.58; $0.grainSize = 0.58; $0.halation = 0.28; $0.weave = 0.28; $0.flicker = 0.14; $0.print = "cinema"
            $0.bands = .init([.green: .init(-0.05, -0.18, 0), .blue: .init(-0.20, -0.15, 0)])
        },
        .init("instant", "インスタント風", "小さなフィルム", "淡い黒とくすんだ色。その場で出てくる写真のように") {
            $0.gamma = .init(0.690, 0.720, 0.665); $0.toe = -1.7; $0.shoulder = 1.0; $0.bleed = 0.13; $0.couple = 0.12; $0.balance = .init(0.010, 0.022, -0.012); $0.grain = 0.16; $0.grainSize = 0.6; $0.halation = 0.3; $0.print = "faded"
            $0.bands = .init([.green: .init(0.25, -0.12, 0.05), .blue: .init(-0.30, -0.10, 0.08)])
        },
    ]
    public static func stock(_ id: String?) -> FilmStock? { id.flatMap { id in all.first { $0.id == id } } }
}

// MARK: - 色の計算

/// 画面の色を、フィルムに撮って焼き付けた色に変える
public struct FilmMath: Sendable {
    public typealias RGB = ColorMath.RGB
    private typealias V = SIMD3<Double>
    private let stock: FilmStock, print: FilmPrint
    private let bands: ColorMath?
    /// 焼き付けの光の強さと傾き、出来上がりの白をそろえる倍率
    private var light = V.zero, steep = V.zero, lift = V.one
    /// 焼き付けでも沈みきらない黒のうち、差し引く光の量
    private var floor = V.zero

    /// 中間の灰色（反射率 18%）
    private static let gray = 0.18

    public init(_ stock: FilmStock, print: FilmPrint) {
        self.stock = stock; self.print = print
        bands = stock.bands.isIdentity || stock.mono != nil ? nil : ColorMath(.make { $0.bands = stock.bands })
        // 中間の灰色と白が、決めた明るさに仕上がるよう焼き付けの光を合わせる（黒を持ち上げる分は先に差し引く）
        let toned = V(repeating: print.middle) + (stock.mono == nil ? print.tint : print.tint * 0.35)
        let goal = V { Self.linear((toned[$0] - print.black[$0]) / (1 - print.black[$0])) }
        for _ in 0..<12 {
            for k in 0..<3 {
                let d = -log10(min(0.9, goal[k] / lift[k])) / print.depth
                light[k] = log(d / (1 - d)); steep[k] = print.slope[k] / (print.depth * d * (1 - d))
            }
            // 光の色への感じ方は色味として残し、明るさの基準には含めない
            let white = develop(V(repeating: 1), balanced: false)
            for k in 0..<3 { lift[k] *= 1 / white[k] }
        }
        floor = develop(.zero, balanced: false) * 0.8
    }

    private static func linear(_ v: Double) -> Double { v <= 0.04045 ? max(0, v) / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    private static func display(_ v: Double) -> Double { v <= 0.0031308 ? max(0, v) * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }

    /// 露光の桁から濃さへ。両端がなだらかに寝る。
    private func density(_ x: Double) -> Double {
        func soft(_ u: Double) -> Double { let w = 0.24; return u > 6 ? u : w * log(1 + exp(u / w)) }
        return soft(x - stock.toe) - soft(x - stock.shoulder)
    }

    /// 光の量（線形）を受けて、焼き上がった面の明るさ（線形）を返す
    private func develop(_ scene: V, balanced: Bool = true) -> V {
        // 写真は撮った時点で明るい所が詰まっているので、フィルムの粘りが出るよう少し戻す
        let top = scene.max(), open = scene * (1 + 0.3 * top * top)
        let e: V
        if let m = stock.mono { e = V(repeating: (open * m).sum()) } else { e = open * (1 - stock.bleed * 1.5) + V(repeating: open.sum() / 3) * stock.bleed * 1.5 }
        let base = density(0)
        var n = V { (density(log10(max(e[$0], 1e-5) / Self.gray) + (balanced ? stock.balance[$0] : 0)) - base) * stock.gamma[$0] }
        let mean = n.sum() / 3
        n = V(repeating: mean) + (n - V(repeating: mean)) * (1 + stock.couple)
        return V { lift[$0] * pow(10, -print.depth / (1 + exp(-(light[$0] - steep[$0] * n[$0])))) }
    }

    public func callAsFunction(_ c: RGB) -> RGB {
        let out = develop(V { Self.linear(Double(min(max(c[$0], 0), 1))) })
        var v = V { print.black[$0] + (print.white[$0] - print.black[$0]) * Self.display(min(1, max(0, out[$0] - floor[$0]) / (1 - floor[$0]))) }
        if stock.mono != nil { // 白黒は、焼き付けの色味をごく薄く残す
            v = V(repeating: v.sum() / 3) * 0.65 + v * 0.35
        }
        let r = RGB(Float(v.x), Float(v.y), Float(v.z)).clamped(lowerBound: .zero, upperBound: .one)
        return bands.map { $0(r) } ?? r
    }

    /// 赤がいちばん速く回る順に並べた変換表
    public func table(_ n: Int = 33) -> [RGB] {
        var out: [RGB] = []; out.reserveCapacity(n * n * n)
        for b in 0..<n { for g in 0..<n { for r in 0..<n { out.append(self(RGB(Float(r), Float(g), Float(b)) / Float(n - 1))) } } }
        return out
    }
}

private extension SIMD3 where Scalar == Double {
    init(_ f: (Int) -> Double) { self.init(f(0), f(1), f(2)) }
}
