import Foundation
import KomaCore

/// 作品の内容を、エージェントが読む JSON にする
public enum AgentReport {
    public struct Scope: Sendable {
        /// 見る範囲（秒）
        public var range: ClosedRange<Double>?
        /// クリップと素材の明細を省く
        public var isSummary = false
        public init() {}
    }

    private static func round(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }

    public static func project(_ p: Project, scope: Scope = .init()) -> [String: Any] {
        var out: [String: Any] = [
            "name": p.name, "width": p.settings.width, "height": p.settings.height, "fps": p.fps.description, "duration": round(p.seconds(p.duration)), "frames": p.duration,
            "revision": p.workStamp, "magnetic_main": p.isMagnetic, "master_volume": p.masterVolume,
            "issues": issues(p),
        ]
        out["tracks"] = p.tracks.enumerated().map { i, t -> [String: Any] in
            var row: [String: Any] = ["index": i, "id": t.id.uuidString, "name": t.name, "kind": t.kind.rawValue, "clip_count": t.clips.count]
            if i == p.mainIndex { row["main"] = true }
            if t.isMuted { row["muted"] = true }
            if t.isHidden { row["hidden"] = true }
            if t.isLocked { row["locked"] = true }
            if t.volume != 1 { row["volume"] = t.volume }
            if !scope.isSummary { row["clips"] = t.clips.filter { c in scope.range.map { p.seconds(c.end) > $0.lowerBound && p.seconds(c.start) < $0.upperBound } ?? true }.map { clip($0, in: p) } }
            return row
        }
        out["media_count"] = p.media.count
        if !scope.isSummary {
            let used = p.allUsedMedia
            out["media"] = p.media.map { media($0, isUsed: used.contains($0.id)) }
            out["markers"] = p.markers.filter { m in scope.range.map { $0.contains(p.seconds(m.frame)) } ?? true }.map { ["at": round(p.seconds($0.frame)), "kind": $0.kind.rawValue, "name": $0.name] as [String: Any] }
        }
        if let bank = p.sequenceBank, !bank.isEmpty { out["sequences"] = p.sequences.map { ["id": $0.id.uuidString, "name": $0.name, "active": $0.id == p.activeSequence.id] as [String: Any] } }
        return out
    }

    public static func clip(_ c: Clip, in p: Project) -> [String: Any] {
        var out: [String: Any] = ["id": c.id.uuidString, "name": c.name, "start": round(p.seconds(c.start)), "end": round(p.seconds(c.end)), "frames": [c.start, c.end]]
        switch c.content {
        case .media(let id):
            let m = p.media(id)
            out["type"] = m?.kind.rawValue ?? "media"; out["media"] = id.uuidString
            if let m, m.kind != .photo { out["source"] = [round(c.sourceStart), round(c.sourceStart + c.sourceLength(fps: p.fps))] }
        case .title(let t): out["type"] = "title"; out["preset"] = t.presetID; out["text"] = t.texts
        case .sequence(let id): out["type"] = "sequence"; out["sequence"] = id.uuidString
        case .placeholder(let s): out["type"] = "placeholder"; out["text"] = [s]
        case .background(let b): out["type"] = "background"; out["style"] = b.style.rawValue
        case .overlay(let o): out["type"] = "overlay"; out["style"] = o.type
        case .graphic(let g): out["type"] = "graphic"; out["style"] = g.kind.rawValue
        case .scene: out["type"] = "scene"
        case .adjustment: out["type"] = "adjustment"
        }
        if !c.isEnabled { out["disabled"] = true }
        if c.speed != 1 { out["speed"] = round(c.speed) }
        if c.isReversed { out["reversed"] = true }
        if c.isFrozen { out["frozen"] = true }
        if let t = c.transition { out["transition"] = ["id": t.type, "duration": round(p.seconds(t.duration))] as [String: Any] }
        if let f = c.filterID { out["filter"] = f }
        if let f = c.film { out["film"] = f.stock }
        if !c.effects.isEmpty { out["effects"] = c.effects.map(\.type) }
        if !c.keyframes.isEmpty { out["keyframes"] = c.keyframes.keys.sorted() }
        if c.audio.isMuted { out["muted"] = true } else if c.audio.volume != 1 { out["volume"] = round(c.audio.volume) }
        if let s = c.speaker { out["speaker"] = s }
        return out
    }

    /// set で書ける項目名そのままの、クリップの全設定
    public static func fields(_ ref: String, in p: Project) throws -> [String: Any] {
        let c = try find(ref, in: p)
        return ["summary": clip(c, in: p), "track": p.locate(c.id)!.track, "fields": try AgentFields.json(c), "not_settable": AgentFields.reserved]
    }
    public static func find(_ ref: String, in p: Project) throws -> Clip {
        let key = ref.uppercased(), all = p.tracks.flatMap(\.clips).filter { key.count >= 4 && $0.id.uuidString.hasPrefix(key) }
        guard all.count == 1 else { throw AgentFailure("unknown_clip", all.isEmpty ? "クリップ「\(ref)」がありません。" : "「\(ref)」で始まるクリップが \(all.count) 個あります。", hint: "inspect の id を渡してください。") }
        return all[0]
    }

    public static func media(_ m: MediaItem, isUsed: Bool) -> [String: Any] {
        var out: [String: Any] = ["id": m.id.uuidString, "name": m.name, "kind": m.kind.rawValue, "path": m.path, "used": isUsed]
        if m.kind != .photo { out["duration"] = round(m.duration); out["has_audio"] = m.hasAudio }
        if m.kind != .audio { out["width"] = m.width; out["height"] = m.height }
        if m.isMissing { out["missing"] = true }
        if m.hasUseRange { out["use_range"] = [round(m.useRange.lowerBound), round(m.useRange.upperBound)] }
        if let h = m.highlight { out["highlight"] = round(h) }
        if let s = m.score { out["score"] = round(s) }
        if let b = m.beatMap { out["bpm"] = round(b.bpm) }
        if let b = m.bin { out["bin"] = b }
        return out
    }

