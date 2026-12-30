import Foundation

// MARK: - テンプレートからタイムラインを組み立てる

public enum TemplateBuilder {
    /// 素材が空なら、あとから写真を入れられる空き枠で組み立てる。
    public static func build(_ template: ProjectTemplate, items: [MediaItem], options: TemplateOptions,
                             renderMusic: (MusicStyle, Double) throws -> MediaItem) rethrows -> Project {
        let a = Assembler(template: template, items: items, options: options)
        a.compose()
        return try a.finish(renderMusic: renderMusic)
    }

    /// 素材から数枚を選ぶ。点数が高いものを優先し、連写のように近い時刻のものは避ける。結果は撮影順。
    public static func pick(_ items: [MediaItem], _ count: Int) -> [MediaItem] {
        guard items.count > count, count > 0 else { return items }
        func rank(_ m: MediaItem) -> Double { (m.score ?? 0.5) + (m.isFavorite ? 1 : 0) - (m.isUtility == true ? 2 : 0) }
        // まず期間を等分して1枚ずつ選び、偏りを防ぐ
        var chosen: [Int] = []
        for k in 0..<count {
            let lo = k * items.count / count, hi = (k + 1) * items.count / count
            if let best = (lo..<hi).max(by: { rank(items[$0]) < rank(items[$1]) }) { chosen.append(best) }
        }
        // 近い時刻が続くところは、選ばれなかった中の上位と入れ替える
        var used = Set(chosen)
        for i in chosen.indices.dropFirst() {
            guard let a = items[chosen[i - 1]].createdAt, let b = items[chosen[i]].createdAt, abs(b.timeIntervalSince(a)) < 15 else { continue }
            let spare = items.indices.filter { j in
                !used.contains(j) && rank(items[j]) > 0.2 && !chosen.contains { k in
                    guard let x = items[k].createdAt, let y = items[j].createdAt else { return false }
                    return abs(x.timeIntervalSince(y)) < 15
                }
            }
            if let best = spare.max(by: { rank(items[$0]) < rank(items[$1]) }) { used.remove(chosen[i]); used.insert(best); chosen[i] = best }
        }
        return used.sorted().map { items[$0] }
    }

    /// コラージュの割り付け
    public static func layouts(vertical: Bool, square: Bool) -> [[UnitRect]] {
        let g = 0.012
        func grid(_ cols: Int, _ rows: Int) -> [UnitRect] {
            (0..<rows).flatMap { r in (0..<cols).map { c in
                UnitRect(Double(c) / Double(cols), Double(r) / Double(rows), 1 / Double(cols), 1 / Double(rows)).inset(g, g)
            } }
        }
        let bigLeft = [UnitRect(0, 0, 0.62, 1), UnitRect(0.62, 0, 0.38, 0.5), UnitRect(0.62, 0.5, 0.38, 0.5)].map { $0.inset(g, g) }
        let bigTop = [UnitRect(0, 0, 1, 0.58), UnitRect(0, 0.58, 0.5, 0.42), UnitRect(0.5, 0.58, 0.5, 0.42)].map { $0.inset(g, g) }
        if vertical { return [bigTop, grid(1, 3), grid(2, 2), grid(2, 3), grid(1, 2)] }
        if square { return [grid(2, 2), bigTop, bigLeft, grid(3, 3)] }
        return [bigLeft, grid(3, 1), grid(2, 2), grid(3, 2), grid(2, 1)]
    }
}

private final class Assembler {
    let template: ProjectTemplate
    let options: TemplateOptions
    let theme: Theme
    let all: [MediaItem]
    let width: Int, height: Int, fps: FrameRate
    let beatTimes: [Double]
    let period: Double
    let barOffset: Int
    var rng: SeededRandom

    var cursor = 0
    var main: [Clip] = []
    var layers: [Clip] = []
    var titles: [Clip] = []
    var decor: [Clip] = []
    var sounds: [Clip] = []
    var markers: [Marker] = []
    var hardEdges: Set<UUID> = []
    var used: [UUID: MediaItem] = [:]
    var layoutTurn = 0
    var motionTurn = 0
    private let calendar = Calendar(identifier: .gregorian)

