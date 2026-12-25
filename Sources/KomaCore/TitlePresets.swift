import Foundation

public struct TitlePreset: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let category: String
    /// 既定の長さ（秒）
    public let seconds: Double
    public let spec: TitleSpec
}

/// 書体の一覧。日本語を含まない欧文書体では、描画時に近い印象の和文書体を補う。
public enum FontCatalog {
    public struct Family: Identifiable, Sendable {
        public let id: String
        public let label: String
        public let group: String
    }
    public static let all: [Family] = [
        .init(id: "HiraginoSans-W3", label: "ヒラギノ角ゴ W3", group: "ゴシック"),
        .init(id: "HiraginoSans-W6", label: "ヒラギノ角ゴ W6", group: "ゴシック"),
        .init(id: "HiraginoSans-W8", label: "ヒラギノ角ゴ W8", group: "ゴシック"),
        .init(id: "HiraginoSans-W9", label: "ヒラギノ角ゴ W9", group: "ゴシック"),
        .init(id: "ToppanBunkyuMidashiGothicStdN-ExtraBold", label: "凸版文久見出しゴシック", group: "ゴシック"),
        .init(id: "YuGo-Medium", label: "游ゴシック", group: "ゴシック"),
        .init(id: "YuGo-Bold", label: "游ゴシック 太字", group: "ゴシック"),
        .init(id: "HiraMinProN-W3", label: "ヒラギノ明朝 W3", group: "明朝"),
        .init(id: "HiraMinProN-W6", label: "ヒラギノ明朝 W6", group: "明朝"),
        .init(id: "YuMin-Medium", label: "游明朝", group: "明朝"),
        .init(id: "YuMin-Extrabold", label: "游明朝 極太", group: "明朝"),
        .init(id: "ToppanBunkyuMidashiMinchoStdN-ExtraBold", label: "凸版文久見出し明朝", group: "明朝"),
        .init(id: "HiraMaruProN-W4", label: "ヒラギノ丸ゴ", group: "丸・手書き"),
        .init(id: "TsukuARdGothic-Bold", label: "筑紫A丸ゴシック", group: "丸・手書き"),
        .init(id: "TsukuBRdGothic-Bold", label: "筑紫B丸ゴシック", group: "丸・手書き"),
        .init(id: "Klee-Medium", label: "クレー", group: "丸・手書き"),
        .init(id: "Klee-Demibold", label: "クレー 太字", group: "丸・手書き"),
        .init(id: "YuKyo_Yoko-Bold", label: "游教科書体", group: "丸・手書き"),
        .init(id: "Futura-Bold", label: "Futura Bold", group: "欧文"),
        .init(id: "Futura-Medium", label: "Futura Medium", group: "欧文"),
        .init(id: "AvenirNext-Heavy", label: "Avenir Next Heavy", group: "欧文"),
        .init(id: "AvenirNext-Medium", label: "Avenir Next", group: "欧文"),
        .init(id: "HelveticaNeue-CondensedBlack", label: "Helvetica Condensed", group: "欧文"),
        .init(id: "HelveticaNeue-Thin", label: "Helvetica Thin", group: "欧文"),
        .init(id: "DINCondensed-Bold", label: "DIN Condensed", group: "欧文"),
        .init(id: "DINAlternate-Bold", label: "DIN Alternate", group: "欧文"),
        .init(id: "Impact", label: "Impact", group: "欧文"),
        .init(id: "Didot", label: "Didot", group: "欧文セリフ"),
        .init(id: "Didot-Bold", label: "Didot Bold", group: "欧文セリフ"),
        .init(id: "BodoniSvtyTwoITCTT-Bold", label: "Bodoni", group: "欧文セリフ"),
        .init(id: "Baskerville-Italic", label: "Baskerville Italic", group: "欧文セリフ"),
        .init(id: "Copperplate-Bold", label: "Copperplate", group: "欧文セリフ"),
        .init(id: "AmericanTypewriter-Bold", label: "American Typewriter", group: "欧文セリフ"),
        .init(id: "SnellRoundhand-Bold", label: "Snell Roundhand", group: "欧文手書き"),
        .init(id: "SignPainter-HouseScript", label: "SignPainter", group: "欧文手書き"),
        .init(id: "BradleyHandITCTT-Bold", label: "Bradley Hand", group: "欧文手書き"),
        .init(id: "Noteworthy-Bold", label: "Noteworthy", group: "欧文手書き"),
        .init(id: "MarkerFelt-Wide", label: "Marker Felt", group: "欧文手書き"),
        .init(id: "Chalkduster", label: "Chalkduster", group: "欧文手書き"),
        .init(id: "Phosphate-Inline", label: "Phosphate", group: "欧文飾り"),
        .init(id: "Menlo-Bold", label: "Menlo", group: "欧文飾り"),
    ]
    public static func label(_ id: String) -> String { all.first { $0.id == id }?.label ?? id }

