import Foundation

/// 書体・色・切り替え・飾りをひとまとめにした見た目の組。どのテンプレートにも着せ替えられる。
public struct Theme: Identifiable, Sendable {
    public enum Slot: Sendable { case year, title, subtitle }
    public enum Frame: Sendable { case none, inset, print, rounded }

    public let id: String
    public let name: String
    public let accent: RGBA
    public let backdrop: BackgroundSpec
    /// 明るい背景に置く文字の色（nil なら文字の既定色）
    public let cardInk: RGBA?
    public let opening: String
    public let openingSlots: [Slot]
    public let month: String
    public let chapter: String
    public let date: String
    public let caption: String
    public let ending: String
    public let filter: String?
    public let transitions: [String]
    /// 切り替え効果を入れる割合
    public let transitionRate: Double
    public let overlays: [OverlaySpec]
    public let frame: Frame
    public let music: String
    /// 月の題字を写真に重ねず、専用の画面で見せる
    public let usesCards: Bool
}

public enum Themes {
    private static func hex(_ h: String) -> RGBA { RGBA(hex: h) }

    public static let all: [Theme] = [
        Theme(id: "clean", name: "すっきり", accent: hex("#FFC22E"), backdrop: .init(.solid, hex("#101114")), cardInk: nil,
              opening: "yearBig", openingSlots: [.year, .title], month: "monthLine", chapter: "sideBar", date: "dateMinimal", caption: "caption", ending: "thanks",
              filter: "clean", transitions: ["dissolve", "pushLeft", "zoomIn", "wipeDiagonal"], transitionRate: 0.35,
              overlays: [], frame: .none, music: "bright", usesCards: false),
        Theme(id: "cinema", name: "映画", accent: hex("#E9D8A6"), backdrop: .init(.solid, .black), cardInk: nil,
              opening: "cinemaTitle", openingSlots: [.title, .subtitle], month: "monthCorner", chapter: "simpleSub", date: "dateMinimal", caption: "caption", ending: "fin",
              filter: "teal", transitions: ["dissolve", "dipBlack", "lumaFade", "filmBurn"], transitionRate: 0.55,
              overlays: [.init("letterbox", amount: 0.5), .init("grain", amount: 0.35)], frame: .none, music: "cinematic", usesCards: false),
        Theme(id: "pop", name: "ポップ", accent: hex("#FF5D52"), backdrop: .init(.dots, hex("#FFD84D"), hex("#FFC21A")), cardInk: hex("#17181B"),
              opening: "popStack", openingSlots: [.year, .title, .subtitle], month: "monthStamp", chapter: "popStack", date: "monthTape", caption: "telopWhite", ending: "candy",
              filter: "vivid", transitions: ["bounceIn", "circleOpen", "stripes", "pushUp", "star", "whipLeft"], transitionRate: 0.5,
              overlays: [], frame: .none, music: "bright", usesCards: true),
        Theme(id: "paper", name: "紙とテープ", accent: hex("#D9694A"), backdrop: .init(.paper, hex("#EFE7D8"), hex("#E4D8C2")), cardInk: hex("#3A322A"),
              opening: "diary", openingSlots: [.title], month: "monthTape", chapter: "monthTape", date: "monthTape", caption: "captionPlate", ending: "nextYear",
              filter: "portra", transitions: ["dissolve", "reveal", "coverLeft"], transitionRate: 0.5,
              overlays: [], frame: .print, music: "acoustic", usesCards: true),
        Theme(id: "vhs", name: "平成ビデオ", accent: hex("#6CF0FF"), backdrop: .init(.solid, hex("#0B0E2A")), cardInk: nil,
              opening: "glitchTitle", openingSlots: [.title, .title, .title], month: "monthLine", chapter: "typewriterTitle", date: "dateStampTitle", caption: "telopYellow", ending: "typewriterTitle",
              filter: "retro90", transitions: ["glitch", "scanline", "rgbSplit"], transitionRate: 0.4,
              overlays: [.init("vhsHud", amount: 0.8)], frame: .none, music: "city", usesCards: false),
        Theme(id: "mincho", name: "縦書きの余白", accent: hex("#C9B18A"), backdrop: .init(.solid, hex("#191714")), cardInk: nil,
              opening: "verticalMincho", openingSlots: [.title, .subtitle], month: "monthVertical", chapter: "lowerSerif", date: "lowerSerif", caption: "lowerSerif", ending: "nextYear",
              filter: "matte", transitions: ["dissolve", "blurDissolve", "ink"], transitionRate: 0.75,
              overlays: [], frame: .none, music: "piano", usesCards: false),
        Theme(id: "neon", name: "夜のネオン", accent: hex("#FF4FA3"), backdrop: .init(.mesh, hex("#1A0B3B"), hex("#5B1470")), cardInk: nil,
              opening: "neonSign", openingSlots: [.year, .title], month: "monthBig", chapter: "gradientPop", date: "dateMinimal", caption: "caption", ending: "neonSign",
              filter: "night", transitions: ["zoomBlur", "rgbSplit", "lightSweep", "spinZoom", "flash"], transitionRate: 0.45,
              overlays: [], frame: .none, music: "festival", usesCards: false),
        Theme(id: "film", name: "フィルム写真", accent: hex("#FF9A3C"), backdrop: .init(.solid, hex("#14110E")), cardInk: nil,
              opening: "typewriterTitle", openingSlots: [.title], month: "monthCorner", chapter: "dayPlace", date: "dateStampTitle", caption: "captionPlate", ending: "fin",
              filter: "utsurun", transitions: ["film", "filmBurn", "exposure", "dissolve"], transitionRate: 0.45,
              overlays: [.init("dust", amount: 0.4), .init("grain", amount: 0.4)], frame: .none, music: "roadtrip", usesCards: false),
        Theme(id: "kawaii", name: "パステル", accent: hex("#FF7FAE"), backdrop: .init(.dots, hex("#FFE9F1"), hex("#FFD3E3")), cardInk: hex("#5A3B52"),
              opening: "cutout", openingSlots: [.title], month: "cutout", chapter: "cutout", date: "monthTape", caption: "telopWhisper", ending: "cutout",
              filter: "spring", transitions: ["heart", "circleOpen", "bounceIn", "pushLeft", "dissolve"], transitionRate: 0.55,
              overlays: [.init("sparkle", amount: 0.35)], frame: .rounded, music: "snow", usesCards: true),
        Theme(id: "elegant", name: "上品な祝福", accent: hex("#D9B25F"), backdrop: .init(.radial, hex("#4A3A32"), hex("#171210")), cardInk: nil,
              opening: "goldLux", openingSlots: [.subtitle, .title], month: "lowerSerif", chapter: "lowerSerif", date: "lowerSerif", caption: "lowerSerif", ending: "script",
              filter: "skin", transitions: ["dissolve", "blurDissolve", "lightSweep", "dipWhite"], transitionRate: 0.8,
              overlays: [.init("bokeh", amount: 0.35, speed: 0.3, color: hex("#FFE2A6"))], frame: .none, music: "ballad", usesCards: false),
        Theme(id: "wa", name: "和", accent: hex("#C8352B"), backdrop: .init(.rays, hex("#C8352B"), hex("#B32A22")), cardInk: hex("#FFF6E5"),
              opening: "verticalMincho", openingSlots: [.title, .subtitle], month: "monthVertical", chapter: "monthVertical", date: "lowerSerif", caption: "lowerSerif", ending: "nextYear",
              filter: "clean", transitions: ["wipeRight", "doors", "circleOpen", "ink"], transitionRate: 0.5,
              overlays: [.init("sakura", amount: 0.35)], frame: .inset, music: "wa", usesCards: true),
        Theme(id: "mono", name: "モノクローム", accent: hex("#FFFFFF"), backdrop: .init(.solid, hex("#E9E9E7")), cardInk: hex("#111111"),
              opening: "yearOutline", openingSlots: [.year, .title], month: "bigImpact", chapter: "bigImpact", date: "dateMinimal", caption: "caption", ending: "simple",
              filter: "mono", transitions: ["dissolve", "wipeLeft", "doors"], transitionRate: 0.25,
              overlays: [.init("grain", amount: 0.3)], frame: .none, music: "lofi", usesCards: false),
    ]
    public static func theme(_ id: String) -> Theme { all.first { $0.id == id } ?? all[0] }
}