    init(template: ProjectTemplate, items: [MediaItem], options: TemplateOptions) {
        self.template = template
        self.options = options
        theme = Themes.theme(options.themeID)
        let size = options.aspect.size
        width = size.0; height = size.1
        fps = options.fps
        rng = SeededRandom(options.seed)

        var map = BeatMap.regular(bpm: 120, duration: 4)
        switch options.music {
        case .builtIn(let id): map = .regular(bpm: (Music.style(id) ?? Music.styles[0]).bpm, duration: 4)
        case .file(let item): if let b = item.beatMap, b.beats.count > 8 { map = b }
        case .none: break
        }
        let step = 60 / map.bpm
        period = step
        // 0 秒を必ず最初の拍とみなし、曲の終わりより先は同じ間隔で延ばす
        let lead = map.beats.filter { $0 > step * 0.35 }
        beatTimes = [0] + lead
        let dropped = map.beats.count - lead.count
        barOffset = ((map.downbeatOffset - dropped + 1) % 4 + 4) % 4

        let visual = items.filter { $0.kind != .audio }
        if visual.isEmpty {
            // 空き枠: 12か月に均等にちりばめる
            let count = template.structure == .oneSecond ? 24 : (template.structure == .montage ? 30 : 36)
            var made: [MediaItem] = []
            for i in 0..<count {
                let date = DateComponents(calendar: Calendar(identifier: .gregorian), year: options.year, month: i * 12 / count + 1, day: (i * 7) % 27 + 1, hour: 12).date
                made.append(MediaItem(kind: .photo, path: "", name: "写真・動画 \(i + 1)", width: size.0, height: size.1, createdAt: date))
            }
            all = made
        } else {
            all = visual.enumerated().sorted {
                let a = $0.element.createdAt ?? .distantFuture, b = $1.element.createdAt ?? .distantFuture
                return a == b ? $0.offset < $1.offset : a < b
            }.map(\.element)
        }
    }

    // MARK: 時間

    func seconds(_ beat: Int) -> Double {
        beat < beatTimes.count ? beatTimes[max(0, beat)] : beatTimes.last! + Double(beat - beatTimes.count + 1) * period
    }
    func frame(_ beat: Int) -> Int { Int((seconds(beat) * Double(fps)).rounded()) }
    func beats(_ s: Double, min lower: Int = 1) -> Int {
        // 1, 2, 4, 6, 8…拍に丸めると音楽的に収まりがよい
        let raw = s / period
        let choices = [1, 2, 4, 6, 8, 12, 16]
        return max(lower, choices.min { abs(log(Double($0) / raw)) < abs(log(Double($1) / raw)) } ?? 4)
    }
    /// 次の小節の頭までの拍数
    var toBar: Int { ((barOffset - cursor) % 4 + 4) % 4 }

    // MARK: 部品

    func motion() -> MotionPreset {
        let list: [MotionPreset] = [.zoomIn, .panRight, .zoomOut, .panLeft, .diagonal, .panUp]
        motionTurn += 1
        return list[motionTurn % list.count]
    }

    func clip(_ item: MediaItem, from start: Int, to end: Int, cell: UnitRect = .full, framed: Bool = true) -> Clip {
        let isSlot = item.path.isEmpty
        var c = Clip(content: isSlot ? .placeholder(item.name) : .media(item.id), start: start, duration: max(1, end - start), name: item.name)
        if !isSlot { used[item.id] = item }
        c.focusX = item.focusX ?? 0.5
        c.focusY = item.focusY ?? 0.5
        c.filterID = theme.filter
        c.cell = cell

        if item.kind == .video, item.duration > 0 {
            let need = Double(c.duration) / Double(fps)
            if item.duration >= need {
                c.sourceStart = ((item.hasUseRange ? (item.useRange.lowerBound + item.useRange.upperBound) / 2 : item.highlight ?? item.duration / 2) - need / 2).clamped(to: 0...(item.duration - need))
            } else {
                c.speed = max(0.05, item.duration / need * 0.999)
            }
            if options.originalVolume > 0, item.hasAudio {
                c.audio.volume = options.originalVolume
                c.audio.fadeIn = min(6, c.duration / 4); c.audio.fadeOut = c.audio.fadeIn
                c.audio.ducksMusic = options.originalVolume >= 0.5
            } else {
                c.audio.isMuted = true
            }
            if template.id == "sports", need > 1.2 { c.speedCurve = .hero }
        } else {
            c.motion = motion()
            c.motionAmount = options.pace == .fast ? 0.7 : 0.45
        }

        // 縦横の向きが大きく違う素材は、切り落とさず余白をぼかす
        let canvas = Double(width) * cell.w / (Double(height) * cell.h)
        let kept = min(item.aspect / canvas, canvas / item.aspect)
        if cell.isFull, kept < 0.5 { c.fit = .blurFill }

        if framed, cell.isFull {
            switch theme.frame {
            case .none: break
            case .inset:
                c.cell = UnitRect.full.inset(0.035, 0.035 * Double(width) / Double(height)); c.fit = .fill
            case .rounded:
                c.cell = UnitRect.full.inset(0.045, 0.045 * Double(width) / Double(height)); c.fit = .fill; c.cornerRadius = 0.05
            case .print:
                c.cell = UnitRect.full.inset(0.09, 0.09); c.fit = .fit
                c.borderWidth = 0.018; c.shadow = 0.5; c.transform.rotation = rng.range(-2.4, 2.4)
                if c.motion != .none { c.motionAmount = 0.2 }
            }
        }
        return c
    }