    /// 欧文書体に添える和文書体
    public static func companion(_ id: String) -> String {
        if id.hasPrefix("Didot") || id.hasPrefix("Bodoni") || id.hasPrefix("Copperplate") || id.hasPrefix("Academy") { return "YuMin-Extrabold" }
        if id.hasPrefix("Baskerville") || id.hasPrefix("Snell") { return "YuMin-Demibold" }
        if id.hasPrefix("SignPainter") || id.hasPrefix("Bradley") || id.hasPrefix("Noteworthy") || id.hasPrefix("Chalk") { return "Klee-Demibold" }
        if id.hasPrefix("Marker") { return "TsukuARdGothic-Bold" }
        if id.hasPrefix("AmericanTypewriter") { return "ToppanBunkyuMidashiMinchoStdN-ExtraBold" }
        if id.hasSuffix("Thin") || id.hasSuffix("Light") { return "HiraginoSans-W1" }
        if id.hasSuffix("Medium") { return "HiraginoSans-W4" }
        if id.hasPrefix("Impact") || id.hasPrefix("DINC") || id.hasPrefix("HelveticaNeue-Cond") || id.hasPrefix("Phosphate") || id.contains("Heavy") { return "HiraginoSans-W9" }
        return "HiraginoSans-W7"
    }
}

public enum TitlePresets {
    static let ink = RGBA(hex: "#17181B")
    static let paper = RGBA(hex: "#F7F4EC")
    static let sun = RGBA(hex: "#FFC22E")
    static let coral = RGBA(hex: "#FF5D52")
    static let sky = RGBA(hex: "#4CC3FF")
    static let mint = RGBA(hex: "#5BE3B0")
    static let rose = RGBA(hex: "#FF7FAE")

    private static func anim(_ e: inout TitleElement, _ i: String, _ d: Double = 0.6, delay: Double = 0, out: String? = "fade", loop: String? = nil) {
        e.animIn = LayerAnimation(i, d)
        e.animOut = out.map { LayerAnimation($0, 0.4) }
        e.animLoop = loop.map { LayerAnimation($0, 1) }
        e.delay = delay
    }
    private static func soft(_ e: inout TitleElement, _ alpha: Double = 0.45, _ blur: Double = 0.22) {
        e.shadowColor = RGBA(0, 0, 0, alpha); e.shadowBlur = blur; e.shadowY = 0.03
    }
    private static func p(_ id: String, _ label: String, _ category: String, _ seconds: Double = 3, x: Double = 0.5, y: Double = 0.5,
                          roll: Bool = false, _ elements: [TitleElement]) -> TitlePreset {
        // 要素の id を固定し、一覧の見本を描くたびに作り直さなくて済むようにする
        TitlePreset(id: id, label: label, category: category, seconds: seconds,
                    spec: TitleSpec(presetID: id, anchorX: x, anchorY: y, isRoll: roll, elements: elements))
    }

    public static let all: [TitlePreset] = opening + months + headings + lowerThirds + captions + numbers + handmade + endings

    public static func preset(_ id: String) -> TitlePreset? { index[id] }
    private static let index = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// 文字を差し替えたタイトルを作る
    public static func spec(_ id: String, _ texts: [String] = []) -> TitleSpec {
        var s = (preset(id) ?? headings[0]).spec
        for i in s.elements.indices { s.elements[i].id = UUID() }
        if !texts.isEmpty { s.texts = texts }
        return s
    }

    // MARK: まとめ動画の幕開け

