import AVFoundation
import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import KomaCore
import KomaRender
import UniformTypeIdentifiers

let arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? { arguments.firstIndex(of: "--" + name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } }
func fail(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(1) }

func savePNG(_ image: CGImage, _ path: String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { fail("書き込めません: \(path)") }
    CGImageDestinationAddImage(d, image, nil)
    CGImageDestinationFinalize(d)
}

/// 並行に届く解析結果をためる
final class Found: @unchecked Sendable {
    private var table: [UUID: MediaItem] = [:]
    private let lock = NSLock()
    func add(_ m: MediaItem) { lock.lock(); table[m.id] = m; lock.unlock() }
    subscript(_ id: UUID) -> MediaItem? { lock.lock(); defer { lock.unlock() }; return table[id] }
}

/// 部品の見本を格子に並べた1枚を作る
func sheet(_ cells: [(String, CIImage)], columns: Int, cell: CGSize, to path: String) {
    let label = 20.0
    let rows = (cells.count + columns - 1) / columns
    let w = Int(Double(columns) * (cell.width + 6) + 6), h = Int(Double(rows) * (cell.height + label + 6) + 6)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 0.12, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    for (i, c) in cells.enumerated() {
        let x = 6 + Double(i % columns) * (cell.width + 6), y = Double(h) - 6 - Double(i / columns + 1) * (cell.height + label + 6) + 6
        if let cg = FrameRenderer.shared.cgImage(c.1, size: cell) { ctx.draw(cg, in: CGRect(x: x, y: y + label, width: cell.width, height: cell.height)) }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: c.0, attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("HiraginoSans-W4" as CFString, 11, nil), .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0.9, alpha: 1)]))
        ctx.textPosition = CGPoint(x: x + 2, y: y + 5); CTLineDraw(line, ctx)
    }
    savePNG(ctx.makeImage()!, path)
    print(path)
}

switch arguments.first {
case "sheet":
    // koma-cli sheet <種類> --out ファイル
    let kind = arguments.count > 1 ? arguments[1] : ""
    let out = option("out") ?? "sheet-\(kind).png"
    let s = CGSize(width: 256, height: 144)
    let at = option("at").flatMap(Double.init)
    switch kind {
    case "scenes": sheet((0..<12).map { ("\($0 + 1)月", SampleScenes.image($0, size: CGSize(width: 400, height: 225))) }, columns: 4, cell: CGSize(width: 400, height: 225), to: out)
    case "transitions": sheet(Catalog.transitions.flatMap { t in [0.3, 0.6].map { (t.label + " \($0)", PreviewRenderer.transition(t.id, progress: at ?? $0, size: s)) } }, columns: 8, cell: s, to: out)
    case "effects": sheet(Catalog.effects.map { ($0.label, PreviewRenderer.effect($0.id, time: at ?? 1.03, size: s)) }, columns: 6, cell: s, to: out)
    case "filters": sheet([("元の画像", PreviewRenderer.filter(nil, size: s))] + Filters.all.map { ($0.label, PreviewRenderer.filter($0.id, size: s)) }, columns: 6, cell: s, to: out)
    case "films":
        let photo = option("photo").flatMap { CIImage(contentsOf: URL(fileURLWithPath: $0)) }.map { i in
            let k = max(s.width / i.extent.width, s.height / i.extent.height); return i.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true).cropped(to: CGRect(origin: .zero, size: s))
        }
        sheet([("元の画像", PreviewRenderer.film(nil, size: s, base: photo))] + Films.all.map { ($0.label, PreviewRenderer.film($0.id, time: at ?? 0, size: s, base: photo)) }, columns: 6, cell: s, to: out)
    case "overlays": sheet(Catalog.overlays.map { ($0.label, PreviewRenderer.overlay($0.id, time: at ?? 2.4, size: s)) }, columns: 5, cell: s, to: out)
    case "titles":
        let big = CGSize(width: 320, height: 180)
        sheet(TitlePresets.all.map { p in (p.label, PreviewRenderer.title(p.spec, time: at ?? p.seconds * 0.72, duration: p.seconds, size: big)) }, columns: 6, cell: big, to: out)
    case "backgrounds": sheet(BackgroundSpec.Style.allCases.map { ($0.label, FrameRenderer.shared.background(BackgroundSpec($0, RGBA(hex: "#FFD84D"), RGBA(hex: "#FF7A59")), size: s, time: 1)) }, columns: 5, cell: s, to: out)
    default: fail("種類: scenes transitions effects filters films overlays titles backgrounds")
    }
