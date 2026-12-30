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
func contactSheet(_ cells: [(String, CIImage)], columns: Int, cell: CGSize) -> CGImage {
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
    return ctx.makeImage()!
}
func sheet(_ cells: [(String, CIImage)], columns: Int, cell: CGSize, to path: String) {
    savePNG(contactSheet(cells, columns: columns, cell: cell), path)
    print(path)
}

switch arguments.first {
case "agent": await AgentCLI(args: arguments).run()
case let name? where ProductionCLI.commands.contains(name):
    do { try await ProductionCLI(args:arguments).run() } catch { fail(error.localizedDescription) }
case "deliver","queue","quality":
    do { try await DeliverCLI(args:arguments).run() }
    catch { fail(error.localizedDescription) }
case "imageseq", "imageclip":
    guard arguments.count > 1,let dest=option("out"),let signal=VideoSignal(rawValue:option("signal") ?? "standard") else {
        fail("imageseq 作品.koma --out 新規フォルダ --kind png|png16|tiff|exr|jpg または imageclip 先頭.png --out 動画.mov --fps 24")
    }
    let source=URL(fileURLWithPath:arguments[1]),destination=URL(fileURLWithPath:dest)
    do {
        if arguments[0]=="imageseq" {
            guard let kind=ImageSeries.Kind(rawValue:option("kind") ?? "png16"),
                  let digits=Int(option("digits") ?? "6"),let first=Int(option("first") ?? "1"),
                  let side=Int(option("short") ?? "0"),(0...16384).contains(side) else { fail("番号や形式を確認してください。") }
            var config=ImageSeries()
            config.alpha = !arguments.contains("--opaque");config.audio=arguments.contains("--wav")
            config.digits=digits;config.first=first;config.prefix=option("prefix") ?? "Frame_"
            config.kind=kind;config.settings.signal=signal;config.settings.shortSide=side
            let p=try ProjectFile.load(source)
            guard let lower=Int(option("in") ?? "0"),let upper=Int(option("out-frame") ?? "\(p.duration)"),lower>=0,upper>lower,upper<=p.duration else { fail("作品内の有効な範囲を --in と --out-frame（末尾の次のコマ）で指定してください。") }
            config.settings.range=lower..<upper
            try await config.write(p,to:destination)
            print("\(upper-lower) 枚",kind.title,dest)
        } else {
            guard let fps=FrameRate(option("fps") ?? "24"),let missing=["error":ImageSeries.Missing.error,"skip":.skip,"hold":.hold,"clear":.clear][option("missing") ?? "error"] else { fail("--fps 1…240 --missing error|skip|hold|clear") }
            let files=try await ImageSeries.inspect(source)
            try await ImageSeries.convert(files,fps:fps,missing:missing,signal:signal,to:destination)
            print("\(files.frames.count) 枚 欠番 \(files.missing) 枚",dest)
        }
    } catch { fail(error.localizedDescription) }
case "wave":
    guard arguments.count > 1,let dest = option("out"),let layout = WaveLayout(rawValue:option("layout") ?? "stereo"),
          let bits = Int(option("bits") ?? "24"),let trim = Double(option("trim") ?? "0") else { fail("wave 作品.koma --out 音声.wav --layout stereo|five|seven|stems --bits 16|24 --trim 0") }
    do {
        let p = try ProjectFile.load(URL(fileURLWithPath:arguments[1]))
        let report = try await AudioDelivery.wave(p,to:URL(fileURLWithPath:dest),layout:layout,bits:bits,trim:trim)
        print(report.names.joined(separator:" / "),"上限超過 \(report.clipped) サンプル",dest)
    } catch { fail(error.localizedDescription) }
case "exchange", "conform":
    guard arguments.count > 1, let target = option("out") else { fail("exchange または conform 入力ファイル --out 保存先") }
    let source = URL(fileURLWithPath:arguments[1]), url = URL(fileURLWithPath:target)
    do {
        if arguments[0] == "exchange",url.pathExtension.lowercased() == "aaf" {
            guard let mode = AudioArchive.Mode(rawValue:option("mode") ?? "clips"),
                  let handles = Double(option("handles") ?? "2"),(0...10).contains(handles) else { fail("--mode source|clips|stems、--handles 0〜10 秒を指定してください。") }
            let warnings = try await AudioArchive.write(try ProjectFile.load(source),to:url,mode:mode,handles:handles)
            print((warnings+[url.path]).joined(separator:"\n"))
        } else if arguments[0] == "conform",source.pathExtension.lowercased() == "aaf" {
            guard url.pathExtension.lowercased() == "koma",!FileManager.default.fileExists(atPath:url.path) else { fail("新しい .koma ファイル名を指定してください。") }
            let dir = url.deletingPathExtension().appendingPathExtension("Audio")
            let result = try await AudioArchive.read(source,mediaFolder:dir,fps:FrameRate(option("fps") ?? "30") ?? 0)
            try ExchangeFiles.write(ProjectFile.encode(result.project),to:url,extension:"koma")
            print((result.notes+["\(result.project.media.count) 音声　\(url.path)"]).joined(separator:"\n"))
        } else if arguments[0] == "exchange" {
            guard let format = EditDocument.Format(rawValue:url.pathExtension.lowercased()) else { fail("保存先は .fcpxml、.otio、.edl、.aaf です。") }
            let doc = EditDocument(try ProjectFile.load(source),format:format)
            try ExchangeFiles.write(doc.encoded(format),to:url,extension:format.rawValue)
            print(doc.notices.joined(separator:"\n"))
            print("\(doc.events.count) カット　\(url.path)")
        } else {
            let doc = try ExchangeFiles.load(source,fps:FrameRate(option("fps") ?? "30") ?? 0)
            print(doc.notices.joined(separator:"\n"))
            let p = try await ExchangeFiles.conform(doc,relink:option("media").map { URL(fileURLWithPath:$0,isDirectory:true) })
            try ExchangeFiles.write(ProjectFile.encode(p),to:url,extension:"koma")
            print("\(doc.events.count) カット　\(p.fps) fps　未接続 \(p.media.filter(\.isMissing).count) 件　\(url.path)")
        }
    } catch { fail(error.localizedDescription) }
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
case "studio":
    let p = StudioDemo.make()
    let out = option("out") ?? "Orbit.koma"
    do { try ProjectFile.save(p, to: URL(fileURLWithPath: out)) } catch { fail("\(error)") }
    print(out)
    if let folder = option("posters") {
        let plan = RenderPlan(p), s = CGSize(width: 960, height: 540)
        for f in [41, 142, 216] {
            if let image = FrameRenderer.shared.cgImage(PreviewRenderer.project(plan, frame: Double(f), size: s), size: s) {
                savePNG(image, URL(fileURLWithPath: folder).appendingPathComponent("orbit-\(f).png").path)
            }
        }
    }
case "variants":
    guard arguments.count > 1 else { fail("variants <file.koma> [--table 版.csv --out 保存先フォルダー] [--mp4] [--short 1080]") }
    do {
        let p = try ProjectFile.load(URL(fileURLWithPath: arguments[1]))
        let layout = VariantTable(p)
        guard !layout.fields.isEmpty else { fail("題字・図形・立体のいずれかを先に追加してください。") }
        guard let data = option("table") else {
            for f in layout.fields {
                print(f.id, Timecode.string(frame: f.start, fps: p.fps), f.name, f.original.prefix(80), separator: "\t")
            }
            print("見出し例　\(layout.header.joined(separator: ","))")
            break
        }
        guard let folder = option("out") else { fail("--out で既存の保存先フォルダーを指定してください。") }
        guard let size = Int(option("short") ?? "1080") else { fail("短辺の数値を確認してください。") }
        let table = try layout.importing(file: URL(fileURLWithPath: data))
        let batch = VariantBatch(table, movieSize: arguments.contains("--mp4") ? size : nil)
        let output = try await batch.write(into: URL(fileURLWithPath: folder, isDirectory: true))
        print(output.path)
    } catch { fail(error.localizedDescription) }
case "collect":
    guard arguments.count > 1, let folder = option("out") else { fail("collect <file.koma> --out 保存先フォルダー [--all]") }
    do {
        let p = try ProjectFile.load(URL(fileURLWithPath: arguments[1]))
        let plan = try await ProjectCollection.prepare(p, includeUnused: arguments.contains("--all"))
        let copy = try await plan.write(into: URL(fileURLWithPath: folder, isDirectory: true))
        print(copy.path)
    } catch { fail(error.localizedDescription) }
case "render":
    // koma-cli render <file.koma> --out 動画 [--short 1080] [--format h264]
    guard arguments.count > 1 else { fail("render <file.koma> --out 保存先.mp4") }
    let source = URL(fileURLWithPath: arguments[1])
    let p: Project
    do { p = try ProjectFile.load(source) } catch { fail(error.localizedDescription) }
    var s = ExportSettings()
    if arguments.contains("--format") {
        guard let raw = option("format"), let f = ExportSettings.Format(rawValue: raw) else {
            fail("形式は h264、hevc、prores、alpha、gif、audio から選んでください。")
        }
        s.format = f
    }
    if arguments.contains("--signal") {
        guard let raw = option("signal"),let value = VideoSignal(rawValue:raw) else { fail("信号は standard、rec709、p3、hlg、pq から選んでください。") }
        s.signal = value
    }
    if arguments.contains("--prores") {
        guard let raw = option("prores"),let flavor = ProResFlavor(rawValue:raw),s.format == .prores else { fail("--format prores と 422、lt、proxy、hq、4444、xq の組み合わせを確認してください。") }
        s.proRes = flavor
    }
    s.transparent = arguments.contains("--alpha")
    if let label=option("watermark") { var stamp=ReviewStamp();stamp.text=label;s.stamp=stamp }
    if let rate=option("kbps") { s.kilobits=Int(rate) ?? 0 }
    if let gop=option("key-seconds") { s.keySeconds=Double(gop) ?? 0 }
    s.evensLoudness = !arguments.contains("--no-normalize")
    if arguments.contains("--lufs") || arguments.contains("--peak") {
        guard s.evensLoudness, let l = Double(option("lufs") ?? (arguments.contains("--lufs") ? "" : "-14")),
              let tp = Double(option("peak") ?? (arguments.contains("--peak") ? "" : "-1")),
              (-36 ... -8).contains(l),(-12...0).contains(tp) else { fail("目標は −36〜−8 LUFS、上限は −12〜0 dBTP です。") }
        s.loudnessTarget = .init(lufs:l,ceiling:tp)
    }
    if let issue = s.validity { fail(issue) }
    if arguments.contains("--short") {
        guard let value = option("short"), let n = Int(value), n == 0 || (2...4320).contains(n) else {
            fail("短辺には 2〜4320 px、または元サイズの 0 を指定してください。")
        }
        s.shortSide = n
    }
    if arguments.contains("--seconds") {
        guard let value = option("seconds"), let n = Double(value), n.isFinite, n > 0 else {
            fail("秒数には 0 より大きい数値を指定してください。")
        }
        s.range = 0..<min(p.duration, max(1,p.frames(min(n,p.seconds(p.duration)))))
    }
    let begin = Date(), out = option("out") ?? "out." + s.format.fileExtension
    let destination = URL(fileURLWithPath: out)
    guard destination.standardizedFileURL.resolvingSymlinksInPath() != source.standardizedFileURL.resolvingSymlinksInPath() else {
        fail("編集ファイルと別の保存先を選んでください。")
    }
    do { try await Exporter().run(p, s, to: destination) { _ in } } catch { fail(error.localizedDescription) }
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
        guard let cg = try? await g.image(at: p.fps.time(f)).image else { continue }
        cells.append((Timecode.string(frame: f, fps: p.fps), CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))))
    }
    sheet(cells, columns: size.width > size.height ? 6 : 10, cell: size, to: option("out") ?? "frames.png")
