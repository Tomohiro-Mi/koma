import CoreGraphics
import Foundation

// MARK: - プロジェクト

public struct ProjectSettings: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var fps: FrameRate
    public var background: BackgroundSpec
    public var timecodeOffset:Int?

    public init(width: Int = 1920, height: Int = 1080, fps: FrameRate = 30, background: BackgroundSpec = .init(.solid, .black)) {
        self.width = width; self.height = height; self.fps = fps; self.background = background
    }
    public var size: CGSize { CGSize(width: width, height: height) }
    public var aspect: Double { Double(width) / Double(max(1, height)) }
    public var isVertical: Bool { height > width }
}

public enum AspectPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case landscape, portrait, square, feed, cinema, classic
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .landscape: "横長 16:9"
        case .portrait: "縦長 9:16"
        case .square: "正方形 1:1"
        case .feed: "フィード 4:5"
        case .cinema: "シネマ 21:9"
        case .classic: "クラシック 4:3"
        }
    }
    public var use: String {
        switch self {
        case .landscape: "YouTube・テレビ"
        case .portrait: "リール・ショート・TikTok"
        case .square: "Instagram 投稿"
        case .feed: "Instagram 縦投稿"
        case .cinema: "映画風"
        case .classic: "昔のテレビ風"
        }
    }
    public var size: (Int, Int) {
        switch self {
        case .landscape: (1920, 1080)
        case .portrait: (1080, 1920)
        case .square: (1080, 1080)
        case .feed: (1080, 1350)
        case .cinema: (2520, 1080)
        case .classic: (1440, 1080)
        }
    }
    public static func matching(_ s: ProjectSettings) -> AspectPreset? {
        allCases.first { abs(Double($0.size.0) / Double($0.size.1) - s.aspect) < 0.01 }
    }
}

public struct Marker: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case note, beat, chapter }
    public var id = UUID()
    public var frame: Int
    public var kind: Kind
    public var name: String
    public init(frame: Int, kind: Kind = .note, name: String = "") {
        self.frame = frame; self.kind = kind; self.name = name
    }
}

public struct Project: Codable, Equatable, Identifiable, Sendable {
    public static let currentFormat = 3
    public var formatVersion = Project.currentFormat
    public var id = UUID()
    public var name: String
    public var createdAt = Date()
    public var settings: ProjectSettings
    public var media: [MediaItem] = []
    public var smartBins: [MediaQuery]?
    public var previewOptions: ProxyOptions?
    /// 下のレイヤーから順に並ぶ映像トラックと、続く音声トラック
    public var tracks: [Track] = []
    public var markers: [Marker] = []
    /// メイントラックの隙間を自動で詰める
    public var isMagnetic = true
    public var masterVolume = 1.0
    public var mixer: MixerSettings?
    /// 編集中のタイムラインは従来の tracks。ほかの章も素材一覧・画面サイズ・fps を共有する。
    public var sequenceBank: [FilmSequence]?
    public var sequenceKey: UUID?
    public var sequenceName: String?
    public var review: ReviewLog?
    /// 素材ごとコピーした作品では、隣の Media と LUT をフォルダーごと移動できる。
    public var usesRelativePaths: Bool?
    /// 台本と、台詞ごとのテイク
    public var screenplay: Screenplay?
    /// アフレコの一覧
    public var voiceCues: [VoiceCue]?
    /// 立体音響（Atmos 用）の配置
    public var spatial: SpatialMix?
    /// 撮影素材から出力までを ACES でそろえる設定
    public var colorFlow: ColorFlow?

    public init(name: String, settings: ProjectSettings = .init()) {
        self.name = name
        self.settings = settings
        tracks = [
            Track(kind: .video, name: "メイン"),
            Track(kind: .video, name: "映像 2"),
            Track(kind: .audio, name: "音声 1"),
            Track(kind: .audio, name: "音声 2"),
        ]
    }

    public var fps: FrameRate { settings.fps }
    public func seconds(_ frame: Int) -> Double { Double(frame) / Double(settings.fps) }
    public func frames(_ seconds: Double) -> Int { Int((seconds * Double(settings.fps)).rounded()) }

    public var duration: Int {
        // 再生のたびに、サイズの大きい Clip の配列を作り直さない。
        var end = 0
        for track in tracks { for i in track.clips.indices { end = max(end, track.clips[i].end) } }
        return end
    }
    public var videoTracks: [Track] { tracks.filter { $0.kind == .video } }
    public var audioTracks: [Track] { tracks.filter { $0.kind == .audio } }
    public var mainTrack: Track? { tracks.first { $0.kind == .video } }