case "samples":
    // koma-cli samples <フォルダー> [--photos n] [--movies n]
    let folder = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : "samples")
    do { try await SampleMedia.make(in: folder, photos: option("photos").flatMap(Int.init) ?? 36, movies: option("movies").flatMap(Int.init) ?? 6) } catch { fail("失敗: \(error)") }
    print(folder.path)
case "catalog":
    print("テンプレート \(ProjectTemplates.all.count)、テーマ \(Themes.all.count)、題字 \(TitlePresets.all.count)、切り替え \(Catalog.transitions.count)、フィルター \(Filters.all.count)、フィルム \(Films.all.count)、エフェクト \(Catalog.effects.count)、飾り \(Catalog.overlays.count)、BGM \(Music.styles.count)、効果音 \(SoundEffects.all.count)")
case "icon":
    // koma-cli icon <file.iconset>
    guard arguments.count > 1 else { fail("保存先を指定してください") }
    for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] { savePNG(AppIcon.draw(px), "\(arguments[1])/icon_\(name).png") }
case "templates":
    for t in ProjectTemplates.all { print(t.id, t.category, t.name, "\(t.aspect.rawValue)", t.summary, separator: "\t") }
case "auto":
    // koma-cli auto <テンプレート> [素材フォルダー] --out 保存先.koma [--seconds 秒] [--theme id] [--music id]
    guard arguments.count > 1, let t = ProjectTemplates.template(arguments[1]) else { fail("テンプレートが見つかりません") }
    var items: [MediaItem] = []
    if arguments.count > 2, !arguments[2].hasPrefix("--") { items = await MediaImporter.load([URL(fileURLWithPath: arguments[2])]).items }
    if !arguments.contains("--fast") {
        let found = Found()
        await Analyzer.analyze(items) { found.add($0) }
        items = items.map { found[$0.id] ?? $0 }
    }
    var o = TemplateOptions(template: t)
    if let s = option("seconds").flatMap(Double.init) { o.targetSeconds = s }
    if let s = option("theme") { o.themeID = s }
    if let s = option("music") { o.music = s == "none" ? .none : .builtIn(s) }
    var p = TemplateBuilder.build(t, items: items, options: o) { BuiltInAudio.music($0, duration: $1) }
    BuiltInAudio.fillEffects(&p)
    let out = option("out") ?? "\(t.id).koma"
    do { try ProjectFile.save(p, to: URL(fileURLWithPath: out)) } catch { fail("\(error)") }
    print(out, "\(p.seconds(p.duration)) 秒", "\(p.tracks.flatMap(\.clips).count) クリップ", "素材 \(items.count)")
case "render":
    // koma-cli render <file.koma> --out 動画 [--short 1080] [--format h264]
    guard arguments.count > 1, let p = try? ProjectFile.load(URL(fileURLWithPath: arguments[1])) else { fail("開けません") }
    var s = ExportSettings()
    if let f = option("format").flatMap(ExportSettings.Format.init) { s.format = f }
    if let n = option("short").flatMap(Int.init) { s.shortSide = n }
    if let n = option("seconds").flatMap(Double.init) { s.range = 0..<p.frames(n) }
    let begin = Date(), out = option("out") ?? "out." + s.format.fileExtension
    do { try await Exporter().run(p, s, to: URL(fileURLWithPath: out)) { _ in } } catch { fail("\(error.localizedDescription)") }
    let spent = Date().timeIntervalSince(begin), length = p.seconds(s.range?.count ?? p.duration)
    print(out, String(format: "長さ %.1f 秒 / 所要 %.1f 秒（実時間の %.1f 倍速）", length, spent, length / spent))
