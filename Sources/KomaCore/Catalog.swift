import Foundation

// MARK: - 一覧に出す部品の定義
//
// ここは名前と分類だけを持つ。描画は KomaRender が id を見て行う。

public struct CatalogEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let category: String
    /// 既定の長さ（秒）や強さなど、種類ごとの初期値
    public let value: Double
    public init(_ id: String, _ label: String, _ category: String, _ value: Double = 0.5) {
        self.id = id; self.label = label; self.category = category; self.value = value
    }
}

public enum Catalog {
    // MARK: 切り替え

    public static let transitions: [CatalogEntry] = [
        .init("dissolve", "ディゾルブ", "基本", 0.6),
        .init("dipBlack", "黒を挟む", "基本", 0.8),
        .init("dipWhite", "白を挟む", "基本", 0.8),
        .init("blurDissolve", "ぼかしディゾルブ", "基本", 0.7),
        .init("lumaFade", "明るさで溶ける", "基本", 0.8),
        .init("wipeLeft", "ワイプ 左へ", "ワイプ", 0.5),
        .init("wipeRight", "ワイプ 右へ", "ワイプ", 0.5),
        .init("wipeUp", "ワイプ 上へ", "ワイプ", 0.5),
        .init("wipeDown", "ワイプ 下へ", "ワイプ", 0.5),
        .init("wipeDiagonal", "斜めワイプ", "ワイプ", 0.6),
        .init("clock", "時計", "ワイプ", 0.7),
        .init("blinds", "ブラインド", "ワイプ", 0.6),
        .init("doors", "ドア", "ワイプ", 0.6),
        .init("stripes", "帯", "ワイプ", 0.7),
        .init("pushLeft", "押し出し 左へ", "スライド", 0.5),
        .init("pushRight", "押し出し 右へ", "スライド", 0.5),
        .init("pushUp", "押し出し 上へ", "スライド", 0.5),
        .init("pushDown", "押し出し 下へ", "スライド", 0.5),
        .init("coverLeft", "重ねる", "スライド", 0.5),
        .init("reveal", "めくる", "スライド", 0.6),
        .init("whipLeft", "ホイップ 左へ", "スライド", 0.4),
        .init("whipUp", "ホイップ 上へ", "スライド", 0.4),
        .init("zoomIn", "ズームイン", "ズーム", 0.5),
        .init("zoomOut", "ズームアウト", "ズーム", 0.5),
        .init("zoomBlur", "ズームブラー", "ズーム", 0.5),
        .init("spin", "回転", "ズーム", 0.5),
        .init("spinZoom", "回転ズーム", "ズーム", 0.5),
        .init("bounceIn", "弾んで登場", "ズーム", 0.6),
        .init("circleOpen", "円が開く", "形", 0.6),
        .init("circleClose", "円が閉じる", "形", 0.6),
        .init("heart", "ハート", "形", 0.7),
        .init("star", "星", "形", 0.7),
        .init("diamond", "ひし形", "形", 0.6),
        .init("hexagon", "六角形", "形", 0.8),
        .init("checker", "市松", "形", 0.7),
        .init("mosaic", "モザイク", "形", 0.6),
        .init("flash", "フラッシュ", "光", 0.35),
        .init("filmBurn", "フィルム焼け", "光", 0.8),
        .init("lightSweep", "光の帯", "光", 0.7),
        .init("exposure", "白飛び", "光", 0.6),
        .init("glitch", "グリッチ", "デジタル", 0.4),
        .init("rgbSplit", "色ずれ", "デジタル", 0.4),
        .init("noise", "ノイズで溶ける", "デジタル", 0.7),
        .init("scanline", "走査線", "デジタル", 0.5),
        .init("ripple", "水面", "変形", 0.8),
        .init("swirl", "うずまき", "変形", 0.7),
        .init("cube", "立方体", "変形", 0.7),
        .init("flip", "裏返し", "変形", 0.7),
        .init("film", "フィルム送り", "変形", 0.45),
        .init("ink", "インク", "変形", 0.9),
    ]

    // MARK: エフェクト