    public func media(_ id: UUID) -> MediaItem? { media.first { $0.id == id } }
    public func mediaItem(for clip: Clip) -> MediaItem? {
        if case .media(let id) = clip.content { return media(id) }
        return nil
    }
}

// MARK: - 素材

public enum MediaKind: String, Codable, Sendable { case video, photo, audio }

public struct BeatMap: Codable, Equatable, Sendable {
    public var bpm: Double
    /// 秒
    public var beats: [Double]
    /// 小節の頭にあたる beats の添字のずれ（0…3）
    public var downbeatOffset: Int
    public init(bpm: Double, beats: [Double], downbeatOffset: Int = 0) {
        self.bpm = bpm; self.beats = beats; self.downbeatOffset = downbeatOffset
    }
    public static func regular(bpm: Double, duration: Double, offset: Double = 0) -> BeatMap {
        let step = 60 / bpm
        return BeatMap(bpm: bpm, beats: Array(stride(from: offset, through: duration, by: step)))
    }
}

public struct MediaItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id = UUID()
    public var kind: MediaKind
    public var path: String
    public var name: String
    public var duration: Double
    public var width: Int
    public var height: Int
    public var fps: Double
    public var hasAudio: Bool
    public var createdAt: Date?
    public var isFavorite = false
    /// 素材棚の分類。ファイルの場所は変えない。
    public var bin: String?
    public var log: MediaLog?
    public var fingerprint: MediaFingerprint?
    public var attachedProxy: String?
    /// 動画フレームの向き（EXIF の値。1 が正立）
    public var orientation = 1
    /// 画素の横の伸び（アナモルフィック）。2 なら横を 2 倍に広げて映す。nil は正方形の画素。
    public var squeeze: Double?
    /// 解析結果（未解析なら nil）
    public var focusX: Double?
    public var focusY: Double?
    public var score: Double?
    public var isUtility: Bool?
    /// 動画の見どころ（秒）
    public var highlight: Double?
    public var beatMap: BeatMap?
    /// 下見で選んだ、使う範囲（秒）
    public var useFrom: Double?
    public var useTo: Double?
    /// 似た写真の組。同じ番号のものが1組で、isStackTop のものが代表。
    public var stackID: UUID?
    public var isStackTop: Bool?
    /// 組から外したもの。調べ直しても組に戻さない。
    public var isLoose: Bool?

    /// 組の中で代表に選ばれなかったもの
    public var isStacked: Bool { stackID != nil && isStackTop != true }
    /// 使う範囲。選んでいなければ全体。
    public var useRange: ClosedRange<Double> {
        let a = (useFrom ?? 0).clamped(to: 0...max(0, duration)), b = (useTo ?? duration).clamped(to: 0...max(0, duration))
        return b > a ? a...b : 0...max(0, duration)
    }
    public var hasUseRange: Bool { useFrom != nil || useTo != nil }

    public init(kind: MediaKind, path: String, name: String, duration: Double = 0, width: Int = 0, height: Int = 0,
                fps: Double = 0, hasAudio: Bool = false, createdAt: Date? = nil) {
        self.kind = kind; self.path = path; self.name = name; self.duration = duration
        self.width = width; self.height = height; self.fps = fps; self.hasAudio = hasAudio; self.createdAt = createdAt
    }

    public var url: URL { URL(fileURLWithPath: path) }
    public static let squeezes: [Double] = [1.25, 1.3, 1.33, 1.5, 1.6, 1.65, 1.8, 2]
    /// 記録された画素数のままの比率
    public var storedAspect: Double { height > 0 ? Double(width) / Double(height) : 1 }
    /// 画面に映すときの比率
    public var aspect: Double { storedAspect * stretch.width / stretch.height }
    /// 正方形の画素で数えた大きさ。縦向きに回した素材は、もとの横方向（いまの縦）へ伸ばす。
    public var displaySize: CGSize { CGSize(width: Double(width) * stretch.width, height: Double(height) * stretch.height) }
    private var stretch: CGSize {
        guard let squeeze, squeeze.isFinite, (0.25...4).contains(squeeze) else { return CGSize(width: 1, height: 1) }
        return orientation >= 5 ? CGSize(width: 1, height: squeeze) : CGSize(width: squeeze, height: 1)
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - トラックとクリップ

public enum TrackKind: String, Codable, Sendable { case video, audio }

public struct Track: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var kind: TrackKind
    public var name: String
    public var clips: [Clip] = []
    public var isMuted = false
    public var isHidden = false
    public var isLocked = false
    public var captionLanguage: String?
    public var syncMode:TrackSync?
    /// 描画用に展開したタイムラインだけで使う。一時的な子の所属先。
    public var renderParent: UUID?
    public var volume = 1.0
    public init(kind: TrackKind, name: String, clips: [Clip] = []) {
        self.kind = kind; self.name = name; self.clips = clips
    }
    public func clip(at frame: Int) -> Clip? { clips.first { $0.start <= frame && frame < $0.end } }
    public func isFree(_ range: Range<Int>, ignoring: Set<UUID> = []) -> Bool {
        !clips.contains { !ignoring.contains($0.id) && $0.start < range.upperBound && range.lowerBound < $0.end }
    }
}