    static let opening: [TitlePreset] = [
        p("yearBig", "年号どーん", "オープニング", 4, [
            .text("2026", font: "Futura-Bold", size: 0.46) { anim(&$0, "charMask", 0.9, out: "zoomIn"); $0.tracking = -0.03; soft(&$0, 0.35) },
            .text("この一年の、ぜんぶ。", font: "HiraginoSans-W6", size: 0.055, dy: 0.29) { anim(&$0, "charFade", 0.9, delay: 0.7); $0.tracking = 0.18; soft(&$0) },
        ]),
        p("yearCount", "年号カウントアップ", "オープニング", 4.5, [
            .text("{n}", font: "DINCondensed-Bold", size: 0.5) { $0.countFrom = 2000; $0.countTo = 2026; $0.countDuration = 1.8; anim(&$0, "fade", 0.2, out: "blur"); soft(&$0, 0.35) },
            .shape(.line, w: 0.62, h: 0.008, dy: 0.22, color: sun) { anim(&$0, "wipe", 0.7, delay: 1.7) },
            .text("BEST MOMENTS", font: "DINAlternate-Bold", size: 0.062, dy: 0.285) { anim(&$0, "tracking", 0.9, delay: 1.8); $0.tracking = 0.36; soft(&$0) },
        ]),
        p("yearOutline", "年号アウトライン", "オープニング", 4, [
            .text("2026", font: "AvenirNext-Heavy", size: 0.5, color: .clear) { $0.strokes = [TextStroke(.white, 0.012)]; anim(&$0, "zoomOut", 1.0); $0.tracking = -0.02 },
            .text("わたしの一年", font: "HiraginoSans-W8", size: 0.12) { anim(&$0, "charRise", 0.9, delay: 0.5); $0.tracking = 0.1; soft(&$0, 0.5) },
        ]),
        p("cinemaTitle", "映画のタイトル", "オープニング", 5, [
            .text("二〇二六年の記録", font: "YuMin-Demibold", size: 0.12) { anim(&$0, "tracking", 2.0, out: "blur"); $0.tracking = 0.32; soft(&$0, 0.4, 0.4) },
            .text("A YEAR IN MOTION", font: "Didot", size: 0.04, dy: 0.13, color: RGBA(1, 1, 1, 0.85)) { anim(&$0, "fade", 1.4, delay: 1.0); $0.tracking = 0.5 },
        ]),
        p("verticalMincho", "縦書き明朝", "オープニング", 5, x: 0.5, y: 0.5, [
            .text("二〇二六年", font: "YuMin-Extrabold", size: 0.13, dx: 0.09) { $0.isVertical = true; anim(&$0, "charFade", 1.6); $0.tracking = 0.1; soft(&$0, 0.5, 0.35) },
            .text("ありがとうの一年", font: "YuMin-Demibold", size: 0.055, dx: -0.09, dy: 0.06) { $0.isVertical = true; anim(&$0, "charFade", 1.4, delay: 0.9); $0.tracking = 0.16; soft(&$0, 0.5, 0.35) },
        ]),
        p("frameTitle", "枠の中に題名", "オープニング", 4, [
            .shape(.frame, w: 1.32, h: 0.42) { $0.lineWidth = 0.007; anim(&$0, "wipe", 0.8) },
            .text("2026 MEMORIES", font: "Futura-Medium", size: 0.115, dy: -0.03) { anim(&$0, "charMask", 0.9, delay: 0.3); $0.tracking = 0.08; soft(&$0) },
            .text("1月から12月まで", font: "HiraginoSans-W4", size: 0.045, dy: 0.095) { anim(&$0, "fade", 0.7, delay: 0.9); $0.tracking = 0.25; soft(&$0) },
        ]),
        p("popStack", "ポップな積み文字", "オープニング", 3.5, [
            .text("2026", font: "Futura-Bold", size: 0.24, dy: -0.15, color: ink) { $0.plate = sun; $0.platePadX = 0.22; $0.platePadY = 0.02; $0.rotation = -4; anim(&$0, "pop", 0.45) },
            .text("楽しかったこと", font: "HiraginoSans-W9", size: 0.115, dy: 0.055, color: .white) { $0.plate = coral; $0.platePadX = 0.3; $0.platePadY = 0.14; $0.rotation = 2; anim(&$0, "pop", 0.45, delay: 0.18) },
            .text("ぜんぶ見せます", font: "HiraginoSans-W8", size: 0.075, dy: 0.21, color: ink) { $0.plate = .white; $0.platePadX = 0.35; $0.platePadY = 0.2; $0.rotation = -1.5; anim(&$0, "pop", 0.45, delay: 0.36) },
        ]),
        p("neonSign", "ネオン管", "オープニング", 4, [
            .text("2026", font: "SignPainter-HouseScript", size: 0.4, color: RGBA(hex: "#FFF3FA")) { $0.shadowColor = RGBA(hex: "#FF2F92"); $0.shadowBlur = 0.28; $0.strokes = [TextStroke(RGBA(hex: "#FF5FAE"), 0.012)]; anim(&$0, "flicker", 1.0, loop: "neon") },
            .text("good night, good year", font: "SignPainter-HouseScript", size: 0.09, dy: 0.24, color: RGBA(hex: "#E9FBFF")) { $0.shadowColor = RGBA(hex: "#18C8FF"); $0.shadowBlur = 0.4; anim(&$0, "flicker", 0.9, delay: 0.7) },
        ]),
        p("goldLux", "金色の祝賀", "オープニング", 4.5, [
            .text("Happy New Year", font: "SnellRoundhand-Bold", size: 0.17, dy: -0.15, color: RGBA(hex: "#FFF1C4")) { $0.color2 = RGBA(hex: "#D59B2D"); anim(&$0, "wipe", 1.2); soft(&$0, 0.4) },
            .text("2027", font: "Didot-Bold", size: 0.34, dy: 0.07, color: RGBA(hex: "#FFF4D0")) { $0.color2 = RGBA(hex: "#C98A1B"); anim(&$0, "charRise", 1.0, delay: 0.7); $0.tracking = 0.04; soft(&$0, 0.45) },
        ]),
        p("glitchTitle", "グリッチ", "オープニング", 3, [
            .text("REWIND 2026", font: "HelveticaNeue-CondensedBlack", size: 0.2, dx: 0.008, color: RGBA(1, 0.1, 0.3, 0.85)) { anim(&$0, "flicker", 0.6, loop: "jitter") },
            .text("REWIND 2026", font: "HelveticaNeue-CondensedBlack", size: 0.2, dx: -0.008, color: RGBA(0.1, 0.95, 1, 0.85)) { anim(&$0, "flicker", 0.5, delay: 0.05, loop: "jitter") },
            .text("REWIND 2026", font: "HelveticaNeue-CondensedBlack", size: 0.2) { anim(&$0, "flicker", 0.4) },
        ]),
    ]

