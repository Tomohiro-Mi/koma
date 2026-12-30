import Foundation

// MARK: - テンプレートの一覧

public struct ProjectTemplate: Identifiable, Sendable {
    public enum Structure: String, Sendable {
        case monthly, montage, slideshow, chapters, collage, ranking, oneSecond, numbers, countdown, credits
        public var label: String {
            switch self {
            case .monthly: "月ごとに区切る"
            case .montage: "ビートに合わせて次々と"
            case .slideshow: "ゆっくり見せる"
            case .chapters: "日ごとに区切る"
            case .collage: "並べて見せる"
            case .ranking: "順位をつける"
            case .oneSecond: "1枚1秒"
            case .numbers: "数字をはさむ"
            case .countdown: "10から0へ"
            case .credits: "流れる文字と写真"
            }
        }
    }

    public let id: String
    public let name: String
    public let summary: String
    public let category: String
    public let structure: Structure
    public let themeID: String
    public let aspect: AspectPreset
    public let musicID: String
    public let pace: TemplateOptions.Pace
    /// おすすめの長さ（秒）。0 なら素材の数で決める。
    public let seconds: Double
    public let title: String
    public let subtitle: String
    public let ending: String
    public var usesYear: Bool {
        category == "一年のまとめ" || structure == .monthly || [title, subtitle, ending].contains { $0.contains("{year}") || $0.contains("{next}") }
    }
}

public struct TemplateOptions: Sendable {
    public enum Pace: String, CaseIterable, Sendable {
        case slow, normal, fast
        public var label: String { switch self { case .slow: "ゆったり"; case .normal: "ふつう"; case .fast: "はやい" } }
        var photoSeconds: Double { switch self { case .slow: 3.8; case .normal: 2.3; case .fast: 1.05 } }
        var videoSeconds: Double { switch self { case .slow: 5.5; case .normal: 3.4; case .fast: 1.5 } }
    }
    public enum MusicChoice: Equatable, Sendable { case none, builtIn(String), file(MediaItem) }

    public var title: String
    public var subtitle: String
    public var ending: String
    public var year: Int
    public var themeID: String
    public var aspect: AspectPreset
    public var fps: FrameRate = 30
    public var pace: Pace
    /// 0 なら自動
    public var targetSeconds: Double
    public var music: MusicChoice
    public var showsDates = false
    /// 動画の元の音量（0 なら消す）
    public var originalVolume = 0.0
    public var picksBest = true
    public var usesSoundEffects = true
    public var seed: UInt64 = 1

    public static var currentYear: Int { Calendar(identifier: .gregorian).component(.year, from: Date()) }
    public init(template t: ProjectTemplate, year: Int = Self.currentYear) {
        self.year = year
        func y(_ s: String) -> String { s.replacingOccurrences(of: "{year}", with: String(year)).replacingOccurrences(of: "{next}", with: String(year + 1)) }
        title = y(t.title); subtitle = y(t.subtitle); ending = y(t.ending)
        themeID = t.themeID; aspect = t.aspect; pace = t.pace; targetSeconds = t.seconds
        music = .builtIn(t.musicID)
        showsDates = [.chapters, .oneSecond].contains(t.structure)
    }
}

public enum ProjectTemplates {
    private static func t(_ id: String, _ name: String, _ category: String, _ structure: ProjectTemplate.Structure, _ theme: String,
                          _ music: String, _ pace: TemplateOptions.Pace, _ seconds: Double, aspect: AspectPreset = .landscape,
                          title: String, subtitle: String = "", ending: String = "ありがとう、{year}年。", _ summary: String) -> ProjectTemplate {
        ProjectTemplate(id: id, name: name, summary: summary, category: category, structure: structure, themeID: theme, aspect: aspect,
                        musicID: music, pace: pace, seconds: seconds, title: title, subtitle: subtitle, ending: ending)
    }