public enum ClipContent: Codable, Equatable, Sendable {
    case media(UUID)
    case sequence(UUID)
    /// テンプレートの空き枠。素材を重ねると置き換わる。
    case placeholder(String)
    case title(TitleSpec)
    case background(BackgroundSpec)
    case overlay(OverlaySpec)
    case graphic(GraphicSpec)
    case scene(Scene3D)
    /// 下のレイヤーすべてに色とエフェクトをかける
    case adjustment
}

public enum FitMode: String, Codable, CaseIterable, Sendable {
    case fill, fit, blurFill
    public var label: String {
        switch self {
        case .fill: "画面いっぱい"
        case .fit: "全体を表示"
        case .blurFill: "余白をぼかす"
        }
    }
}

public enum BlendMode: String, Codable, CaseIterable, Sendable {
    case normal, screen, add, multiply, overlay, softLight, hardLight, darken, lighten, difference, colorDodge, luminosity
    public var label: String {
        switch self {
        case .normal: "通常"
        case .screen: "スクリーン"
        case .add: "加算"
        case .multiply: "乗算"
        case .overlay: "オーバーレイ"
        case .softLight: "ソフトライト"
        case .hardLight: "ハードライト"
        case .darken: "比較（暗）"
        case .lighten: "比較（明）"
        case .difference: "差の絶対値"
        case .colorDodge: "覆い焼き"
        case .luminosity: "輝度"
        }
    }
}

public enum MotionPreset: String, Codable, CaseIterable, Sendable {
    case none, zoomIn, zoomOut, panLeft, panRight, panUp, panDown, diagonal, drift, breathe
    public var label: String {
        switch self {
        case .none: "動きなし"
        case .zoomIn: "ゆっくり寄る"
        case .zoomOut: "ゆっくり引く"
        case .panLeft: "左へ流す"
        case .panRight: "右へ流す"
        case .panUp: "上へ流す"
        case .panDown: "下へ流す"
        case .diagonal: "斜めに寄る"
        case .drift: "手持ち風"
        case .breathe: "呼吸"
        }
    }
}

public enum SpeedCurve: String, Codable, CaseIterable, Sendable {
    case constant, rampUp, rampDown, hero, bullet, montage, jump
    public var label: String {
        switch self {
        case .constant: "一定"
        case .rampUp: "だんだん速く"
        case .rampDown: "だんだん遅く"
        case .hero: "ヒーロー（中央スロー）"
        case .bullet: "バレット（急減速）"
        case .montage: "モンタージュ"
        case .jump: "ジャンプ"
        }
    }

    private func raw(_ u: Double) -> Double {
        func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
            let t = ((x - a) / (b - a)).clamped(to: 0...1)
            return t * t * (3 - 2 * t)
        }
        switch self {
        case .constant: return 1
        case .rampUp: return 0.4 + 2.2 * smooth(0.1, 0.9, u)
        case .rampDown: return 2.6 - 2.2 * smooth(0.1, 0.9, u)
        case .hero: return 2.6 - 2.2 * smooth(0.15, 0.4, u) + 2.2 * smooth(0.65, 0.9, u)
        case .bullet: return 4 - 3.75 * smooth(0.2, 0.3, u) + 3.75 * smooth(0.75, 0.85, u)
        case .montage: return 1 + 1.8 * abs(sin(u * .pi * 3)) - 0.5
        case .jump: return u < 0.33 ? 0.6 : (u < 0.5 ? 5 : 0.8)
        }
    }

    /// 出力位置 u（0…1）までに進む素材の割合（0…1）。平均が 1 になるよう正規化する。
    public func progress(_ u: Double) -> Double {
        if self == .constant { return u.clamped(to: 0...1) }
        let table = SpeedCurve.tables[self]!
        let x = u.clamped(to: 0...1) * Double(table.count - 1)
        let i = min(Int(x), table.count - 2)
        return table[i] + (table[i + 1] - table[i]) * (x - Double(i))
    }

    private static let tables: [SpeedCurve: [Double]] = {
        var out: [SpeedCurve: [Double]] = [:]
        for curve in allCases {
            let n = 256
            var acc = [0.0]
            for i in 0..<n { acc.append(acc[i] + curve.raw((Double(i) + 0.5) / Double(n))) }
            out[curve] = acc.map { $0 / acc[n] }
        }
        return out
    }()
}