    // MARK: 月と日付

    static let months: [TitlePreset] = [
        p("monthBig", "月 大きな数字", "月・日付", 2.2, [
            .text("4", font: "Futura-Bold", size: 0.56, dy: -0.05) { anim(&$0, "charMask", 0.6, out: "slideUp"); soft(&$0, 0.45) },
            .text("April", font: "SnellRoundhand-Bold", size: 0.15, dx: 0.02, dy: 0.31, color: sun) { anim(&$0, "wipe", 0.7, delay: 0.3); soft(&$0, 0.5) },
        ]),
        p("monthLine", "月 すっきり", "月・日付", 2.4, [
            .text("4月", font: "HiraginoSans-W8", size: 0.19, dy: -0.03) { anim(&$0, "rise", 0.6, out: "fade"); soft(&$0, 0.5, 0.3) },
            .shape(.line, w: 0.18, h: 0.006, dy: 0.1) { anim(&$0, "wipe", 0.5, delay: 0.25); $0.shadowColor = RGBA(0, 0, 0, 0.5); $0.shadowBlur = 0.02 },
            .text("APRIL", font: "Futura-Medium", size: 0.042, dy: 0.15) { $0.tracking = 0.6; anim(&$0, "fade", 0.6, delay: 0.4); soft(&$0) },
        ]),
        p("monthCorner", "月 すみに小さく", "月・日付", 3, x: 0.06, y: 0.12, [
            .text("4", font: "DINCondensed-Bold", size: 0.2, dx: 0) { $0.align = .left; anim(&$0, "slideDown", 0.5); soft(&$0, 0.4) },
            .text("APRIL 2026", font: "DINAlternate-Bold", size: 0.036, dx: 0.12, dy: 0.02) { $0.align = .left; $0.tracking = 0.12; anim(&$0, "fade", 0.5, delay: 0.25); soft(&$0) },
        ]),
        p("monthVertical", "月 縦書き", "月・日付", 2.6, x: 0.88, y: 0.4, [
            .text("四月", font: "YuMin-Extrabold", size: 0.15) { $0.isVertical = true; anim(&$0, "charFade", 0.9); soft(&$0, 0.5, 0.3) },
        ]),
        p("monthStamp", "月 スタンプ", "月・日付", 2.2, [
            .shape(.ellipse, w: 0.5, h: 0.5, color: coral) { anim(&$0, "pop", 0.4); $0.opacity = 0.95 },
            .text("4月", font: "HiraginoSans-W9", size: 0.19) { anim(&$0, "pop", 0.4, delay: 0.1) },
            .text("APR", font: "Futura-Bold", size: 0.05, dy: 0.14) { $0.tracking = 0.3; anim(&$0, "fade", 0.4, delay: 0.25) },
        ]),
        p("monthTape", "月 マスキングテープ", "月・日付", 2.6, x: 0.5, y: 0.82, [
            .text("4月のこと", font: "Klee-Demibold", size: 0.085, color: ink) { $0.plate = RGBA(hex: "#FFE48A", alpha: 0.94); $0.platePadX = 0.6; $0.platePadY = 0.24; $0.rotation = -2.5; anim(&$0, "wipe", 0.45) },
        ]),
        p("dateStampTitle", "日付 フィルムカメラ", "月・日付", 3, x: 0.93, y: 0.9, [
            .text("'26 4 12", font: "Menlo-Bold", size: 0.055, color: RGBA(hex: "#FF9A3C")) { $0.align = .right; $0.shadowColor = RGBA(hex: "#FF5A00", alpha: 0.9); $0.shadowBlur = 0.3; anim(&$0, "fade", 0.2) },
        ]),
        p("dateMinimal", "日付 小さく", "月・日付", 3, x: 0.06, y: 0.9, [
            .text("2026.04.12", font: "DINAlternate-Bold", size: 0.042) { $0.align = .left; $0.tracking = 0.08; anim(&$0, "fade", 0.4); soft(&$0, 0.55) },
        ]),
        p("dayPlace", "日付と場所", "月・日付", 3.5, x: 0.07, y: 0.82, [
            .text("4月12日", font: "HiraginoSans-W6", size: 0.045) { $0.align = .left; $0.tracking = 0.06; anim(&$0, "slideRight", 0.5); soft(&$0, 0.5) },
            .text("鎌倉", font: "HiraginoSans-W8", size: 0.1, dy: 0.085) { $0.align = .left; $0.tracking = 0.06; anim(&$0, "charRise", 0.6, delay: 0.15); soft(&$0, 0.5) },
        ]),
    ]