    public static let all: [ProjectTemplate] = [
        // 日付や季節を前提としない制作
        t("profile", "紹介ムービー", "作品づくり", .slideshow, "clean", "acoustic", .normal, 45,
          title: "はじまりの場所", subtitle: "PROFILE", ending: "Thank you", "見せたい写真と映像を、落ち着いたテンポで紹介。"),
        t("launch", "製品トレーラー", "作品づくり", .montage, "cinema", "cinematic", .fast, 45,
          title: "新しいかたち", subtitle: "FIRST LOOK", ending: "Coming soon", "冒頭で細部を見せ、タイトルから全体へ。"),
        t("verticalPromo", "縦型プロモ", "作品づくり", .montage, "neon", "city", .fast, 30, aspect: .portrait,
          title: "NEW DROP", subtitle: "COLLECTION", ending: "Discover more", "縦画面で印象を残す短い告知。"),
        t("portfolio", "作品集", "作品づくり", .collage, "mono", "lofi", .normal, 60,
          title: "PORTFOLIO", subtitle: "SELECTED WORK", ending: "Contact", "余白とグリッドで作品を並べて見せる。"),
        t("explainer", "手順の解説", "作品づくり", .slideshow, "paper", "piano", .slow, 0,
          title: "つくりかた", subtitle: "HOW TO", ending: "完成", "一つずつ長めに見せて、解説を重ねやすく。"),
        t("stage", "ステージ映像", "作品づくり", .montage, "vhs", "funk", .normal, 60, aspect: .cinema,
          title: "ON STAGE", subtitle: "LIVE SESSION", ending: "Encore", "ワイド画面とリズムでつなぐライブの予告。"),

        // 一年のまとめ
        t("yearStandard", "12か月ふりかえり", "一年のまとめ", .monthly, "clean", "bright", .normal, 0,
          title: "この一年の、ぜんぶ。", subtitle: "1月から12月まで", "1月から12月まで、月の題字をはさんで順に見せる定番。迷ったらこれ。"),
        t("yearCinema", "一年の記録", "一年のまとめ", .monthly, "cinema", "cinematic", .slow, 0,
          title: "{year}年の記録", subtitle: "A YEAR IN MOTION", ending: "Fin.", "黒帯と深い色味で映画の予告編のように見せる。"),
        t("yearBeat", "ベストカット高速ビート", "一年のまとめ", .montage, "neon", "festival", .fast, 60,
          title: "good night, good year", ending: "{next}", "拍ごとに切り替わる60秒。枚数が多いほど映える。"),
        t("yearPaper", "手帳のふりかえり", "一年のまとめ", .monthly, "paper", "acoustic", .normal, 0,
          title: "{year}年のこと", ending: "来年も\nよろしくね。", "紙の上に写真を並べ、テープで月の名前を貼る。"),
        t("yearVideo", "平成ビデオの一年", "一年のまとめ", .monthly, "vhs", "city", .normal, 0,
          title: "REWIND {year}", ending: "つづく…", "ビデオデッキの表示と走査線で、昔のホームビデオ風に。"),
        t("yearNumbers", "数字で見る一年", "一年のまとめ", .numbers, "clean", "funk", .fast, 0,
          title: "数字で見る、わたしの一年", "撮った枚数や出かけた日数を素材の日付から数えて見せる。"),
        t("yearRanking", "今年のベスト10", "一年のまとめ", .ranking, "pop", "bright", .normal, 0,
          title: "今年のベスト10", subtitle: "第1位は、最後に。", ending: "HAPPY", "10位から順に発表する。順位の題名はあとから書き換えられる。"),
        t("yearSecond", "1枚1秒の一年", "一年のまとめ", .oneSecond, "clean", "bright", .fast, 0,
          title: "1日1秒", subtitle: "365日のかけら", "すべての素材を1秒ずつ、日付をつけて並べる。"),
        t("yearCountdown", "年越しカウントダウン", "一年のまとめ", .countdown, "neon", "festival", .normal, 0,
          title: "countdown to {next}", ending: "Happy New Year\n{next}", "思い出を10から0まで数え、花火と新年のあいさつで終わる。"),
        t("yearLetter", "縦書きの手紙", "一年のまとめ", .slideshow, "mincho", "piano", .slow, 0,
          title: "{year}年", subtitle: "ありがとうの一年", ending: "来年も\nよろしくね。", "余白とピアノで静かに振り返る。写真中心の年に。"),
        t("yearMono", "モノクロームの一年", "一年のまとめ", .monthly, "mono", "lofi", .normal, 0,
          title: "わたしの一年", ending: "また来年。", "色を抜いて、形と光だけで見せる。"),
        t("newYearGreeting", "新年のごあいさつ", "一年のまとめ", .slideshow, "wa", "wa", .normal, 40,
          title: "謹賀新年", subtitle: "旧年中はお世話になりました", ending: "本年も\nどうぞよろしく", "和の配色と琴の音で年賀状がわりの一本に。"),

        // 縦型
        t("shortBeat", "30秒まとめ", "縦型ショート", .montage, "clean", "festival", .fast, 30, aspect: .portrait,
          title: "{year}年、30秒で。", ending: "また来年！", "リールやショートにそのまま出せる30秒。"),
        t("shortMonths", "12か月 縦型", "縦型ショート", .monthly, "clean", "roadtrip", .fast, 58, aspect: .portrait,
          title: "この一年の、ぜんぶ。", "1分以内で12か月をめぐる縦型。"),
        t("shortCollage", "コラージュ 縦型", "縦型ショート", .collage, "pop", "funk", .normal, 30, aspect: .portrait,
          title: "思い出、ぎゅっ。", subtitle: "{year}", ending: "HAPPY", "複数枚を同時に見せる。写真が多いときに。"),
        t("shortFilm", "フィルム風 縦型", "縦型ショート", .slideshow, "film", "lofi", .normal, 30, aspect: .portrait,
          title: "{year}年、よく撮った。", ending: "Fin.", "日付の焼き込みと粒子で、使い捨てカメラの雰囲気に。"),

        // 旅行
        t("tripVlog", "旅の記録", "旅行", .chapters, "clean", "roadtrip", .normal, 0,
          title: "旅の記録", subtitle: "{year}", ending: "またどこかへ。", "撮影日で DAY 1、DAY 2 と自動で章に分ける。"),
        t("tripFilm", "フィルムの旅", "旅行", .chapters, "film", "roadtrip", .normal, 0,
          title: "{year}年の旅", ending: "Fin.", "光漏れと粒子をまとわせた旅の記録。"),
        t("tripCinema", "旅の予告編", "旅行", .montage, "cinema", "cinematic", .normal, 60,
          title: "まだ見ぬ場所へ", subtitle: "COMING SOON", ending: "Fin.", "壮大な曲に合わせた1分の予告編。"),

        // 思い出
        t("albumSlideshow", "フォトスライドショー", "思い出", .slideshow, "clean", "piano", .slow, 0,
          title: "思い出の写真", subtitle: "", ending: "ありがとう", "写真をゆっくり動かしながら見せる基本形。"),
        t("albumPaper", "写真アルバム", "思い出", .collage, "paper", "acoustic", .slow, 0,
          title: "アルバム", ending: "おしまい", "アルバムのページのように数枚ずつ並べる。"),
        t("family", "家族の一年", "思い出", .monthly, "kawaii", "snow", .normal, 0,
          title: "かぞくの一年", ending: "また来年ね", "パステルと丸い文字でやさしくまとめる。"),
        t("pet", "うちの子日記", "思い出", .slideshow, "kawaii", "lofi", .normal, 0,
          title: "うちの子日記", ending: "だいすき", "ペットや子どもの写真をかわいく。"),
        t("friends", "みんなとの一年", "思い出", .collage, "pop", "funk", .fast, 0,
          title: "みんなとの一年", subtitle: "{year}", ending: "HAPPY", "集合写真をにぎやかに並べる。"),
        t("thanks", "感謝の映像", "思い出", .slideshow, "elegant", "ballad", .slow, 0,
          title: "ありがとう", subtitle: "with love", ending: "Thank you", "結婚式や送別会、記念日に。"),
        t("endroll", "エンドロール", "思い出", .credits, "cinema", "ballad", .slow, 60,
          title: "{year}年の思い出", ending: "Fin.", "左に写真、右に流れる名前。協力してくれた人の名前を入れて。"),

        // テーマ別
        t("food", "おいしい記録", "テーマ別", .montage, "pop", "funk", .normal, 45,
          title: "おいしい一年", subtitle: "ごちそうさまでした", ending: "HAPPY", "食べものの写真を、おいしそうな色でテンポよく。"),
        t("sports", "ハイライト", "テーマ別", .montage, "mono", "festival", .fast, 45,
          title: "HIGHLIGHTS", ending: "NEXT SEASON", "試合や練習を速度の緩急で見せる。"),
        t("nightcity", "夜の散歩", "テーマ別", .slideshow, "neon", "city", .normal, 0,
          title: "midnight walk", ending: "good night", "夜景やライブを青と紫のにじむ色で。"),
        t("everyday", "なんでもない日", "テーマ別", .slideshow, "film", "lofi", .normal, 0,
          title: "なんでもない日のこと。", ending: "おやすみ。", "日常の短い動画をゆるくつなぐ。"),
    ]

    public static func template(_ id: String) -> ProjectTemplate? { all.first { $0.id == id } }
    public static var categories: [String] {
        all.reduce(into: []) { if !$0.contains($1.category) { $0.append($1.category) } }
    }
}