public struct TransitionSpec: Codable, Equatable, Hashable, Sendable {
    public var type: String
    /// フレーム数
    public var duration: Int
    public init(type: String, duration: Int) { self.type = type; self.duration = duration }
}

public struct LayerAnimation: Codable, Equatable, Hashable, Sendable {
    public var type: String
    /// 秒
    public var duration: Double
    public init(_ type: String, _ duration: Double = 0.5) { self.type = type; self.duration = duration }
}

public struct EffectInstance: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var type: String
    public var amount: Double
    public var speed: Double
    public var isEnabled = true
    /// 強さの時間変化（クリップ先頭からのフレーム数）。無ければ amount のまま変わらない。
    public var keyframes: [Keyframe]?
    public init(type: String, amount: Double = 0.5, speed: Double = 0.5) {
        self.type = type; self.amount = amount; self.speed = speed
    }

    public var isAnimated: Bool { !(keyframes ?? []).isEmpty }
    /// いちばん強いところの値
    public var peak: Double { keyframes?.map(\.value).max() ?? amount }
    public func amount(atLocal frame: Double) -> Double { keyframes.flatMap { KeyframeMath.value($0, at: frame) } ?? amount }

    public mutating func setKeyframe(at local: Int, value: Double, easing: Easing = .easeInOut) {
        var keys = keyframes ?? []
        if let i = keys.firstIndex(where: { $0.time == local }) { keys[i].value = value } else {
            keys.append(Keyframe(time: local, value: value, easing: easing)); keys.sort { $0.time < $1.time }
        }
        keyframes = keys
    }
    /// 最後の1つを消したときは、その値のまま変わらない形に戻す
    public mutating func removeKeyframe(at local: Int) {
        guard let k = keyframes?.first(where: { $0.time == local }) else { return }
        keyframes?.removeAll { $0.time == local }
        if keyframes?.isEmpty == true { amount = k.value; keyframes = nil }
    }

    /// 変わり方のひな形を当てる。at は「一瞬だけ」の中心。
    public mutating func shape(_ s: EffectShape, duration: Int, fps: FrameRate, at local: Int) {
        let top = peak > 0.01 ? peak : 0.5, last = max(1, duration - 1)
        func key(_ t: Int, _ v: Double, _ e: Easing) -> Keyframe { Keyframe(time: t, value: v, easing: e) }
        amount = top
        let part = max(1, min(fps.base, last / 2))
        switch s {
        case .steady: keyframes = nil
        case .grow: keyframes = [key(0, 0, .linear), key(last, top, .linear)]
        case .shrink: keyframes = [key(0, top, .linear), key(last, 0, .linear)]
        case .opening: keyframes = [key(0, top, .linear), key(part, 0, .easeInOut)]
        case .closing: keyframes = [key(last - part, 0, .linear), key(last, top, .easeInOut)]
        case .moment:
            let c = local.clamped(to: 0...last), before = max(1, fps / 8), after = max(2, fps / 2)
            keyframes = (c > 0 ? [key(max(0, c - before), 0, .linear)] : []) + [key(c, top, .easeOut)] + (c < last ? [key(min(last, c + after), 0, .easeOut)] : [])
        }
    }
}

public enum EffectShape: String, CaseIterable, Sendable {
    case steady, grow, shrink, opening, closing, moment
    public var label: String {
        switch self {
        case .steady: "ずっと同じ"
        case .grow: "だんだん強く"
        case .shrink: "だんだん弱く"
        case .opening: "最初だけ"
        case .closing: "最後だけ"
        case .moment: "いまの位置で一瞬"
        }
    }
}