    // MARK: 見出し

    static let headings: [TitlePreset] = [
        p("simple", "シンプル", "見出し", 3, [
            .text("タイトル", font: "HiraginoSans-W7", size: 0.12) { anim(&$0, "fade", 0.5); $0.tracking = 0.06; soft(&$0) },
        ]),
        p("simpleSub", "題名と一言", "見出し", 3.5, [
            .text("タイトルを入れる", font: "HiraginoSans-W8", size: 0.115, dy: -0.035) { anim(&$0, "charRise", 0.8); $0.tracking = 0.05; soft(&$0) },
            .text("ここに一言そえる", font: "HiraginoSans-W4", size: 0.046, dy: 0.075) { anim(&$0, "fade", 0.6, delay: 0.5); $0.tracking = 0.16; soft(&$0) },
        ]),
        p("sideBar", "縦線と見出し", "見出し", 3.5, x: 0.08, y: 0.5, [
            .shape(.rectangle, w: 0.014, h: 0.22, dx: 0.007, color: sun) { anim(&$0, "rise", 0.45) },
            .text("CHAPTER 1", font: "DINAlternate-Bold", size: 0.042, dx: 0.05, dy: -0.075, color: sun) { $0.align = .left; $0.tracking = 0.2; anim(&$0, "fade", 0.5, delay: 0.2); soft(&$0) },
            .text("はじまりの春", font: "HiraginoSans-W8", size: 0.115, dx: 0.046, dy: 0.03) { $0.align = .left; anim(&$0, "slideRight", 0.6, delay: 0.1); soft(&$0) },
        ]),
        p("bigImpact", "極太インパクト", "見出し", 2, [
            .text("最高の夏", font: "HiraginoSans-W9", size: 0.27) { anim(&$0, "zoomOut", 0.28, out: "zoomIn"); $0.tracking = -0.04; soft(&$0, 0.35) },
        ]),
        p("knockBox", "帯に白抜き", "見出し", 3, [
            .text("旅のはじまり", font: "HiraginoSans-W8", size: 0.11, color: ink) { $0.plate = .white; $0.platePadX = 0.5; $0.platePadY = 0.34; anim(&$0, "wipe", 0.5, out: "wipe") },
        ]),
        p("magazine", "雑誌の表紙", "見出し", 4, x: 0.5, y: 0.5, [
            .text("KAMAKURA", font: "BodoniSvtyTwoITCTT-Bold", size: 0.27, dy: -0.3) { anim(&$0, "charFade", 1.0); $0.tracking = 0.02; soft(&$0, 0.25) },
            .text("海と坂道と、しらす丼。", font: "YuMin-Demibold", size: 0.05, dy: 0.34) { anim(&$0, "fade", 0.8, delay: 0.5); $0.tracking = 0.14; soft(&$0, 0.5) },
        ]),
        p("quote", "引用", "見出し", 4, [
            .text("“", font: "Didot-Bold", size: 0.3, dy: -0.17, color: sun) { anim(&$0, "fade", 0.6) },
            .text("たぶん、ずっと\n覚えている日。", font: "YuMin-Demibold", size: 0.088, dy: 0.05) { anim(&$0, "charFade", 1.4, delay: 0.2); $0.lineSpacing = 0.55; $0.tracking = 0.1; soft(&$0) },
        ]),
        p("typewriterTitle", "タイプライター", "見出し", 4, [
            .text("2026年、春。", font: "AmericanTypewriter-Bold", size: 0.1) { anim(&$0, "typewriter", 1.6); $0.tracking = 0.04; soft(&$0) },
        ]),
        p("gradientPop", "グラデーション", "見出し", 3, [
            .text("SUMMER", font: "AvenirNext-Heavy", size: 0.27, color: RGBA(hex: "#FFE259")) { $0.color2 = RGBA(hex: "#FF4E8A"); anim(&$0, "charPop", 0.8); $0.tracking = -0.01; soft(&$0, 0.3) },
        ]),
        p("bracket", "かぎかっこ", "見出し", 3.2, [
            .shape(.bracket, w: 0.96, h: 0.34) { $0.lineWidth = 0.008; anim(&$0, "zoomIn", 0.5) },
            .text("忘れられない一日", font: "HiraginoSans-W6", size: 0.092) { $0.tracking = 0.08; anim(&$0, "blur", 0.6, delay: 0.15); soft(&$0) },
        ]),
    ]

    // MARK: 下に置く名前や場所