    func title(_ preset: String, _ texts: [String], from start: Int, to end: Int, onCard: Bool = false) {
        var spec = TitlePresets.spec(preset, texts)
        if onCard, let ink = theme.cardInk {
            for i in spec.elements.indices where spec.elements[i].plate == nil && spec.elements[i].strokes.isEmpty {
                if spec.elements[i].color == .white { spec.elements[i].color = ink }
                spec.elements[i].shadowColor = .clear
            }
        }
        var c = Clip(content: .title(spec), start: start, duration: max(1, end - start), name: texts.first(where: { !$0.isEmpty }) ?? "題字")
        c.name = c.name.replacingOccurrences(of: "\n", with: " ")
        titles.append(c)
    }

    func card(_ beatsLong: Int) -> (Int, Int) {
        let s = frame(cursor), e = frame(cursor + beatsLong)
        let c = Clip(content: .background(theme.backdrop), start: s, duration: max(1, e - s), name: "背景")
        main.append(c)
        cursor += beatsLong
        return (s, e)
    }

    func sound(_ id: String, at frame: Int, volume: Double) {
        guard options.usesSoundEffects, let entry = SoundEffects.all.first(where: { $0.id == id }) else { return }
        var c = Clip(content: .placeholder("sfx:" + id), start: max(0, frame), duration: max(1, Int(entry.value * Double(fps))), name: entry.label)
        c.audio.volume = volume
        c.audio.role = .effect
        sounds.append(c)
    }

    /// 1枚を画面いっぱいに置く
    @discardableResult
    func show(_ item: MediaItem, beats n: Int) -> Clip {
        var n = n
        if item.kind == .video, item.duration > 0 {
            // 素材が足りないときは枠のほうを縮める
            while n > 1, item.duration < (seconds(cursor + n) - seconds(cursor)) * 0.7 { n = n > 2 ? n / 2 : 1 }
        }
        let c = clip(item, from: frame(cursor), to: frame(cursor + n))
        main.append(c)
        cursor += n
        return c
    }

    /// 縦位置の写真を横に並べるなど、複数枚を1画面に収める
    func showTogether(_ items: [MediaItem], cells: [UnitRect], beats n: Int, stagger: Bool) {
        let start = cursor, end = frame(cursor + n)
        let entrance = ["slideUp", "slideDown", "zoomIn", "pop"]
        let kind = entrance[layoutTurn % entrance.count]
        for (i, pair) in zip(items, cells).enumerated() {
            let (item, cell) = pair
            let delay = stagger ? min(i, max(0, n / 2)) : 0
            var c = clip(item, from: frame(start + delay), to: end, cell: cell, framed: false)
            c.motionAmount = 0.3
            c.animIn = LayerAnimation(kind, min(0.4, period * 0.9))
            switch theme.frame {
            case .rounded: c.cornerRadius = 0.08
            case .print: c.borderWidth = 0.012; c.shadow = 0.35; c.cell = cell.inset(0.012, 0.012); c.transform.rotation = rng.range(-1.6, 1.6)
            default: break
            }
            if i == 0 { main.append(c); hardEdges.insert(c.id) } else { layers.append(c) }
        }
        cursor += n
        layoutTurn += 1
    }