public struct ColorAdjust: Codable, Equatable, Hashable, Sendable {
    // いずれも 0 が無補正、おおむね -1…1
    public var exposure = 0.0
    public var contrast = 0.0
    public var saturation = 0.0
    public var vibrance = 0.0
    public var temperature = 0.0
    public var tint = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var fade = 0.0
    public var hue = 0.0
    public var sharpen = 0.0
    public var vignette = 0.0
    public var grain = 0.0
    public var bloom = 0.0
    /// 影・中間・光の色（RGB の加減、-1…1）
    public var liftR = 0.0, liftG = 0.0, liftB = 0.0
    public var gammaR = 0.0, gammaG = 0.0, gammaB = 0.0
    public var gainR = 0.0, gainG = 0.0, gainB = 0.0
    public var curves = ToneCurves()
    public var bands = ColorBands()

    public init() {}
    public static let identity = ColorAdjust()
    public var isIdentity: Bool { self == .identity }

    public static func make(_ configure: (inout ColorAdjust) -> Void) -> ColorAdjust {
        var c = ColorAdjust(); configure(&c); return c
    }

    static let fields: [WritableKeyPath<ColorAdjust, Double>] = [
        \.exposure, \.contrast, \.saturation, \.vibrance, \.temperature, \.tint, \.highlights, \.shadows, \.fade, \.hue,
        \.sharpen, \.vignette, \.grain, \.bloom, \.liftR, \.liftG, \.liftB, \.gammaR, \.gammaG, \.gammaB,
        \.gainR, \.gainG, \.gainB,
    ]

    /// 2つの補正を足し合わせる（フィルターの強さと手動補正の合成に使う）。カーブと色ごとの調整は自分のものを残す。
    public func adding(_ other: ColorAdjust, amount: Double) -> ColorAdjust {
        var out = self
        for f in Self.fields { out[keyPath: f] += other[keyPath: f] * amount }
        return out
    }
}

public struct MaskSpec: Codable, Equatable, Hashable, Sendable {
    public enum Shape: String, Codable, CaseIterable, Sendable {
        case none, ellipse, rectangle, heart, star, linear, diamond, film
        public var label: String {
            switch self {
            case .none: "なし"
            case .ellipse: "円"
            case .rectangle: "四角"
            case .heart: "ハート"
            case .star: "星"
            case .linear: "直線"
            case .diamond: "ひし形"
            case .film: "横帯"
            }
        }
    }
    public var shape: Shape = .none
    public var x = 0.0
    public var y = 0.0
    public var size = 0.7
    public var rotation = 0.0
    public var feather = 0.05
    public var isInverted = false
    public init() {}
}

public struct ChromaKeySpec: Codable, Equatable, Hashable, Sendable {
    public var isEnabled = false
    public var color = RGBA(0, 0.85, 0.2)
    public var tolerance = 0.35
    public var softness = 0.15
    public var spill = 0.6
    public init() {}
}

public enum AudioRole: String, Codable, CaseIterable, Sendable {
    case original, music, voice, effect
    public var label: String {
        switch self {
        case .original: "撮影時の音"
        case .music: "BGM"
        case .voice: "声・ナレーション"
        case .effect: "効果音"
        }
    }
}

public struct AudioSpec: Codable, Equatable, Hashable, Sendable {
    public var routing: AudioPatch?
    public var volume = 1.0
    public var fadeIn = 0
    public var fadeOut = 0
    public var isMuted = false
    public var role: AudioRole = .original
    /// この音が鳴っている間、BGM を自動で下げる
    public var ducksMusic = false
    /// 声を聞き取りやすくする処理。nil なら何もしない。
    public var voice: VoiceCare?
    /// クリップごとの音量差をそろえるための倍率。volume とは別にかける。
    public var level: Double?
    public init() {}
}

/// 手ぶれ補正。ならし方は from…to 全体から決めるので、分けたクリップどうしでも絵がずれない。
/// 声を聞き取りやすくする強さ（0…1）
public struct VoiceCare: Codable, Equatable, Hashable, Sendable {
    /// 雑音を減らす強さ
    public var noise: Double
    /// 声の輪郭を立て、大小の差をならす強さ
    public var clarity: Double
    public init(noise: Double = 0.8, clarity: Double = 0.4) { self.noise = noise; self.clarity = clarity }
    public var isIdle: Bool { noise < 0.005 && clarity < 0.005 }
}