    static let lowerThirds: [TitlePreset] = [
        p("lowerBar", "色帯", "名前・場所", 4, x: 0.07, y: 0.82, [
            .text("鎌倉・由比ガ浜", font: "HiraginoSans-W7", size: 0.062, color: .white) { $0.align = .left; $0.plate = ink.with(alpha: 0.88); $0.platePadX = 0.5; $0.platePadY = 0.36; anim(&$0, "wipe", 0.45, out: "wipe") },
            .shape(.rectangle, w: 0.012, h: 0.107, dx: -0.034, color: sun) { anim(&$0, "rise", 0.3) },
        ]),
        p("lowerDouble", "2段", "名前・場所", 4, x: 0.07, y: 0.8, [
            .text("宿に到着", font: "HiraginoSans-W8", size: 0.07, color: ink) { $0.align = .left; $0.plate = .white; $0.platePadX = 0.4; $0.platePadY = 0.28; anim(&$0, "slideRight", 0.45, out: "slideLeft") },
            .text("8月10日 15:20", font: "HiraginoSans-W6", size: 0.036, dy: 0.088, color: .white) { $0.align = .left; $0.plate = coral; $0.platePadX = 0.55; $0.platePadY = 0.42; anim(&$0, "slideRight", 0.45, delay: 0.14, out: "slideLeft") },
        ]),
        p("lowerPin", "地図ピン", "名前・場所", 4, x: 0.08, y: 0.86, [
            .shape(.ellipse, w: 0.044, h: 0.044, dx: 0.022, color: coral) { anim(&$0, "bounce", 0.6) },
            .shape(.ellipse, w: 0.016, h: 0.016, dx: 0.022) { anim(&$0, "bounce", 0.6, delay: 0.05) },
            .text("京都・嵐山", font: "HiraginoSans-W7", size: 0.058, dx: 0.066) { $0.align = .left; anim(&$0, "slideRight", 0.45, delay: 0.15); soft(&$0, 0.6) },
        ]),
        p("lowerSerif", "明朝でしっとり", "名前・場所", 4, x: 0.5, y: 0.86, [
            .text("尾道にて", font: "YuMin-Demibold", size: 0.062) { $0.tracking = 0.3; anim(&$0, "blur", 0.8); soft(&$0, 0.6, 0.35) },
            .shape(.line, w: 0.12, h: 0.003, dy: 0.06) { anim(&$0, "zoomIn", 0.7, delay: 0.3) },
        ]),
        p("lowerPerson", "人物紹介", "名前・場所", 4, x: 0.07, y: 0.82, [
            .text("なまえ", font: "HiraginoSans-W8", size: 0.075) { $0.align = .left; anim(&$0, "charRise", 0.5); soft(&$0, 0.6) },
            .text("ひとこと紹介", font: "HiraginoSans-W4", size: 0.038, dy: 0.072, color: sun) { $0.align = .left; anim(&$0, "fade", 0.5, delay: 0.3); soft(&$0, 0.6) },
        ]),
    ]

    // MARK: 字幕とテロップ

    static let captions: [TitlePreset] = [
        p("caption", "字幕 標準", "字幕・テロップ", 3, x: 0.5, y: 0.88, [
            .text("ここに字幕が入ります", font: "HiraginoSans-W6", size: 0.054) { $0.strokes = [TextStroke(RGBA(0, 0, 0, 0.85), 0.11)]; soft(&$0, 0.5) },
        ]),
        p("captionPlate", "字幕 黒座布団", "字幕・テロップ", 3, x: 0.5, y: 0.88, [
            .text("ここに字幕が入ります", font: "HiraginoSans-W5", size: 0.05) { $0.plate = RGBA(0, 0, 0, 0.68); $0.platePadX = 0.5; $0.platePadY = 0.3; $0.plateRadius = 0.14 },
        ]),
        p("telopYellow", "テロップ 黄色", "字幕・テロップ", 2.5, x: 0.5, y: 0.82, [
            .text("まさかの展開！", font: "HiraginoSans-W9", size: 0.115, color: RGBA(hex: "#FFF04A")) { $0.color2 = RGBA(hex: "#FFB800"); $0.strokes = [TextStroke(.white, 0.26), TextStroke(RGBA(hex: "#D3261F"), 0.15)]; soft(&$0, 0.5, 0.12); anim(&$0, "pop", 0.3, out: nil) },
        ]),
        p("telopWhite", "テロップ 白", "字幕・テロップ", 2.5, x: 0.5, y: 0.84, [
            .text("ついに到着", font: "HiraginoSans-W9", size: 0.1) { $0.strokes = [TextStroke(RGBA(hex: "#1D3F9C"), 0.2)]; soft(&$0, 0.55, 0.1); anim(&$0, "charPop", 0.4, out: nil) },
        ]),
        p("telopScream", "テロップ 絶叫", "字幕・テロップ", 1.8, [
            .text("うまっ！！", font: "HiraginoSans-W9", size: 0.24, color: RGBA(hex: "#FF3B30")) { $0.strokes = [TextStroke(.black, 0.24), TextStroke(.white, 0.13)]; $0.rotation = -5; anim(&$0, "zoomOut", 0.2, out: nil, loop: "shake") },
        ]),
        p("telopWhisper", "テロップ 心の声", "字幕・テロップ", 3, x: 0.5, y: 0.8, [
            .text("（ちょっと緊張してる）", font: "HiraMaruProN-W4", size: 0.066, color: RGBA(hex: "#EAF6FF")) { $0.strokes = [TextStroke(RGBA(hex: "#4A6FA5", alpha: 0.9), 0.16)]; anim(&$0, "blur", 0.5, loop: "float") },
        ]),
        p("bubble", "ふきだし", "字幕・テロップ", 2.5, x: 0.5, y: 0.3, [
            .text("おいしい！", font: "TsukuARdGothic-Bold", size: 0.082, color: ink) { $0.plate = .white; $0.platePadX = 0.6; $0.platePadY = 0.5; $0.plateRadius = 0.9; anim(&$0, "pop", 0.35, out: "zoomOut") },
        ]),
        p("karaoke", "1文字ずつ", "字幕・テロップ", 3, x: 0.5, y: 0.86, [
            .text("ひと文字ずつ出てくる", font: "HiraginoSans-W7", size: 0.062) { $0.strokes = [TextStroke(RGBA(0, 0, 0, 0.8), 0.1)]; anim(&$0, "typewriter", 1.2, out: nil) },
        ]),
        p("shortsBold", "ショート動画の字幕", "字幕・テロップ", 2, x: 0.5, y: 0.66, [
            .text("ここ、見て！", font: "HiraginoSans-W9", size: 0.105) { $0.strokes = [TextStroke(.black, 0.2)]; anim(&$0, "pop", 0.22, out: nil) },
        ]),
    ]