default:
    print("""
    \(AgentCLI.summary.trimmingCharacters(in: .whitespaces))
    koma-cli templates                                   テンプレートの一覧
    koma-cli exchange 作品.koma --out 編集.fcpxml          .fcpxml、.otio、.edl
    koma-cli wave 作品.koma --out 音声.wav [--layout stereo|five|seven|stems] [--bits 16|24] [--trim 0]
    koma-cli exchange 作品.koma --out 音響.aaf [--mode source|clips|stems] [--handles 2]
    koma-cli conform 音響.aaf --out 音声編集.koma
    koma-cli conform 編集.otio --out 別の作品.koma [--fps 30] [--media 素材フォルダー]
    koma-cli auto <テンプレート> [素材フォルダー] --out 保存先.koma
    koma-cli film <file.koma> <フィルム>                  メイン全体にフィルムをかける
    koma-cli studio --out Orbit.koma [--posters 画像フォルダー]   モーションの練習用プロジェクト
    koma-cli variants <file.koma> [--table 一覧.csv --out フォルダー] [--mp4] [--short 1080]
    koma-cli collect <file.koma> --out フォルダー [--all]    素材ごとコピー（--all で未使用も）
    koma-cli render <file.koma> --out 動画.mp4 [--short 1080] [--format h264|hevc|prores|alpha|gif|audio]
                      [--signal standard|rec709|p3|hlg|pq] [--prores 422|lt|proxy|hq|4444|xq] [--alpha]
                      [--watermark 確認用] [--kbps 16000] [--key-seconds 2]
    \(DeliverCLI.guide)
    \(ProductionCLI.guide)
    koma-cli imageseq <file.koma> --out 新規フォルダ [--kind png|png16|exr|tiff|jpg] [--in 0 --out-frame 8] [--wav]
    koma-cli imageclip 先頭.png --out 動画.mov --fps 24 [--missing hold|clear|skip|error]
                      [--lufs -14 --peak -1 | --no-normalize]
    koma-cli frames <file.koma> --out 一覧.png            コマの一覧
    koma-cli samples <フォルダー>                          お試し用の素材を作る
    koma-cli sheet <種類> --out 一覧.png                   部品の見本
    """)
}