public struct Stabilization: Codable, Equatable, Hashable, Sendable {
    public var strength: Double
    /// 動きを調べる素材の範囲（秒）
    public var from: Double
    public var to: Double
    public init(strength: Double = 0.5, from: Double, to: Double) { self.strength = strength; self.from = from; self.to = to }
}

public struct Clip: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var name = ""
    public var content: ClipContent
    public var speaker: String?
    public var takes: [SourceTake]?
    /// 複合クリップの中身の映像だけを固定した MOV。音と編集用の元データは子シーケンスから読む。
    public var renderedVideo: UUID?
    public var start: Int
    public var duration: Int
    public var isEnabled = true
    public var groupID: UUID?
    public var attachment:StoryAttachment?

    // 時間
    public var sourceStart = 0.0 {
        didSet {
            guard let saved = takes, oldValue != sourceStart else { return }
            takes = saved.map { SourceTake(media: $0.media, start: $0.start + (sourceStart - oldValue)) }
        }
    }
    public var speed = 1.0
    public var speedCurve: SpeedCurve = .constant
    public var timeMap:TimeMap?
    public var isReversed = false
    /// sourceStart の1コマを、長さの間ずっと映す
    public var isFrozen = false
    /// 足りないコマを作って、遅くしてもなめらかに見せる
    public var isSmooth = false
    public var stabilization: Stabilization?

    // 配置
    public var fit: FitMode = .fill
    public var cell: UnitRect = .full
    public var crop = CropInsets()
    public var transform = Transform2D()
    public var composite:LayerRig?
    public var layerFamily:UUID?
    public var reframe: MotionTrail?
    public var focusX = 0.5
    public var focusY = 0.5
    public var flipH = false
    public var flipV = false
    public var opacity = 1.0
    public var blend: BlendMode = .normal
    public var motion: MotionPreset = .none
    public var motionAmount = 0.5
    public var cornerRadius = 0.0
    public var borderWidth = 0.0
    public var borderColor: RGBA = .white
    public var shadow = 0.0

    // 見た目
    public var color = ColorAdjust()
    /// 自動の色合わせ。color とは別に足し合わせる。
    public var colorMatch: ColorMatch?
    public var filterID: String?
    public var filterAmount = 1.0
    public var gradeGraph:ColorGraph?
    public var lutPath: String?
    public var lutAmount = 1.0
    public var film: FilmLook?
    public var effects: [EffectInstance] = []
    public var mask = MaskSpec()
    public var chromaKey = ChromaKeySpec()
    public var removesBackground = false

    // 動き
    public var designOffset: Double?
    /// Progress must cover the original animation even after a blade edit.
    public var signalWindow: SignalWindow?
    public var blurAmount: Double?
    public var animIn: LayerAnimation?
    public var animOut: LayerAnimation?
    public var animLoop: LayerAnimation?
    /// このクリップの先頭（直前のクリップとの境目）に置く切り替え
    public var transition: TransitionSpec?
    public var keyframes: [String: [Keyframe]] = [:]

    public var audio = AudioSpec()

    public init(content: ClipContent, start: Int, duration: Int, name: String = "") {
        self.content = content; self.start = start; self.duration = max(1, duration); self.name = name
    }

    public var end: Int { start + duration }
    public var range: Range<Int> { start..<end }

    /// クリップ先頭からのフレーム数を素材の時刻（秒）に直す。逆再生でも順方向の時刻を返す。
    public func sourceTime(atLocal frame: Double, fps: FrameRate) -> Double {
        if isFrozen { return sourceStart }
        if let timeMap,duration > 0 { return sourceStart+timeMap.offset(frame/Double(duration),mirrored:isReversed) }
        let length = Double(duration) / Double(fps) * speed
        guard duration > 0 else { return sourceStart }
        let u = frame / Double(duration)
        // 切り替えののりしろで範囲外を参照するときは等速で延長する
        let p = u < 0 ? u : (u > 1 ? u : speedCurve.progress(u))
        return sourceStart + length * (isReversed ? 1 - p : p)
    }

    public func sourceLength(fps: FrameRate) -> Double { isFrozen ? 0 : timeMap?.span ?? Double(duration) / Double(fps) * sourceRate }
    /// 1秒の間に素材が何秒進むか。静止では進まない。
    public var sourceRate: Double { isFrozen ? 0 : speed }

    public var keyTimes: Set<Int> { Set(keyframes.values.flatMap { $0.map(\.time) } + effects.flatMap { ($0.keyframes ?? []).map(\.time) }) }
    /// 強さの変化も含めた、すべてのキーフレームを書き換える
    mutating func mapKeyframes(_ body: ([Keyframe]) -> [Keyframe]) {
        keyframes = keyframes.mapValues(body)
        for i in effects.indices { if let k = effects[i].keyframes { effects[i].keyframes = body(k) } }
    }

    public func value(_ property: AnimProperty, atLocal frame: Double) -> Double {
        if let keys = keyframes[property.rawValue], let v = KeyframeMath.value(keys, at: frame) { return v }
        return baseValue(property)
    }

    public func baseValue(_ property: AnimProperty) -> Double {
        switch property {
        case .x: transform.x
        case .y: transform.y
        case .scale: transform.scale
        case .rotation: transform.rotation
        case .opacity: opacity
        case .volume: audio.volume
        case .blur: blurAmount ?? 0
        case .draw: graphic?.progress ?? 1
        case .orbit: scene?.yaw ?? 0
        case .tilt: scene?.pitch ?? 0
        case .distance: scene?.distance ?? 4.6
        case .lightAngle: scene?.lightAngle ?? -42
        }
    }

    public mutating func setBase(_ property: AnimProperty, _ v: Double) {
        switch property {
        case .x: transform.x = v
        case .y: transform.y = v
        case .scale: transform.scale = v
        case .rotation: transform.rotation = v
        case .opacity: opacity = v
        case .volume: audio.volume = v
        case .blur: blurAmount = v == 0 ? nil : v
        case .draw: graphic?.progress = v
        case .orbit: scene?.yaw = v
        case .tilt: scene?.pitch = v
        case .distance: scene?.distance = v
        case .lightAngle: scene?.lightAngle = v
        }
    }

    public func hasKeyframes(_ property: AnimProperty) -> Bool { !(keyframes[property.rawValue] ?? []).isEmpty }

    public mutating func setKeyframe(_ property: AnimProperty, at local: Int, value: Double, easing: Easing = .easeInOut) {
        var keys = keyframes[property.rawValue] ?? []
        if let i = keys.firstIndex(where: { $0.time == local }) {
            keys[i].value = value
        } else {
            keys.append(Keyframe(time: local, value: value, easing: easing))
            keys.sort { $0.time < $1.time }
        }
        keyframes[property.rawValue] = keys
    }

    public mutating func removeKeyframe(_ property: AnimProperty, at local: Int) {
        keyframes[property.rawValue]?.removeAll { $0.time == local }
        if keyframes[property.rawValue]?.isEmpty == true { keyframes[property.rawValue] = nil }
    }

    /// 値を変える。キーフレームがある項目では現在位置に打つ。
    public mutating func set(_ property: AnimProperty, _ v: Double, atLocal local: Int) {
        if hasKeyframes(property) { setKeyframe(property, at: local, value: v) } else { setBase(property, v) }
    }

    public var isTitle: Bool { if case .title = content { true } else { false } }
    public var isPlaceholder: Bool { if case .placeholder = content { true } else { false } }
    public var mediaID: UUID? { if case .media(let id) = content { id } else { nil } }
    public var title: TitleSpec? {
        get { if case .title(let t) = content { t } else { nil } }
        set { if let newValue { content = .title(newValue) } }
    }
}