    /// 続けて見せる。向きの合わない写真が並んでいたら一緒に収める。
    func sequence(_ items: [MediaItem], captions: Bool = true) {
        let canvas = Double(width) / Double(height)
        var i = 0
        var turn = 0
        while i < items.count {
            let item = items[i]
            func mismatched(_ m: MediaItem) -> Bool {
                m.kind == .photo && !m.path.isEmpty && min(m.aspect / canvas, canvas / m.aspect) < 0.5 && (m.aspect < 1) != (canvas < 1)
            }
            let run = items[i...].prefix(3).prefix(while: mismatched).count
            if run >= 2 {
                let group = Array(items[i..<(i + run)])
                let cells = (0..<run).map { k -> UnitRect in
                    let u = 1 / Double(run)
                    return (canvas > 1 ? UnitRect(Double(k) * u, 0, u, 1) : UnitRect(0, Double(k) * u, 1, u)).inset(0.006, 0.006)
                }
                stampDate(group[0], captions, beats: beats(options.pace.photoSeconds * 1.5))
                showTogether(group, cells: cells, beats: beats(options.pace.photoSeconds * 1.5, min: 2), stagger: true)
                i += run
                continue
            }
            var n = beats(item.kind == .video ? options.pace.videoSeconds : options.pace.photoSeconds)
            // 速い場面では長短をつけて単調さを避ける
            if options.pace == .fast { n = [n, n, max(1, n / 2), max(1, n / 2), n * 2][turn % 5] }
            stampDate(item, captions, beats: n)
            show(item, beats: n)
            i += 1; turn += 1
        }
    }

    private var lastStamp = ""
    func stampDate(_ item: MediaItem, _ enabled: Bool, beats n: Int) {
        guard enabled, options.showsDates, let d = item.createdAt else { return }
        let text = dateText(d)
        guard text != lastStamp || template.structure == .oneSecond else { return }
        lastStamp = text
        let end = min(frame(cursor + n), frame(cursor) + fps * 4)
        title(theme.date, [text], from: frame(cursor), to: end)
    }

    func dateText(_ d: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        let (y, m, day) = (c.year ?? options.year, c.month ?? 1, c.day ?? 1)
        switch theme.date {
        case "dateMinimal": return String(format: "%d.%02d.%02d", y, m, day)
        case "dateStampTitle": return String(format: "'%02d %d %d", y % 100, m, day)
        default: return "\(m)月\(day)日"
        }
    }

    // MARK: 幕開けと締め

    func opening() {
        var n = beats(4.2, min: 6)
        n += ((barOffset - (cursor + n)) % 4 + 4) % 4
        let neutral = !template.usesYear && theme.openingSlots.contains { if case .year = $0 { return true }; return false }
        let openingID = neutral ? "simpleSub" : theme.opening
        let texts = neutral ? [options.title, options.subtitle] : theme.openingSlots.map { slot -> String in
            switch slot {
            case .year: template.structure == .countdown ? String(options.year + 1) : String(options.year)
            case .title: options.title
            case .subtitle: options.subtitle
            }
        }
        if theme.usesCards {
            let (s, e) = card(n)
            title(openingID, texts, from: s, to: e, onCard: true)
            sound("pop", at: s + 2, volume: 0.5)
        } else {
            // いちばん良い1枚を暗くぼかして背景に使う
            if let hero = all.max(by: { score($0) < score($1) }) {
                var c = clip(hero, from: frame(cursor), to: frame(cursor + n), framed: false)
                c.fit = .fill; c.motion = .zoomIn; c.motionAmount = 0.6
                c.color.exposure = -0.42
                c.effects = [EffectInstance(type: "blur", amount: 0.1)]
                c.animIn = LayerAnimation("fade", 0.7)
                c.audio.isMuted = true
                main.append(c)
                cursor += n
            } else { _ = card(n) }
            title(openingID, texts, from: 0, to: frame(cursor))
            sound(theme.id == "vhs" ? "rewind" : "impact", at: 0, volume: 0.35)
        }
        markers.append(Marker(frame: 0, kind: .chapter, name: "オープニング"))
    }

    func ending() {
        cursor += 0
        if let last = main.last, toBar > 0 {
            // 直前の1枚を小節の終わりまで延ばして、締めを曲の区切りに合わせる
            let end = frame(cursor + toBar)
            for i in main.indices where main[i].id == last.id { extend(&main[i], to: end) }
            for i in layers.indices where layers[i].end == last.end { extend(&layers[i], to: end) }
            cursor += toBar
        }
        let s = frame(cursor), e = s + Int(MusicPlan.tail * Double(fps))
        if theme.usesCards {
            main.append(Clip(content: .background(theme.backdrop), start: s, duration: e - s, name: "背景"))
        } else {
            var c = Clip(content: .background(BackgroundSpec(.solid, .black)), start: s, duration: e - s, name: "背景")
            if let item = main.last(where: { $0.mediaID != nil }).flatMap({ $0.mediaID }).flatMap({ used[$0] }), item.kind == .photo {
                c = clip(item, from: s, to: e, framed: false)
                c.fit = .fill; c.motion = .zoomOut
                c.color.exposure = -0.55
                c.effects = [EffectInstance(type: "blur", amount: 0.35)]
            }
            c.animOut = LayerAnimation("fade", 1.0)
            main.append(c)
        }
        if template.structure != .credits {
            var texts = [options.ending]
            if theme.ending == "thanks" { texts.append(template.usesYear ? "See you in \(options.year + 1)" : "") }
            title(theme.ending, texts, from: s, to: e, onCard: theme.usesCards)
        }
        markers.append(Marker(frame: s, kind: .chapter, name: "エンディング"))
    }