    /// 書き出す前に気づきたいこと
    public static func issues(_ p: Project) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func add(_ code: String, _ message: String, _ extra: [String: Any] = [:]) { out.append(["code": code, "message": message].merging(extra) { a, _ in a }) }
        if p.duration == 0 { add("empty", "クリップがありません。"); return out }
        let used = p.allUsedMedia
        for m in p.media where used.contains(m.id) && m.isMissing { add("missing_media", "素材のファイルがありません: \(m.path)", ["media": m.id.uuidString]) }
        for (i, t) in p.tracks.enumerated() where t.kind == .video && !t.isHidden { for c in t.clips where c.isPlaceholder { add("placeholder", "空き枠のままです。", ["clip": c.id.uuidString, "track": i, "at": round(p.seconds(c.start))]) } }
        // どの映像トラックにも絵がない区間
        var cursor = 0
        func gap(_ to: Int) { if to > cursor { add("empty_picture", "映像のない区間があります。", ["start": round(p.seconds(cursor)), "end": round(p.seconds(to))]) } }
        let shown = p.tracks.filter { $0.kind == .video && !$0.isHidden }.flatMap(\.clips).filter { c in
            guard c.isEnabled else { return false }
            switch c.content { case .title, .overlay, .adjustment, .graphic: return false; default: return true }
        }.sorted { $0.start < $1.start }
        for c in shown { gap(c.start); cursor = max(cursor, c.end) }
        gap(p.duration)
        return out
    }

    // MARK: 部品の一覧

    public static let catalogs: [(name: String, note: String, rows: () -> [[String: Any]])] = {
        func entries(_ list: [CatalogEntry], _ value: String) -> [[String: Any]] { list.map { ["id": $0.id, "label": $0.label, "category": $0.category, value: $0.value] } }
        func plain<T>(_ list: [T], _ id: (T) -> String, _ label: (T) -> String) -> [[String: Any]] { list.map { ["id": id($0), "label": label($0)] } }
        return [
            ("templates", "koma-cli auto に渡すテンプレート", { ProjectTemplates.all.map { ["id": $0.id, "label": $0.name, "category": $0.category, "aspect": $0.aspect.rawValue, "note": $0.summary] } }),
            ("themes", "koma-cli auto --theme に渡す見た目", { plain(Themes.all, \.id, \.name) }),
            ("titles", "title と subtitles の preset。texts は初期の文字で、数が欄の数", { TitlePresets.all.map { ["id": $0.id, "label": $0.label, "category": $0.category, "duration": $0.seconds, "texts": $0.spec.texts] } }),
            ("transitions", "transition の id", { entries(Catalog.transitions, "duration") }),
            ("effects", "effect の id", { entries(Catalog.effects, "amount") }),
            ("filters", "filter の id", { Filters.all.map { ["id": $0.id, "label": $0.label, "category": $0.category] } }),
            ("films", "film の id", { Films.all.map { ["id": $0.id, "label": $0.label, "category": $0.group, "note": $0.note] } }),
            ("overlays", "overlay の id", { entries(Catalog.overlays, "amount") }),
            ("backgrounds", "background の style", { plain(BackgroundSpec.Style.allCases, \.rawValue, \.label) }),
            ("graphics", "graphic の kind", { plain(GraphicSpec.Kind.allCases.filter { $0 != .path }, \.rawValue, \.label) }),
            ("music", "music の id", { Music.styles.map { ["id": $0.id, "label": $0.name, "note": $0.mood, "bpm": $0.bpm] } }),
            ("sounds", "sound の id", { entries(SoundEffects.all, "duration") }),
            ("properties", "keyframe の property", { plain(AnimProperty.allCases, \.rawValue, \.label) }),
            ("easings", "keyframe の easing", { plain(Easing.allCases, \.rawValue, \.label) }),
            ("aspects", "canvas と new の aspect", { AspectPreset.allCases.map { ["id": $0.rawValue, "label": $0.label, "width": $0.size.0, "height": $0.size.1] } }),
            ("animations", "set の animIn・animOut・animLoop に入れる type", { entries(Catalog.textAnim + Catalog.animLoop, "amount") }),
            ("motions", "set の motion", { plain(MotionPreset.allCases, \.rawValue, \.label) }),
            ("fits", "set の fit", { plain(FitMode.allCases, \.rawValue, \.label) }),
            ("blends", "set の blend", { plain(BlendMode.allCases, \.rawValue, \.label) }),
            ("roles", "set の audio.role", { plain(AudioRole.allCases, \.rawValue, \.label) }),
            ("fonts", "題字の font", { FontCatalog.all.map { ["id": $0.id, "label": $0.label, "category": $0.group] } }),
        ]
    }()

    public static func schema(_ only: String? = nil) throws -> [[String: Any]] {
        if let only, AgentOperation.named(only) == nil { throw AgentFailure("unknown_op", "「\(only)」という操作はありません。", hint: "使える操作: " + AgentOperation.all.map(\.name).joined(separator: " ")) }
        return AgentOperation.all.filter { only == nil || $0.name == only }.map { o in
            ["op": o.name, "summary": o.summary, "args": o.fields.map { ["name": $0.name, "type": $0.kind.rawValue, "required": $0.isRequired, "note": $0.note] as [String: Any] }]
        }
    }
}