    public static let effects: [CatalogEntry] = [
        .init("blur", "ぼかし", "基本", 0.3),
        .init("radialBlur", "放射ブラー", "基本", 0.4),
        .init("tiltShift", "ミニチュア", "基本", 0.6),
        .init("glow", "グロー", "基本", 0.5),
        .init("softFocus", "ソフトフォーカス", "基本", 0.5),
        .init("mirror", "左右ミラー", "変形", 1),
        .init("kaleido", "万華鏡", "変形", 0.5),
        .init("fisheye", "魚眼", "変形", 0.5),
        .init("wave", "ゆらぎ", "変形", 0.4),
        .init("tile", "分身", "変形", 0.4),
        .init("shake", "手ぶれ", "動き", 0.4),
        .init("pulse", "ビートズーム", "動き", 0.5),
        .init("flashBeat", "ビートフラッシュ", "動き", 0.5),
        .init("strobe", "ストロボ", "動き", 0.5),
        .init("swing", "ゆれる", "動き", 0.4),
        .init("glitch", "グリッチ", "デジタル", 0.5),
        .init("rgbShift", "色ずれ", "デジタル", 0.4),
        .init("vhs", "VHS", "デジタル", 0.6),
        .init("scanlines", "走査線", "デジタル", 0.5),
        .init("mosaic", "モザイク", "デジタル", 0.4),
        .init("oldFilm", "古いフィルム", "フィルム", 0.6),
        .init("super8", "8ミリ", "フィルム", 0.6),
        .init("lightLeak", "光漏れ", "フィルム", 0.5),
        .init("duotone", "2色刷り", "アート", 1),
        .init("halftone", "網点", "アート", 0.5),
        .init("posterize", "ポスター", "アート", 0.5),
        .init("edgeNeon", "ネオン線", "アート", 0.7),
        .init("sketch", "鉛筆画", "アート", 1),
        .init("thermal", "サーモ", "アート", 1),
        .init("invert", "反転", "アート", 1),
    ]

    // MARK: 飾り（重ねる）

    public static let overlays: [CatalogEntry] = [
        .init("letterbox", "シネマ帯", "枠", 0.5),
        .init("whiteFrame", "白フチ", "枠", 0.4),
        .init("roundFrame", "角丸フチ", "枠", 0.4),
        .init("instant", "インスタント写真", "枠", 0.5),
        .init("filmStrip", "フィルムの穴", "枠", 0.5),
        .init("viewfinder", "ファインダー", "枠", 0.8),
        .init("vhsHud", "ビデオデッキ", "枠", 0.8),
        .init("lightLeak", "光漏れ", "光", 0.6),
        .init("bokeh", "玉ボケ", "光", 0.6),
        .init("sparkle", "きらめき", "光", 0.6),
        .init("sunRays", "木漏れ日", "光", 0.5),
        .init("fireworks", "花火", "光", 0.8),
        .init("confetti", "紙吹雪", "舞うもの", 0.6),
        .init("sakura", "桜", "舞うもの", 0.5),
        .init("snow", "雪", "舞うもの", 0.6),
        .init("rain", "雨", "舞うもの", 0.5),
        .init("leaves", "紅葉", "舞うもの", 0.5),
        .init("hearts", "ハート", "舞うもの", 0.5),
        .init("grain", "フィルム粒子", "質感", 0.5),
        .init("dust", "ほこりと傷", "質感", 0.6),
        .init("paper", "紙の質感", "質感", 0.5),
        .init("vignette", "周辺減光", "質感", 0.6),
        .init("dateStamp", "日付の焼き込み", "情報", 1),
        .init("progress", "再生バー", "情報", 1),
        .init("timecode", "タイムコード", "情報", 1),
    ]

    // MARK: レイヤーの動き

    public static let animIn: [CatalogEntry] = [
        .init("fade", "フェード", "登場"), .init("slideUp", "下から", "登場"), .init("slideDown", "上から", "登場"),
        .init("slideLeft", "右から", "登場"), .init("slideRight", "左から", "登場"), .init("zoomIn", "拡大して", "登場"),
        .init("zoomOut", "縮小して", "登場"), .init("pop", "ぽんっと", "登場"), .init("bounce", "弾んで", "登場", 0.8),
        .init("spin", "回って", "登場"), .init("blur", "ぼけから", "登場"), .init("wipe", "左から現れる", "登場"),
        .init("rise", "せり上がる", "登場"), .init("swing", "振れて", "登場", 0.8), .init("flicker", "点滅して", "登場"),
    ]