    private func extend(_ c: inout Clip, to end: Int) {
        let add = end - c.end
        guard add > 0 else { return }
        if let id = c.mediaID, let item = used[id], item.kind == .video {
            let room = item.duration - c.sourceStart - c.sourceLength(fps: fps)
            let need = Double(add) / Double(fps) * c.speed
            if room < need { c.sourceStart = max(0, c.sourceStart - (need - room)) }
            let total = Double(c.duration + add) / Double(fps) * c.speed
            if c.sourceStart + total > item.duration { c.speed = max(0.05, (item.duration - c.sourceStart) / (Double(c.duration + add) / Double(fps)) * 0.999) }
        }
        c.duration += add
    }

    func score(_ m: MediaItem) -> Double { (m.score ?? 0.5) + (m.isFavorite ? 1 : 0) - (m.isUtility == true ? 2 : 0) }

    // MARK: 選別

    /// 目標の長さに収まる枚数
    func capacity(fixed: Double, limit: Double) -> Int {
        let average = { (m: MediaItem) in m.kind == .video ? self.options.pace.videoSeconds : self.options.pace.photoSeconds }
        let mean = all.map(average).reduce(0, +) / Double(max(1, all.count))
        let target = options.targetSeconds > 0 ? options.targetSeconds : (options.picksBest ? limit : .infinity)
        guard target.isFinite else { return all.count }
        return max(4, Int((target - fixed) / mean))
    }

    func groups(_ key: (DateComponents) -> Int) -> [(date: DateComponents, items: [MediaItem])] {
        var out: [(DateComponents, [MediaItem])] = []
        var last: Int?
        for m in all {
            let c = calendar.dateComponents([.year, .month, .day], from: m.createdAt ?? .distantPast)
            let k = key(c)
            if k == last { out[out.count - 1].1.append(m) } else { out.append((c, [m])); last = k }
        }
        return out.map { (date: $0.0, items: $0.1) }
    }

    // MARK: 構成

    func compose() {
        switch template.structure {
        case .monthly: opening(); monthly(); ending()
        case .chapters: opening(); chapters(); ending()
        case .montage: teaser(); opening(); sequence(pick(capacity(fixed: 12, limit: 90))); ending()
        case .slideshow: opening(); sequence(pick(capacity(fixed: 9, limit: 240))); ending()
        case .collage: opening(); collage(); ending()
        case .ranking: opening(); ranking(); ending()
        case .oneSecond: opening(); oneSecond(); ending()
        case .numbers: opening(); numbers(); ending()
        case .countdown: opening(); countdown(); ending()
        case .credits: credits(); ending()
        }
    }

    func pick(_ n: Int) -> [MediaItem] { TemplateBuilder.pick(all, n) }

    /// 本編の前に、短いカットを畳みかける
    func teaser() {
        guard options.targetSeconds == 0 || options.targetSeconds >= 45, all.count >= 16 else { return }
        for item in TemplateBuilder.pick(all, 8) { show(item, beats: 1) }
    }