case "match":
    // koma-cli match <file.koma> --out 保存先.koma [--to クリップ名] — 色のばらつきをそろえる
    guard arguments.count > 1, var p = try? ProjectFile.load(URL(fileURLWithPath: arguments[1])) else { fail("開けません") }
    let model = option("to").flatMap { name in p.mainTrack?.clips.first { $0.name == name }?.id }
    if let name = option("to"), model == nil { fail("「\(name)」という名前のクリップがありません") }
    let begin = Date(), found = await ColorSampler.match(p, reference: model)
    for (id, m) in found { p.update(id) { $0.colorMatch = m.isNegligible ? nil : m } }
    for c in p.mainTrack?.clips ?? [] { if let m = c.colorMatch { print(c.name, String(format: "明るさ %+.2f コントラスト %+.2f 鮮やかさ %+.2f あたたかさ %+.2f 緑〜桃 %+.2f", m.exposure, m.contrast, m.saturation, m.temperature, m.tint)) } }
    let out = option("out") ?? arguments[1]
    do { try ProjectFile.save(p, to: URL(fileURLWithPath: out)) } catch { fail("\(error)") }
    print(out, String(format: "%d クリップを調べて %.1f 秒", found.count, Date().timeIntervalSince(begin)))
case "film":
    // koma-cli film <file.koma> <フィルム|none> [--out 保存先.koma] — メインの写真と動画にフィルムをかける
    guard arguments.count > 2, var p = try? ProjectFile.load(URL(fileURLWithPath: arguments[1])) else { fail("使い方: koma-cli film <file.koma> <\(Films.all.map(\.id).joined(separator: "|"))|none>") }
    let stock = Films.stock(arguments[2])
    if stock == nil, arguments[2] != "none" { fail("フィルムの種類: \(Films.all.map(\.id).joined(separator: " "))") }
    p.applyFilm(stock.map(FilmLook.init))
    let out = option("out") ?? arguments[1]
    do { try ProjectFile.save(p, to: URL(fileURLWithPath: out)) } catch { fail("\(error)") }
    print(out)
case "frames":
    // koma-cli frames <file.koma> --out 一覧.png [--count 24]
    guard arguments.count > 1, let p = try? ProjectFile.load(URL(fileURLWithPath: arguments[1])) else { fail("開けません") }
    let n = option("count").flatMap(Int.init) ?? 24, k = 300 / Double(max(p.settings.width, p.settings.height))
    let size = CGSize(width: (Double(p.settings.width) * k).rounded(), height: (Double(p.settings.height) * k).rounded())
    await CompositionBuilder.prepare(p)
    await Refiner.run(p)
    let built = CompositionBuilder.build(p)
    let g = AVAssetImageGenerator(asset: built.composition)
    g.videoComposition = built.videoComposition(RenderPlan(p), size: CGSize(width: size.width * 2, height: size.height * 2))
    g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
    var cells: [(String, CIImage)] = []
    for i in 0..<n {
        let f = Int((Double(i) + 0.5) / Double(n) * Double(p.duration))
        guard let cg = try? await g.image(at: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(p.fps))).image else { continue }
        cells.append((Timecode.string(frame: f, fps: p.fps), CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))))
    }
    sheet(cells, columns: size.width > size.height ? 6 : 10, cell: size, to: option("out") ?? "frames.png")
default:
    print("""
    koma-cli templates                                   テンプレートの一覧
    koma-cli auto <テンプレート> [素材フォルダー] --out 保存先.koma
    koma-cli film <file.koma> <フィルム>                  メイン全体にフィルムをかける
    koma-cli render <file.koma> --out 動画.mp4 [--short 1080] [--format h264|hevc|prores|gif|audio]
    koma-cli frames <file.koma> --out 一覧.png            コマの一覧
    koma-cli samples <フォルダー>                          お試し用の素材を作る
    koma-cli sheet <種類> --out 一覧.png                   部品の見本
    """)
}