    public static let textAnim: [CatalogEntry] = animIn + [
        .init("typewriter", "タイプライター", "1文字ずつ", 1.0), .init("charFade", "順にフェード", "1文字ずつ", 0.9),
        .init("charRise", "順に浮かぶ", "1文字ずつ", 0.9), .init("charDrop", "順に落ちる", "1文字ずつ", 0.9),
        .init("charPop", "順にぽんっ", "1文字ずつ", 0.9), .init("charSpin", "順に回る", "1文字ずつ", 1.0),
        .init("charScatter", "散らばりから集まる", "1文字ずつ", 1.1), .init("charMask", "順にせり上がる", "1文字ずつ", 0.9),
        .init("tracking", "字間が縮まる", "1文字ずつ", 1.0),
    ]

    public static let animLoop: [CatalogEntry] = [
        .init("float", "ふわふわ", "繰り返し"), .init("pulse", "どくどく", "繰り返し"), .init("shake", "ぶるぶる", "繰り返し"),
        .init("swing", "ゆらゆら", "繰り返し"), .init("jitter", "手描き風", "繰り返し"), .init("neon", "ネオン", "繰り返し"),
        .init("wave", "波打つ（文字）", "繰り返し"),
    ]

    public static func transition(_ id: String) -> CatalogEntry? { transitions.first { $0.id == id } }
    public static func effect(_ id: String) -> CatalogEntry? { effects.first { $0.id == id } }
    public static func overlay(_ id: String) -> CatalogEntry? { overlays.first { $0.id == id } }

    public static func grouped(_ entries: [CatalogEntry]) -> [(category: String, entries: [CatalogEntry])] {
        var order: [String] = []
        var map: [String: [CatalogEntry]] = [:]
        for e in entries {
            if map[e.category] == nil { order.append(e.category) }
            map[e.category, default: []].append(e)
        }
        return order.map { ($0, map[$0]!) }
    }
}

// MARK: - フィルター

public struct FilterPreset: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let category: String
    public let color: ColorAdjust
}

public enum Filters {
    private static func f(_ id: String, _ label: String, _ category: String, _ c: (inout ColorAdjust) -> Void) -> FilterPreset {
        FilterPreset(id: id, label: label, category: category, color: .make(c))
    }