    // MARK: 数字とランキング

    static let numbers: [TitlePreset] = [
        p("rank", "ランキング", "数字・ランキング", 2.6, [
            .text("第3位", font: "HiraginoSans-W9", size: 0.24, dy: -0.05, color: RGBA(hex: "#FFF1C4")) { $0.color2 = RGBA(hex: "#E0A52F"); $0.strokes = [TextStroke(ink, 0.12)]; anim(&$0, "bounce", 0.7); soft(&$0) },
            .text("夏の海", font: "HiraginoSans-W7", size: 0.08, dy: 0.14) { anim(&$0, "charRise", 0.6, delay: 0.7); $0.tracking = 0.08; soft(&$0) },
        ]),
        p("rankSide", "順位 すみに", "数字・ランキング", 4, x: 0.07, y: 0.16, [
            .text("3", font: "Futura-Bold", size: 0.17, dx: 0.09, color: ink) { $0.plate = sun; $0.platePadX = 0.42; $0.platePadY = 0.02; anim(&$0, "pop", 0.4) },
            .text("思い出の場所", font: "HiraginoSans-W8", size: 0.065, dx: 0.25) { $0.align = .left; anim(&$0, "slideRight", 0.5, delay: 0.15); soft(&$0, 0.6) },
        ]),
        p("statCount", "数字で振り返る", "数字・ランキング", 3.5, [
            .text("撮った写真", font: "HiraginoSans-W6", size: 0.058, dy: -0.19) { $0.tracking = 0.12; anim(&$0, "fade", 0.5); soft(&$0) },
            .text("{n}", font: "DINCondensed-Bold", size: 0.4, dy: 0.02) { $0.countFrom = 0; $0.countTo = 3650; $0.countDuration = 1.8; anim(&$0, "fade", 0.2); soft(&$0, 0.35) },
            .text("枚", font: "HiraginoSans-W7", size: 0.07, dy: 0.24) { anim(&$0, "pop", 0.4, delay: 1.7); soft(&$0) },
        ]),
        p("countdown", "カウントダウン", "数字・ランキング", 1, [
            .shape(.ellipse, w: 0.62, h: 0.62, color: RGBA(1, 1, 1, 0.12)) { anim(&$0, "zoomOut", 0.3, out: nil) },
            .text("3", font: "Futura-Bold", size: 0.46) { anim(&$0, "zoomOut", 0.25, out: nil); soft(&$0, 0.3) },
        ]),
        p("filmLeader", "フィルムの数え", "数字・ランキング", 1, [
            .shape(.ellipse, w: 0.8, h: 0.8, color: RGBA(1, 1, 1, 0.9)) { $0.opacity = 0.14 },
            .shape(.line, w: 2.4, h: 0.004, color: RGBA(1, 1, 1, 0.5)),
            .shape(.rectangle, w: 0.004, h: 1.2, color: RGBA(1, 1, 1, 0.5)),
            .text("3", font: "HelveticaNeue-CondensedBlack", size: 0.5, color: RGBA(hex: "#F3EBD7")) { $0.animLoop = LayerAnimation("jitter", 1) },
        ]),
        p("score", "点数", "数字・ランキング", 3, x: 0.82, y: 0.24, [
            .shape(.ellipse, w: 0.32, h: 0.32, color: coral) { anim(&$0, "bounce", 0.6) },
            .text("{n}", font: "DINCondensed-Bold", size: 0.19, dy: -0.005) { $0.countFrom = 0; $0.countTo = 100; $0.countDuration = 1; anim(&$0, "fade", 0.2) },
            .text("点", font: "HiraginoSans-W7", size: 0.038, dy: 0.1) { anim(&$0, "fade", 0.3, delay: 0.3) },
        ]),
    ]