// MARK: - 生成レイヤー

public struct BackgroundSpec: Codable, Equatable, Hashable, Sendable {
    public enum Style: String, Codable, CaseIterable, Sendable {
        case solid, linear, radial, mesh, stripes, dots, paper, grid, rays, noise
        public var label: String {
            switch self {
            case .solid: "単色"
            case .linear: "グラデーション"
            case .radial: "円形グラデーション"
            case .mesh: "ゆらぐ色"
            case .stripes: "ストライプ"
            case .dots: "水玉"
            case .paper: "紙"
            case .grid: "方眼"
            case .rays: "放射"
            case .noise: "ざらつき"
            }
        }
    }
    public var style: Style
    public var colorA: RGBA
    public var colorB: RGBA
    public var angle: Double
    public init(_ style: Style, _ a: RGBA, _ b: RGBA? = nil, angle: Double = 90) {
        self.style = style; colorA = a; colorB = b ?? a; self.angle = angle
    }
}

public struct OverlaySpec: Codable, Equatable, Hashable, Sendable {
    public var type: String
    public var amount: Double
    public var speed: Double
    public var color: RGBA
    public var text: String
    public init(_ type: String, amount: Double = 0.6, speed: Double = 0.5, color: RGBA = .white, text: String = "") {
        self.type = type; self.amount = amount; self.speed = speed; self.color = color; self.text = text
    }
}