    public static let all: [FilterPreset] = [
        f("clean", "クリア", "自然") { $0.contrast = 0.12; $0.vibrance = 0.25; $0.shadows = 0.12; $0.sharpen = 0.2 },
        f("bright", "あかるく", "自然") { $0.exposure = 0.18; $0.shadows = 0.25; $0.highlights = -0.15; $0.vibrance = 0.15 },
        f("skin", "やわらか肌", "自然") { $0.exposure = 0.1; $0.contrast = -0.06; $0.temperature = 0.08; $0.bloom = 0.18; $0.highlights = -0.1 },
        f("vivid", "あざやか", "自然") { $0.contrast = 0.18; $0.saturation = 0.28; $0.vibrance = 0.2 },
        f("food", "おいしそう", "自然") { $0.temperature = 0.16; $0.saturation = 0.2; $0.contrast = 0.1; $0.exposure = 0.08; $0.sharpen = 0.2 },
        f("sky", "青空", "自然") { $0.temperature = -0.1; $0.vibrance = 0.4; $0.contrast = 0.12; $0.highlights = -0.25; $0.gainB = 0.05 },

        f("teal", "ティール＆オレンジ", "シネマ") {
            $0.contrast = 0.16; $0.liftR = -0.05; $0.liftB = 0.06; $0.liftG = 0.012; $0.gainR = 0.08; $0.gainB = -0.08; $0.saturation = 0.06; $0.vignette = 0.2
        },
        f("blockbuster", "大作映画", "シネマ") {
            $0.contrast = 0.26; $0.saturation = -0.12; $0.liftB = 0.05; $0.liftR = -0.03; $0.gainR = 0.05; $0.vignette = 0.32; $0.highlights = -0.15
        },
        f("moody", "ムーディー", "シネマ") { $0.exposure = -0.12; $0.contrast = 0.2; $0.saturation = -0.22; $0.fade = 0.12; $0.vignette = 0.4; $0.liftB = 0.03 },
        f("night", "夜の街", "シネマ") { $0.temperature = -0.2; $0.tint = 0.1; $0.contrast = 0.2; $0.liftB = 0.07; $0.gainR = 0.06; $0.bloom = 0.25; $0.vignette = 0.25 },
        f("silver", "銀残し", "シネマ") { $0.saturation = -0.55; $0.contrast = 0.35; $0.sharpen = 0.25; $0.grain = 0.18 },
        f("gold", "黄金の時間", "シネマ") { $0.temperature = 0.32; $0.gainR = 0.08; $0.gainB = -0.1; $0.bloom = 0.25; $0.contrast = 0.06; $0.shadows = 0.1 },

        f("portra", "ポートラ風", "フィルム調") {
            $0.fade = 0.12; $0.temperature = 0.1; $0.saturation = -0.06; $0.contrast = 0.02; $0.gainR = 0.03; $0.liftG = 0.015; $0.grain = 0.16; $0.highlights = -0.12
        },
        f("superia", "スーペリア風", "フィルム調") {
            $0.fade = 0.1; $0.liftG = 0.035; $0.gainR = 0.02; $0.gainB = 0.02; $0.contrast = 0.12; $0.saturation = 0.08; $0.grain = 0.22
        },
        f("utsurun", "使い捨てカメラ", "フィルム調") {
            $0.exposure = 0.08; $0.contrast = 0.24; $0.fade = 0.1; $0.temperature = 0.08; $0.liftG = 0.03; $0.vignette = 0.45; $0.grain = 0.35; $0.saturation = 0.1
        },
        f("chrome", "クラシッククローム", "フィルム調") { $0.saturation = -0.24; $0.contrast = 0.16; $0.liftB = 0.02; $0.gainG = -0.01; $0.shadows = -0.08; $0.grain = 0.12 },
        f("matte", "マット", "フィルム調") { $0.fade = 0.26; $0.contrast = -0.05; $0.saturation = -0.12; $0.grain = 0.1 },
        f("cine800", "タングステン 800", "フィルム調") { $0.temperature = -0.16; $0.bloom = 0.38; $0.gainR = 0.07; $0.fade = 0.08; $0.grain = 0.24; $0.contrast = 0.1 },

        f("spring", "春 さくら", "季節") { $0.exposure = 0.12; $0.tint = 0.12; $0.fade = 0.08; $0.contrast = -0.08; $0.bloom = 0.18; $0.vibrance = 0.12 },
        f("summer", "夏 ソーダ", "季節") { $0.exposure = 0.08; $0.temperature = -0.08; $0.vibrance = 0.42; $0.contrast = 0.14; $0.gainB = 0.04; $0.liftG = 0.01 },
        f("autumn", "秋 こもれび", "季節") { $0.temperature = 0.24; $0.saturation = 0.08; $0.contrast = 0.1; $0.fade = 0.07; $0.gainG = -0.01; $0.vignette = 0.18 },
        f("winter", "冬 しんしん", "季節") { $0.temperature = -0.22; $0.saturation = -0.2; $0.exposure = 0.08; $0.fade = 0.08; $0.contrast = 0.04 },

        f("retro70", "70年代", "レトロ") { $0.temperature = 0.28; $0.fade = 0.2; $0.saturation = -0.1; $0.gainB = -0.12; $0.vignette = 0.3; $0.grain = 0.25 },
        f("retro90", "90年代ビデオ", "レトロ") { $0.saturation = 0.18; $0.contrast = -0.06; $0.fade = 0.14; $0.liftB = 0.05; $0.gainG = 0.02; $0.sharpen = 0.4; $0.grain = 0.2 },
        f("y2k", "平成デジカメ", "レトロ") { $0.exposure = 0.14; $0.contrast = 0.2; $0.temperature = -0.06; $0.saturation = 0.14; $0.sharpen = 0.5; $0.highlights = 0.18 },
        f("sepia", "セピア", "レトロ") { $0.saturation = -1; $0.liftR = 0.04; $0.gammaR = 0.12; $0.gammaB = -0.14; $0.gainB = -0.12; $0.fade = 0.1; $0.vignette = 0.3; $0.grain = 0.15 },

        f("mono", "モノクロ", "モノクロ") { $0.saturation = -1; $0.contrast = 0.12 },
        f("noir", "ノワール", "モノクロ") { $0.saturation = -1; $0.contrast = 0.45; $0.vignette = 0.45; $0.grain = 0.25 },
        f("softMono", "淡いモノクロ", "モノクロ") { $0.saturation = -1; $0.fade = 0.22; $0.contrast = -0.05; $0.bloom = 0.2; $0.grain = 0.12 },
        f("blueMono", "青いモノクロ", "モノクロ") { $0.saturation = -1; $0.liftB = 0.08; $0.gammaB = 0.08; $0.contrast = 0.15 },
    ]

    public static func preset(_ id: String?) -> FilterPreset? { id.flatMap { id in all.first { $0.id == id } } }
}