    // MARK: 手づくり

    static let handmade: [TitlePreset] = [
        p("diary", "日記", "手書き・かわいい", 3.5, [
            .text("きょうの記録", font: "Klee-Demibold", size: 0.12) { anim(&$0, "typewriter", 1.0); $0.tracking = 0.06; soft(&$0, 0.45) },
            .shape(.line, w: 0.7, h: 0.007, dy: 0.1, color: rose) { anim(&$0, "wipe", 0.6, delay: 0.8) },
        ]),
        p("marker", "マーカー", "手書き・かわいい", 3, [
            .shape(.rectangle, w: 0.86, h: 0.07, dy: 0.045, color: sun.with(alpha: 0.9)) { anim(&$0, "wipe", 0.5, delay: 0.3); $0.rotation = -1 },
            .text("おきにいりの日", font: "TsukuARdGothic-Bold", size: 0.115) { anim(&$0, "charRise", 0.6); soft(&$0, 0.4) },
        ]),
        p("chalk", "黒板", "手書き・かわいい", 3, [
            .text("Good Morning", font: "Chalkduster", size: 0.12, color: RGBA(hex: "#FFFDF2")) { anim(&$0, "wipe", 1.0, loop: "jitter"); soft(&$0, 0.3) },
        ]),
        p("cutout", "切り抜き文字", "手書き・かわいい", 3, [
            .text("おでかけ", font: "TsukuBRdGothic-Bold", size: 0.17, color: RGBA(hex: "#FF8A5B")) { $0.strokes = [TextStroke(.white, 0.26)]; soft(&$0, 0.35, 0.1); anim(&$0, "charPop", 0.7, loop: "swing") },
        ]),
        p("script", "筆記体", "手書き・かわいい", 3.5, [
            .text("Sweet days", font: "SnellRoundhand-Bold", size: 0.21) { anim(&$0, "wipe", 1.1); soft(&$0, 0.4) },
        ]),
        p("candy", "キャンディ", "手書き・かわいい", 3, [
            .text("HAPPY", font: "MarkerFelt-Wide", size: 0.26, color: RGBA(hex: "#FFB3D1")) { $0.color2 = RGBA(hex: "#8FD8FF"); $0.strokes = [TextStroke(.white, 0.14)]; soft(&$0, 0.3, 0.1); anim(&$0, "charDrop", 0.8, loop: "wave") },
        ]),
    ]

    // MARK: 締めくくり

    static let endings: [TitlePreset] = [
        p("thanks", "ありがとう", "エンディング", 4.5, [
            .text("ありがとう、2026年。", font: "HiraginoSans-W6", size: 0.092) { anim(&$0, "charFade", 1.2); $0.tracking = 0.12; soft(&$0) },
            .text("See you in 2027", font: "SnellRoundhand-Bold", size: 0.08, dy: 0.14, color: sun) { anim(&$0, "wipe", 1.0, delay: 1.0); soft(&$0) },
        ]),
        p("fin", "Fin.", "エンディング", 3.5, [
            .text("Fin.", font: "Didot-Italic", size: 0.16) { anim(&$0, "blur", 1.2, out: "blur"); $0.tracking = 0.08 },
        ]),
        p("nextYear", "来年もよろしく", "エンディング", 4, [
            .text("来年も\nよろしくね。", font: "YuMin-Demibold", size: 0.12) { $0.lineSpacing = 0.45; $0.tracking = 0.16; anim(&$0, "charFade", 1.4, out: "blur"); soft(&$0) },
        ]),
        p("credits", "エンドロール", "エンディング", 14, roll: true, [
            .text("2026年の思い出", font: "HiraginoSans-W7", size: 0.085),
            .text("撮影\nわたし\n\n出演\n家族\n友人\n\n場所\n春の川べり\n夏の海\n秋の山道\n冬の街\n\nスペシャルサンクス\n会ってくれた、すべての人", font: "HiraginoSans-W4", size: 0.05, dy: 0.7) { $0.lineSpacing = 0.62; $0.tracking = 0.08 },
            .text("おしまい", font: "HiraginoSans-W7", size: 0.07, dy: 1.45) { $0.tracking = 0.2 },
        ]),
    ]
}