// MARK: - タイトル

public struct TextStroke: Codable, Equatable, Hashable, Sendable {
    public var color: RGBA
    /// 文字サイズに対する太さ
    public var width: Double
    public init(_ color: RGBA, _ width: Double) { self.color = color; self.width = width }
}

public struct TitleElement: Identifiable, Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, rectangle, ellipse, line, frame, bracket }
    public enum Align: String, Codable, CaseIterable, Sendable { case left, center, right }

    public var id = UUID()
    public var kind: Kind
    public var text = ""
    /// 画面の短辺を 1 とした基準点からのずれ（y は下が正）
    public var dx = 0.0
    public var dy = 0.0
    /// 図形の大きさ（短辺比）
    public var w = 0.0
    public var h = 0.0
    public var rotation = 0.0

    public var font = "HiraginoSans-W7"
    /// 短辺に対する文字サイズ
    public var size = 0.1
    public var align: Align = .center
    public var tracking = 0.0
    public var lineSpacing = 0.25
    public var isVertical = false
    public var maxWidth = 0.9

    public var color: RGBA = .white
    public var color2: RGBA?
    public var strokes: [TextStroke] = []
    public var shadowColor = RGBA(0, 0, 0, 0)
    public var shadowBlur = 0.0
    public var shadowX = 0.0
    public var shadowY = 0.0
    /// 文字の下に敷く座布団
    public var plate: RGBA?
    public var platePadX = 0.35
    public var platePadY = 0.18
    public var plateRadius = 0.0
    public var lineWidth = 0.006
    public var opacity = 1.0

    /// 数字を動かす。本文の {n} に入る。
    public var countFrom: Double?
    public var countTo: Double?
    public var countDuration = 1.6

    public var animIn: LayerAnimation?
    public var animOut: LayerAnimation?
    public var animLoop: LayerAnimation?
    public var letterEffects:[GlyphAnimation]?
    public var typography:[TypeSpan]?
    public var delay = 0.0

    public init(kind: Kind) { self.kind = kind }

    public static func text(_ text: String, font: String, size: Double, dx: Double = 0, dy: Double = 0,
                            color: RGBA = .white, _ configure: (inout TitleElement) -> Void = { _ in }) -> TitleElement {
        var e = TitleElement(kind: .text)
        e.text = text; e.font = font; e.size = size; e.dx = dx; e.dy = dy; e.color = color
        configure(&e)
        return e
    }

    public static func shape(_ kind: Kind, w: Double, h: Double, dx: Double = 0, dy: Double = 0,
                             color: RGBA = .white, _ configure: (inout TitleElement) -> Void = { _ in }) -> TitleElement {
        var e = TitleElement(kind: kind)
        e.w = w; e.h = h; e.dx = dx; e.dy = dy; e.color = color
        configure(&e)
        return e
    }
}

public struct TitleSpec: Codable, Equatable, Hashable, Sendable {
    public var presetID: String
    public var elements: [TitleElement]
    /// 基準点（画面比、左上原点）
    public var anchorX: Double
    public var anchorY: Double
    /// 下から流れるエンドロール
    public var isRoll = false

    public init(presetID: String = "custom", anchorX: Double = 0.5, anchorY: Double = 0.5, isRoll: Bool = false,
                elements: [TitleElement]) {
        self.presetID = presetID; self.anchorX = anchorX; self.anchorY = anchorY
        self.isRoll = isRoll; self.elements = elements
    }

    /// 編集できる文字列の一覧（表示順）
    public var texts: [String] {
        get { elements.filter { $0.kind == .text }.map(\.text) }
        set {
            var i = 0
            for k in elements.indices where elements[k].kind == .text {
                if i < newValue.count { elements[k].text = newValue[i] }
                i += 1
            }
        }
    }

    public func withTexts(_ texts: [String]) -> TitleSpec { var c = self; c.texts = texts; return c }

    /// 先頭の要素を基準に、配色とフォントをまとめて差し替える
    public func restyled(font: String? = nil, color: RGBA? = nil) -> TitleSpec {
        var c = self
        for i in c.elements.indices {
            if let font, c.elements[i].kind == .text { c.elements[i].font = font }
            if let color { c.elements[i].color = color }
        }
        return c
    }
}