    static let english = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    static let kanji = ["一月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "十一月", "十二月"]

    func monthTexts(_ month: Int, _ year: Int) -> [String] {
        let en = Self.english[(month - 1).clamped(to: 0...11)]
        switch theme.month {
        case "monthBig": return ["\(month)", en]
        case "monthLine": return ["\(month)月", en.uppercased()]
        case "monthCorner": return ["\(month)", "\(en.uppercased()) \(year)"]
        case "monthVertical": return [Self.kanji[(month - 1).clamped(to: 0...11)]]
        case "monthStamp": return ["\(month)月", String(en.prefix(3)).uppercased()]
        case "monthTape": return ["\(month)月のこと"]
        default: return ["\(month)月"]
        }
    }

    func monthly() {
        let months = groups { ($0.year ?? 0) * 100 + ($0.month ?? 0) }
        let total = capacity(fixed: 9 + Double(months.count) * (theme.usesCards ? 2 : 0.8), limit: 240)
        // 枚数の多い月に偏りすぎないよう、平方根で配分する
        let weights = months.map { sqrt(Double($0.items.count)) }
        let sum = weights.reduce(0, +)
        for (i, g) in months.enumerated() {
            let quota = max(1, Int((Double(total) * weights[i] / max(sum, 1)).rounded()))
            let chosen = TemplateBuilder.pick(g.items, quota)
            let month = g.date.month ?? 1
            markers.append(Marker(frame: frame(cursor), kind: .chapter, name: "\(month)月"))
            let texts = monthTexts(month, g.date.year ?? options.year)
            if theme.usesCards {
                let (s, e) = card(beats(1.8, min: 2))
                title(theme.month, texts, from: s, to: e, onCard: true)
                sequence(chosen)
            } else {
                // 題字は月の最初の1枚に重ねる
                let s = frame(cursor)
                var rest = chosen
                let first = rest.removeFirst()
                let shown = show(first, beats: beats(max(2.4, options.pace.photoSeconds), min: 2))
                title(theme.month, texts, from: s, to: min(shown.end, s + Int(2.8 * Double(fps))))
                sequence(rest)
            }
        }
    }

    func chapters() {
        let days = groups { ($0.year ?? 0) * 10000 + ($0.month ?? 0) * 100 + ($0.day ?? 0) }
        // 日数が多いときは近い日どうしをまとめ、章が細かくなりすぎないようにする
        var merged = days
        while merged.count > 12 {
            guard let i = merged.indices.dropLast().min(by: { merged[$0].items.count + merged[$0 + 1].items.count < merged[$1].items.count + merged[$1 + 1].items.count }) else { break }
            merged[i].items += merged[i + 1].items
            merged.remove(at: i + 1)
        }
        let total = capacity(fixed: 9 + Double(merged.count) * 1.5, limit: 270)
        let sum = merged.map { sqrt(Double($0.items.count)) }.reduce(0, +)
        for (i, g) in merged.enumerated() {
            let quota = max(1, Int((Double(total) * sqrt(Double(g.items.count)) / max(sum, 1)).rounded()))
            let chosen = TemplateBuilder.pick(g.items, quota)
            let day = "\(g.date.month ?? 1)月\(g.date.day ?? 1)日"
            markers.append(Marker(frame: frame(cursor), kind: .chapter, name: "DAY \(i + 1)"))
            let s = frame(cursor)
            if let first = chosen.first {
                let shown = show(first, beats: beats(3.2, min: 4))
                let texts: [String] = switch theme.chapter {
                case "sideBar": ["DAY \(i + 1)", day]
                case "dayPlace": [day, "DAY \(i + 1)"]
                default: ["\(day)", "DAY \(i + 1)"]
                }
                title(theme.chapter, texts, from: s, to: shown.end)
            }
            lastStamp = dateText(g.items[0].createdAt ?? .now)
            sequence(Array(chosen.dropFirst()))
        }
    }

    func collage() {
        let layouts = TemplateBuilder.layouts(vertical: height > width, square: height == width)
        let pageSeconds = options.pace == .slow ? 6.0 : (options.pace == .normal ? 4.2 : 2.6)
        let perPage = Double(layouts.map(\.count).reduce(0, +)) / Double(layouts.count)
        let target = options.targetSeconds > 0 ? options.targetSeconds : (options.picksBest ? 150 : .infinity)
        let limit = target.isFinite ? max(3, Int((target - 9) / pageSeconds * perPage)) : all.count
        var queue = pick(limit)
        while !queue.isEmpty {
            var cells = layouts[layoutTurn % layouts.count]
            if queue.count < cells.count { cells = layouts.filter { $0.count <= queue.count }.max { $0.count < $1.count } ?? [.full] }
            if cells.count == 1 { show(queue.removeFirst(), beats: beats(options.pace.photoSeconds, min: 2)); continue }
            // 大きな枠には横長、小さな枠には残りを割り当てる
            var page = Array(queue.prefix(cells.count))
            queue.removeFirst(cells.count)
            var arranged: [MediaItem] = []
            for cell in cells {
                let want = Double(width) * cell.w / (Double(height) * cell.h)
                let k = page.indices.min { abs(log(page[$0].aspect / want)) < abs(log(page[$1].aspect / want)) }!
                arranged.append(page.remove(at: k))
            }
            stampDate(arranged[0], true, beats: 4)
            showTogether(arranged, cells: cells, beats: beats(pageSeconds, min: 4), stagger: true)
            sound("pop", at: frame(cursor), volume: 0.18)
        }
    }

    func ranking() {
        let count = min(10, all.count)
        let best = all.sorted { score($0) > score($1) }.prefix(count)
        for (i, item) in best.reversed().enumerated() {
            let place = count - i
            markers.append(Marker(frame: frame(cursor), kind: .chapter, name: "第\(place)位"))
            let s = frame(cursor)
            let shown = show(item, beats: beats(place == 1 ? 7 : 4.4, min: 4))
            var name = "ここに名前"
            if let d = item.createdAt { let c = calendar.dateComponents([.month, .day], from: d); name = "\(c.month ?? 1)月\(c.day ?? 1)日" }
            title("rank", ["第\(place)位", name], from: s, to: min(shown.end, s + fps * (place == 1 ? 5 : 3)))
            sound(place == 1 ? "tada" : "impact", at: s, volume: place == 1 ? 0.5 : 0.28)
            if place == 1 { decor.append(Clip(content: .overlay(OverlaySpec("confetti", amount: 0.7)), start: s, duration: shown.duration, name: "紙吹雪")) }
        }
    }

    func oneSecond() {
        let n = max(1, Int((1 / period).rounded()))
        let limit = options.targetSeconds > 0 ? Int(options.targetSeconds - 9) : (options.picksBest ? 366 : .max)
        for item in pick(min(all.count, max(4, limit))) {
            stampDate(item, true, beats: n)
            show(item, beats: n)
        }
    }

    func numbers() {
        let photos = all.filter { $0.kind == .photo }.count, videos = all.filter { $0.kind == .video }.count
        let days = Set(all.compactMap { $0.createdAt.map { calendar.startOfDay(for: $0) } }).count
        let months = Dictionary(grouping: all.compactMap { $0.createdAt.map { calendar.component(.month, from: $0) } }, by: { $0 })
        let busiest = months.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key ?? 1
        var stats: [(String, Double, String)] = [("撮った写真", Double(photos), "枚")]
        if videos > 0 { stats.append(("撮った動画", Double(videos), "本")) }
        stats.append(("カメラを向けた日", Double(days), "日"))
        stats.append(("いちばん撮った月", Double(busiest), "月"))
        let chosen = pick(max(stats.count * 2, capacity(fixed: 9 + Double(stats.count) * 3.6, limit: 90)))
        for (i, stat) in stats.enumerated() {
            markers.append(Marker(frame: frame(cursor), kind: .chapter, name: stat.0))
            let (s, e) = card(beats(3.6, min: 4))
            title("statCount", [stat.0, "{n}", stat.2], from: s, to: e, onCard: true)
            if let k = titles.indices.last, var spec = titles[k].title {
                for j in spec.elements.indices where spec.elements[j].countTo != nil { spec.elements[j].countTo = stat.1; if stat.1 < 13 { spec.elements[j].countDuration = 0.9 } }
                titles[k].title = spec
            }
            let lo = i * chosen.count / stats.count, hi = (i + 1) * chosen.count / stats.count
            sequence(Array(chosen[lo..<hi]))
        }
    }

    func countdown() {
        let best = TemplateBuilder.pick(all, min(10, all.count))
        let count = best.count
        for (i, item) in best.enumerated() {
            let n = count - i
            let s = frame(cursor)
            show(item, beats: beats(3.4, min: 4))
            title("countdown", ["\(n)"], from: s, to: s + fps.base)
            sound("beep", at: s, volume: 0.25)
        }
        cursor += 0
        let s = frame(cursor)
        let e = frame(cursor + beats(7, min: 8))
        main.append(Clip(content: .background(BackgroundSpec(.mesh, RGBA(hex: "#0B0B2A"), RGBA(hex: "#4B1D6B"))), start: s, duration: e - s, name: "夜空"))
        cursor += beats(7, min: 8)
        decor.append(Clip(content: .overlay(OverlaySpec("fireworks", amount: 0.9)), start: s, duration: e - s, name: "花火"))
        title("goldLux", ["Happy New Year", String(options.year + 1)], from: s, to: e)
        sound("tada", at: s, volume: 0.6)
        markers.append(Marker(frame: s, kind: .chapter, name: "新年"))
    }

    func credits() {
        let target = options.targetSeconds > 0 ? options.targetSeconds : 60
        let landscape = width >= height
        let cell = landscape ? UnitRect(0.05, 0.16, 0.5, 0.68) : UnitRect(0.06, 0.05, 0.88, 0.4)
        let n = beats(options.pace.photoSeconds, min: 4)
        let count = max(3, Int((target - MusicPlan.tail) / (Double(n) * period)))
        let photos = pick(min(all.count, count))
        for i in 0..<count {
            var c = clip(photos[i % photos.count], from: frame(cursor), to: frame(cursor + n), cell: cell, framed: false)
            c.motionAmount = 0.35
            main.append(c)
            cursor += n
        }
        var spec = TitlePresets.spec("credits")
        spec.anchorX = landscape ? 0.78 : 0.5
        spec.elements[0].text = options.title
        for i in spec.elements.indices { spec.elements[i].maxWidth = landscape ? 0.36 : 0.8 }
        titles.append(Clip(content: .title(spec), start: 0, duration: frame(cursor), name: "エンドロール"))
    }

    // MARK: 仕上げ

    func addTransitions() {
        let moving: Set<String> = ["pushLeft", "pushUp", "whipLeft", "zoomBlur", "spinZoom", "bounceIn", "coverLeft", "zoomIn"]
        var last = ""
        guard main.count > 1 else { return }
        for i in 1..<main.count {
            let a = main[i - 1], b = main[i]
            guard !hardEdges.contains(a.id), !hardEdges.contains(b.id) else { continue }
            let shorter = min(a.duration, b.duration)
            guard Double(shorter) >= Double(fps) * 0.7 else { continue }
            let isEnding = i == main.count - 1
            guard isEnding || rng.unit() < theme.transitionRate else { continue }
            var id = isEnding ? "dissolve" : theme.transitions.randomElement(using: &rng)!
            if id == last, theme.transitions.count > 1, !isEnding { id = theme.transitions.filter { $0 != last }.randomElement(using: &rng)! }
            last = id
            let base = Catalog.transition(id)?.value ?? 0.5
            let length = min(Int(base * Double(fps)), Int(Double(shorter) * 0.45))
            main[i].transition = TransitionSpec(type: id, duration: max(4, length))
            if moving.contains(id), sounds.last.map({ b.start - $0.start > fps * 3 }) ?? true { sound("whoosh", at: b.start - Int(0.22 * Double(fps)), volume: 0.22) }
        }
    }

    func finish(renderMusic: (MusicStyle, Double) throws -> MediaItem) rethrows -> Project {
        addTransitions()
        let total = main.last?.end ?? 0
        // 締めは黒へ消えるので、地も同じ黒にする（わずかでも色が付いていると、最後に浮いて見える）
        let backdrop = theme.usesCards ? theme.backdrop : BackgroundSpec(.solid, .black)
        var p = Project(name: options.title.isEmpty ? template.name : options.title.replacingOccurrences(of: "\n", with: " "),
                        settings: ProjectSettings(width: width, height: height, fps: fps, background: backdrop))
        p.media = all.filter { used[$0.id] != nil }
        p.tracks = [Track(kind: .video, name: "メイン", clips: main)]
        if !layers.isEmpty { p.tracks.append(Track(kind: .video, name: "重ねる写真", clips: layers)) }
        for o in theme.overlays { decor.append(Clip(content: .overlay(o), start: 0, duration: total, name: Catalog.overlay(o.type)?.label ?? "飾り")) }
        if !decor.isEmpty { p.tracks.append(Track(kind: .video, name: "飾り", clips: decor)) }
        p.tracks.append(Track(kind: .video, name: "題字", clips: titles))

        var bgm: [Clip] = []
        switch options.music {
        case .none: break
        case .builtIn(let id):
            let item = try renderMusic(Music.style(id) ?? Music.styles[0], p.seconds(total))
            p.media.append(item)
            bgm.append(Clip(content: .media(item.id), start: 0, duration: total, name: item.name))
        case .file(let item):
            p.media.append(item)
            var at = 0
            let length = max(1, Int((item.duration * Double(fps)).rounded(.down)))
            while at < total { bgm.append(Clip(content: .media(item.id), start: at, duration: min(length, total - at), name: item.name)); at += length }
        }
        for i in bgm.indices { bgm[i].audio.role = .music; bgm[i].audio.volume = 0.85 }
        if case .file = options.music, let k = bgm.indices.last { bgm[k].audio.fadeOut = min(bgm[k].duration, Int(3 * Double(fps))) }
        p.tracks.append(Track(kind: .audio, name: "BGM", clips: bgm))
        p.tracks.append(Track(kind: .audio, name: "効果音", clips: sounds.filter { $0.start < total }))
        p.markers = markers
        p.relocateOverlaps()
        return p
    }
}
