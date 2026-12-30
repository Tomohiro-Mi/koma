import Foundation
import KomaCore

/// エージェントに返す失敗。code は機械が分岐に使い、hint は次に試すことを伝える。
public struct AgentFailure: LocalizedError, Codable, Equatable, Sendable {
    public var code: String
    public var message: String
    public var hint: String?
    /// 何番目の操作で止まったか（0 から）
    public var op: Int?
    public init(_ code: String, _ message: String, hint: String? = nil, op: Int? = nil) {
        self.code = code; self.message = message; self.hint = hint; self.op = op
    }
    public var errorDescription: String? { message }
}

/// 読み込みを済ませた操作の一式。起動中の Koma へもこの形で渡す。
public struct AgentBatch: Codable, Sendable {
    /// 操作の配列（JSON）
    public var ops: Data
    /// 絶対パスごとの、読み込んだ素材
    public var media: [String: [MediaItem]]
}

// MARK: - 操作の定義

/// 受け付ける操作と引数。検査と `agent schema` の両方がこの表を使う。
public struct AgentOperation: Sendable {
    public enum Kind: String, Sendable { case text, number, flag, time, clip, clips, track, media, list, values }
    public struct Field: Sendable {
        public let name: String, kind: Kind, isRequired: Bool, note: String
    }
    public let name: String, summary: String, fields: [Field]

    /// "name:kind! 説明"。! は必須。
    init(_ name: String, _ summary: String, _ fields: [String]) {
        self.name = name; self.summary = summary
        self.fields = fields.map { line in
            let head = line.prefix { $0 != " " }, parts = head.split(separator: ":")
            let isRequired = parts[1].hasSuffix("!")
            return Field(name: String(parts[0]), kind: Kind(rawValue: String(parts[1].filter { $0 != "!" }))!, isRequired: isRequired,
                         note: String(line.dropFirst(head.count + 1)))
        }
    }

    public static func named(_ name: String) -> AgentOperation? { all.first { $0.name == name } }
    public static let all: [AgentOperation] = [
        // 素材と部品を置く
        .init("import", "素材を棚に加える。フォルダーも可。同じファイルは二重に入れない", ["path:text! ファイルかフォルダー"]),
        .init("remove_media", "素材を棚から外す。使っているクリップも消える", ["media:media! 素材"]),
        .init("add", "素材をクリップとして置く。media か path のどちらかを渡す", [
            "media:media 棚にある素材", "path:text まだ棚にないファイル", "at:time 置く時刻。省くと映像はメインの最後、音は先頭", "track:track 省くと映像はメイン、音は空いた音声トラック",
            "from:time 素材の使い始め", "to:time 素材の使い終わり", "duration:time 長さ。写真は既定 3 秒", "volume:number 音量（1 が元の大きさ）"]),
        .init("title", "題字を置く", ["preset:text! catalog titles の id", "text:list 文字。行や欄が複数なら配列", "at:time! 時刻", "duration:time 長さ", "track:track トラック"]),
        .init("subtitles", "字幕をまとめて新しいトラックに置く。cues か srt のどちらかを渡す", [
            "cues:list [{\"start\":0,\"end\":1.5,\"text\":\"…\"}]。時刻は作品の秒", "srt:text SRT ファイル", "preset:text 題字の id。既定は caption", "language:text ja など"]),
        .init("background", "単色や模様の背景を置く", ["style:text! catalog backgrounds の id", "color:text #RRGGBB", "color2:text 2 色目", "at:time! 時刻", "duration:time 長さ。既定 3 秒", "track:track 省くとメイン"]),
        .init("overlay", "光や紙吹雪などの飾りを重ねる", ["id:text! catalog overlays の id", "at:time! 時刻", "duration:time 長さ。既定 5 秒", "amount:number 強さ", "track:track トラック"]),
        .init("graphic", "動く図形を置く", ["kind:text! catalog graphics の id", "at:time! 時刻", "duration:time 長さ。既定 4 秒", "track:track トラック"]),
        .init("adjustment", "下の映像すべてに色や効果をかける調整レイヤーを置く", ["at:time! 時刻", "duration:time 長さ。既定 5 秒", "track:track トラック"]),
        .init("music", "内蔵 BGM を作品の長さに合わせて作る。前の内蔵 BGM は置き換える", ["id:text! catalog music の id", "volume:number 音量。既定 0.8", "duration:time 長さ。省くとメインの長さ"]),
        .init("sound", "内蔵の効果音を置く", ["id:text! catalog sounds の id", "at:time! 時刻", "volume:number 音量"]),
        // 切る・動かす
        .init("split", "クリップを分ける。後ろ半分が新しいクリップになる", ["clip:clip! クリップ", "at:time! 時刻"]),
        .init("trim", "端を動かす。素材の端より外へは伸びない", ["clip:clip! クリップ", "start:time 新しい始まり", "end:time 新しい終わり", "duration:time 新しい長さ。end の代わりに使う"]),
        .init("move", "クリップを動かす。メインの中では、いちばん近い境目に並べ替える", ["clip:clip! クリップ", "to:time 新しい始まり", "track:track 移す先"]),
        .init("slip", "長さと位置を変えず、使う場面だけをずらす", ["clip:clip! クリップ", "by:time! ずらす量。負の値も可"]),
        .init("speed", "速さを変える。長さも変わる", ["clip:clip! クリップ", "value:number! 倍率（0.05〜20）"]),
        .init("keep", "素材の指定した区間だけを残して詰める。無音カットに使う", ["clip:clip! クリップ", "ranges:list! 素材の秒で [[0.5,2.1],[3,4.2]]"]),
        .init("freeze", "指定した時刻のコマで絵を止めて差し込む", ["clip:clip! 動画のクリップ", "at:time! 時刻", "duration:time 長さ。既定 2 秒"]),
        .init("delete", "クリップを消す", ["clips:clips! クリップの配列", "ripple:flag 空いた所を詰める（メインは常に詰まる）"]),
        .init("cut_range", "全トラックから時間の範囲を取り除く", ["start:time! 始まり", "end:time! 終わり", "ripple:flag 詰めるか。既定 true"]),
        .init("duplicate", "クリップを複製してすぐ後ろに置く", ["clips:clips! クリップの配列"]),
        .init("replace", "長さや効果を残して素材だけを差し替える。media か path を渡す", ["clip:clip! クリップ", "media:media 棚にある素材", "path:text まだ棚にないファイル"]),
        .init("detach_audio", "動画の音を音声トラックへ切り離す", ["clip:clip! 音のある動画のクリップ"]),
        // 見た目と音
        .init("text", "題字や字幕の文字を変える", ["clip:clip! 題字のクリップ", "text:list! 文字。欄が複数なら配列"]),
        .init("transition", "直前のクリップとの切り替え。id を none にすると外す", ["clip:clip! 後ろ側のクリップ", "id:text! catalog transitions の id", "duration:time 長さ"]),
        .init("filter", "色のフィルター。none で外す", ["clips:clips! クリップの配列", "id:text! catalog filters の id", "amount:number 強さ 0〜1"]),
        .init("film", "フィルムの質感。none で外す", ["clips:clips! クリップの配列", "id:text! catalog films の id"]),
        .init("effect", "エフェクトを足す。同じ種類があれば強さを変える", ["clips:clips! クリップの配列", "id:text! catalog effects の id", "amount:number 強さ 0〜1", "remove:flag true で外す"]),
        .init("keyframe", "値の時間変化を打つ", ["clip:clip! クリップ", "property:text! catalog properties の id", "at:time! 作品の時刻", "value:number 値", "easing:text catalog easings の id", "remove:flag true でその時刻のキーを消す"]),
        .init("set", "クリップの細かな設定を変える。項目は inspect --clip で見える名前を . でつなぐ", ["clips:clips! クリップの配列", "values:values! {\"color.exposure\":0.2,\"audio.volume\":0.5}"]),
        // 作品全体
        .init("marker", "マーカーを置く", ["at:time! 時刻", "name:text 名前", "kind:text note か chapter"]),
        .init("remove_marker", "指定した時刻のマーカーを消す", ["at:time! 時刻"]),
        .init("add_track", "トラックを足す", ["kind:text! video か audio", "name:text 名前"]),
        .init("track", "トラックの設定を変える", ["track:track! トラック", "name:text 名前", "muted:flag 消音", "hidden:flag 隠す", "locked:flag 鍵", "volume:number 音量"]),
        .init("remove_track", "トラックを中身ごと消す（メインは消せない）", ["track:track! トラック"]),
        .init("canvas", "画面の大きさとコマ数を変える", ["aspect:text catalog aspects の id", "width:number 幅", "height:number 高さ", "fps:text 30 や 23.976"]),
        .init("rename", "作品の名前を変える", ["name:text! 名前"]),
        .init("master", "作品全体の音量を変える", ["volume:number! 0〜2"]),
    ]
    /// どの操作にも付けられる名前。後の操作から "$名前" で指せる。
    static let label = "as"
}

// MARK: - 下ごしらえ

public enum AgentEdit {
    public static let maximum = 2000

    /// JSON の形と引数を確かめ、使うファイルを読み込む。作品にはまだ触れない。
    public static func prepare(_ data: Data, base: URL, analyze: Bool = false) async throws -> AgentBatch {
        var ops = try parse(data), files: [String: Int] = [:]
        for i in ops.indices {
            for key in ["path", "srt"] {
                guard let raw = ops[i][key] as? String else { continue }
                guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { throw AgentFailure("invalid_argument", "「\(key)」が空です。", op: i) }
                let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, relativeTo: base).standardizedFileURL
                guard FileManager.default.fileExists(atPath: url.path) else { throw AgentFailure("file_not_found", "ファイルがありません: \(url.path)", op: i) }
                if key == "path" { ops[i][key] = url.path; files[url.path] = files[url.path] ?? i; continue }
                guard ops[i]["cues"] == nil else { throw AgentFailure("invalid_argument", "cues と srt はどちらか一方を渡してください。", op: i) }
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw AgentFailure("unreadable_file", "SRT を UTF-8 の文字として読めません: \(url.path)", op: i) }
                let cues = SubRip.parse(text)
                guard !cues.isEmpty else { throw AgentFailure("unreadable_file", "SRT に字幕がありません: \(url.path)", op: i) }
                ops[i]["srt"] = nil
                ops[i]["cues"] = cues.map { ["start": $0.start, "end": $0.end, "text": $0.text] as [String: Any] }
            }
        }
        var media: [String: [MediaItem]] = [:]
        for (path, i) in files.sorted(by: { $0.value < $1.value }) {
            let found = await MediaImporter.load([URL(fileURLWithPath: path)])
            guard found.failed.isEmpty, !found.items.isEmpty else {
                throw AgentFailure("unreadable_media", found.items.isEmpty && found.failed.isEmpty ? "読み込める写真・動画・音がありません: \(path)" : "読み込めないファイルがあります: \(found.failed.joined(separator: "、"))",
                                   hint: "Finder で開けるか確かめ、必要なら変換してから渡してください。", op: i)
            }
            var items = found.items
            if analyze { for k in items.indices { items[k] = await Analyzer.analyze(items[k]) } }
            media[path] = items
        }
        return AgentBatch(ops: try JSONSerialization.data(withJSONObject: ops), media: media)
    }

    static func parse(_ data: Data) throws -> [[String: Any]] {
        let hint = "[{\"op\":\"title\",\"preset\":\"caption\",\"text\":\"こんにちは\",\"at\":0}] の形で渡してください。一覧は koma-cli agent schema で見られます。"
        let root: Any
        do { root = try JSONSerialization.jsonObject(with: data) } catch {
            throw AgentFailure("invalid_json", "操作の JSON を読めません。\((error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription)", hint: hint)
        }
        let list = (root as? [String: Any]).map { $0["ops"] ?? [$0] } ?? root
        guard let ops = list as? [[String: Any]], !ops.isEmpty else { throw AgentFailure("invalid_json", "操作が 1 つもありません。", hint: hint) }
        guard ops.count <= maximum else { throw AgentFailure("too_many_ops", "1 回に渡せる操作は \(maximum) 件までです。") }
        for (i, op) in ops.enumerated() {
            guard let name = op["op"] as? String, let spec = AgentOperation.named(name) else {
                throw AgentFailure("unknown_op", "「\(op["op"] as? String ?? "（op なし）")」という操作はありません。", hint: "使える操作: " + AgentOperation.all.map(\.name).joined(separator: " "), op: i)
            }
            let known = Set(spec.fields.map(\.name) + ["op", AgentOperation.label])
            if let extra = op.keys.filter({ !known.contains($0) }).min() {
                throw AgentFailure("unknown_argument", "\(name) に「\(extra)」はありません。", hint: "使える引数: " + spec.fields.map(\.name).joined(separator: " "), op: i)
            }
            for f in spec.fields {
                guard let v = op[f.name], !(v is NSNull) else {
                    if f.isRequired { throw AgentFailure("missing_argument", "\(name) には「\(f.name)」が必要です。\(f.note)", op: i) }
                    continue
                }
                guard accepts(v, f.kind) else { throw AgentFailure("invalid_argument", "\(name) の「\(f.name)」の形が違います。\(f.kind.rawValue): \(f.note)", op: i) }
            }
        }
        return ops
    }
    private static func isFlag(_ v: Any) -> Bool { (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }
    private static func accepts(_ v: Any, _ kind: AgentOperation.Kind) -> Bool {
        switch kind {
        case .text, .media, .clip: v is String
        case .number: v is NSNumber && !isFlag(v)
        case .flag: isFlag(v)
        case .time, .track: v is String || v is NSNumber && !isFlag(v)
        case .clips: v is String || v is [String]
        case .list: v is String || v is [Any]
        case .values: (v as? [String: Any])?.isEmpty == false
        }
    }

    // MARK: 適用

    public struct Outcome: Sendable {
        public var project: Project
        /// 操作ごとの結果（JSON）
        public var steps: Data
    }

    /// すべての操作を順に当てる。1 つでも失敗したら、何も変えずに投げる。
    public static func apply(_ batch: AgentBatch, to project: Project) throws -> Outcome {
        var run = AgentRun(project: project, media: batch.media), steps: [[String: Any]] = []
        for (i, op) in try parse(batch.ops).enumerated() {
            let before = run.project
            run.made = []; run.notes = []
            do { try run.perform(op) }
            catch var e as AgentFailure { e.op = i; throw e }
            catch { throw AgentFailure("rejected", error.localizedDescription, op: i) }
            if let name = op[AgentOperation.label] as? String {
                guard !name.isEmpty, !name.contains("."), !run.made.isEmpty else { throw AgentFailure("invalid_argument", "この操作には as を付けられません。クリップを作る操作に、. を含まない名前を付けてください。", op: i) }
                run.labels[name] = run.made[0]
            }
            if run.project == before { run.notes.append("何も変わりませんでした。") }
            var step: [String: Any] = ["op": op["op"]!]
            if !run.made.isEmpty { step["clips"] = run.made.map(\.uuidString) }
            if !run.notes.isEmpty { step["notes"] = run.notes }
            steps.append(step)
        }
        let p = run.project
        let known = Set(p.media.map(\.id))
        for c in p.tracks.flatMap(\.clips) { if let m = c.mediaID, !known.contains(m) { throw AgentFailure("rejected", "クリップ「\(c.name)」が、棚にない素材を指しています。") } }
        // 保存して開き直せる内容だけを通す
        do { _ = try ProjectFile.decode(ProjectFile.encode(p)) } catch { throw AgentFailure("rejected", "保存できない値が含まれています。\(error.localizedDescription)", hint: "大きすぎる数や、0 以下の長さがないか確かめてください。") }
        return Outcome(project: p, steps: try JSONSerialization.data(withJSONObject: steps))
    }
}

// MARK: - 実行

private struct AgentRun {
    var project: Project
    let media: [String: [MediaItem]]
    var labels: [String: UUID] = [:]
    var made: [UUID] = []
    var notes: [String] = []

    init(project: Project, media: [String: [MediaItem]]) { self.project = project; self.media = media }

    // MARK: 引数を読む

    private func text(_ o: [String: Any], _ k: String) -> String? { o[k] as? String }
    private func number(_ o: [String: Any], _ k: String, in range: ClosedRange<Double> = -1e6...1e6) throws -> Double? {
        guard let v = (o[k] as? NSNumber)?.doubleValue else { return nil }
        guard range.contains(v) else { throw AgentFailure("out_of_range", "「\(k)」は \(range.lowerBound.formatted())〜\(range.upperBound.formatted()) で指定してください。") }
        return v
    }
    private func texts(_ v: Any?) throws -> [String]? {
        guard let v else { return nil }
        if let s = v as? String { return [s] }
        guard let list = v as? [String] else { throw AgentFailure("invalid_argument", "text には文字か、文字の配列を渡してください。") }
        return list
    }
    /// 秒。数は秒、"12f" はコマ、"1:02.5" は分と秒、"00:00:03:12" はタイムコード、"$名前.end" はクリップの端、"end" は作品の終わり。
    private func seconds(_ o: [String: Any], _ k: String, signed: Bool = false) throws -> Double? {
        guard let v = o[k], !(v is NSNull) else { return nil }
        var value: Double?
        if let n = v as? NSNumber { value = n.doubleValue }
        else if let raw = v as? String { value = try Self.seconds(raw, in: self) }
        guard let t = value, t.isFinite, abs(t) <= 1e6, signed || t >= 0 else {
            throw AgentFailure("invalid_time", "「\(k)」の時刻「\(v)」を読めません。", hint: "秒の数、\"90f\"（コマ）、\"1:02.5\"、\"00:00:03:12\"、\"<クリップ>.start\"、\"<クリップ>.end\"、\"end\" が使えます。")
        }
        return t
    }
    private static func seconds(_ raw: String, in run: AgentRun) throws -> Double? {
        let s = raw.trimmingCharacters(in: .whitespaces), p = run.project
        if s == "end" { return p.seconds(p.duration) }
        for (suffix, edge) in [(".start", \Clip.start), (".end", \Clip.end)] where s.hasSuffix(suffix) {
            return p.seconds(try run.clip(String(s.dropLast(suffix.count)))[keyPath: edge])
        }
        if s.hasSuffix("f") { return Int(s.dropLast()).map(p.seconds) }
        if !s.contains(":") { return Double(s.hasSuffix("s") ? String(s.dropLast()) : s) }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 4 { return Timecode.parse(s, fps: p.fps).map(p.seconds) }
        let numbers = parts.compactMap { Double($0) }
        guard numbers.count == parts.count, (2...3).contains(parts.count), numbers.dropFirst().allSatisfy({ (0..<60).contains($0) }), numbers[0] >= 0 else { return nil }
        return numbers.reduce(0) { $0 * 60 + $1 }
    }
    private func frame(_ o: [String: Any], _ k: String) throws -> Int? { try seconds(o, k).map(project.frames) }
    private func length(_ o: [String: Any], _ k: String = "duration", _ fallback: Double) throws -> Int { max(1, project.frames(try seconds(o, k) ?? fallback)) }

    private func clip(_ ref: String) throws -> Clip {
        let all = project.tracks.flatMap(\.clips)
        if ref.hasPrefix("$") {
            guard let id = labels[String(ref.dropFirst())] else { throw AgentFailure("unknown_clip", "「\(ref)」という名前は付けられていません。", hint: "先の操作に \"as\":\"\(ref.dropFirst())\" を付けてください。") }
            guard let c = all.first(where: { $0.id == id }) else { throw AgentFailure("unknown_clip", "「\(ref)」のクリップは、もうありません。") }
            return c
        }
        let key = ref.uppercased(), found = key.count >= 4 ? all.filter { $0.id.uuidString.hasPrefix(key) } : []
        guard found.count == 1 else {
            throw AgentFailure("unknown_clip", found.isEmpty ? "クリップ「\(ref)」がありません。" : "「\(ref)」で始まるクリップが \(found.count) 個あります。", hint: "koma-cli agent inspect の id を渡してください。先頭の 4 文字以上でも指定できます。")
        }
        return found[0]
    }
    private func editable(_ ref: String) throws -> Clip {
        let c = try clip(ref)
        if let l = project.locate(c.id), project.tracks[l.track].isLocked { throw AgentFailure("locked", "トラック「\(project.tracks[l.track].name)」に鍵がかかっています。", hint: "本人が守っている所かもしれません。変えてよいときだけ、track 操作で locked を false にしてください。") }
        return c
    }
    private func clip(_ o: [String: Any]) throws -> Clip { try editable(o["clip"] as! String) }
    private func clips(_ o: [String: Any]) throws -> [Clip] {
        let refs = (o["clips"] as? String).map { [$0] } ?? o["clips"] as! [String]
        guard !refs.isEmpty else { throw AgentFailure("invalid_argument", "clips が空です。") }
        return try refs.map(editable)
    }
    private func track(_ o: [String: Any]) throws -> Int? {
        guard let v = o["track"], !(v is NSNull) else { return nil }
        if let n = v as? NSNumber, project.tracks.indices.contains(n.intValue), Double(n.intValue) == n.doubleValue { return n.intValue }
        if let s = v as? String {
            if s == "main" { return project.mainIndex }
            if let i = project.tracks.firstIndex(where: { $0.id.uuidString == s.uppercased() || $0.name == s }) { return i }
        }
        throw AgentFailure("unknown_track", "トラック「\(v)」がありません。", hint: "inspect の index、id、名前、または \"main\" を渡してください。")
    }
    /// 置き先として使えるトラック
    private func lane(_ o: [String: Any], _ kind: TrackKind) throws -> Int? {
        guard let t = try track(o) else { return nil }
        guard project.tracks[t].kind == kind else { throw AgentFailure("wrong_track", "「\(project.tracks[t].name)」は\(kind == .video ? "音声" : "映像")トラックです。") }
        guard !project.tracks[t].isLocked else { throw AgentFailure("locked", "トラック「\(project.tracks[t].name)」に鍵がかかっています。") }
        return t
    }
    private func item(_ ref: String) throws -> MediaItem {
        let key = ref.uppercased()
        let exact = project.media.filter { $0.id.uuidString == key || $0.path == ref }
        let found = exact.isEmpty ? project.media.filter { $0.name == ref || key.count >= 4 && $0.id.uuidString.hasPrefix(key) } : exact
        guard found.count == 1 else {
            throw AgentFailure("unknown_media", found.isEmpty ? "素材「\(ref)」がありません。" : "「\(ref)」に当てはまる素材が \(found.count) 個あります。", hint: "inspect の media にある id を渡すか、path でファイルを指定してください。")
        }
        return found[0]
    }
    private mutating func bring(_ path: String) throws -> [MediaItem] {
        guard let loaded = media[path] else { throw AgentFailure("file_not_found", "読み込んでいないファイルです: \(path)") }
        return loaded.map { m in
            if let known = project.media.first(where: { $0.path == m.path }) { return known }
            project.media.append(m); return m
        }
    }
    private mutating func source(_ o: [String: Any]) throws -> MediaItem {
        guard (o["media"] == nil) != (o["path"] == nil) else { throw AgentFailure("invalid_argument", "media と path のどちらか一方を渡してください。") }
        if let ref = text(o, "media") { return try item(ref) }
        let found = try bring(text(o, "path")!)
        guard found.count == 1 else { throw AgentFailure("invalid_argument", "フォルダーは 1 つのクリップにできません。", hint: "import で棚に入れてから、1 つずつ add してください。") }
        return found[0]
    }
    private func pick<T>(_ id: String, _ kind: String, _ list: [T], _ key: (T) -> String) throws -> T {
        if let v = list.first(where: { key($0) == id }) { return v }
        throw AgentFailure("unknown_id", "\(kind) に「\(id)」はありません。", hint: "koma-cli agent catalog \(kind) で一覧を見られます。")
    }
    private func color(_ s: String) throws -> RGBA {
        guard let c = Self.rgba(s) else { throw AgentFailure("invalid_argument", "色「\(s)」は #RRGGBB で指定してください。") }
        return c
    }
    static func rgba(_ s: String) -> RGBA? {
        let body = s.dropFirst()
        guard s.hasPrefix("#"), [6, 8].contains(body.count), body.allSatisfy(\.isHexDigit) else { return nil }
        return RGBA(hex: s)
    }

    // MARK: 置く

    private mutating func put(_ c: Clip, _ track: Int?) {
        project.place(c, onTrack: track)
        made.append(c.id)
        guard let l = project.locate(c.id) else { return }
        let now = project.tracks[l.track]
        if let track, l.track != track { notes.append("指定したトラックが埋まっていたので「\(now.name)」（\(l.track)）に置きました。") }
        if now.clips[l.clip].start != c.start { notes.append("メインは隙間を詰めるので、\(seconds(now.clips[l.clip].start)) 秒に置きました。") }
    }
    private func seconds(_ frame: Int) -> String { String(format: "%.3f", project.seconds(frame)) }

    private mutating func add(_ o: [String: Any]) throws {
        let m = try source(o), isAudio = m.kind == .audio
        let at = try frame(o, "at") ?? (isAudio ? 0 : project.mainTrack?.clips.last?.end ?? 0)
        let t = try lane(o, isAudio ? .audio : .video) ?? (isAudio ? nil : project.mainIndex)
        if t == project.mainIndex, !isAudio, project.mainTrack?.isLocked == true { throw AgentFailure("locked", "メインに鍵がかかっています。") }
        var c = project.newClip(for: m, at: at)
        let from = try seconds(o, "from"), to = try seconds(o, "to"), length = try seconds(o, "duration")
        if m.kind == .photo {
            guard from == nil, to == nil else { throw AgentFailure("invalid_argument", "写真に from と to は使えません。duration で長さを決めてください。") }
            if let length { c.duration = max(1, project.frames(length)) }
        } else if from != nil || to != nil || length != nil {
            guard to == nil || length == nil else { throw AgentFailure("invalid_argument", "to と duration は同時に使えません。") }
            let a = from ?? (to == nil ? c.sourceStart : 0), b = to ?? length.map { a + $0 } ?? m.duration
            guard b > a, b <= m.duration + 0.5 / Double(project.fps) else { throw AgentFailure("out_of_range", "素材「\(m.name)」は \(String(format: "%.3f", m.duration)) 秒です。この範囲（\(a)〜\(b) 秒）は使えません。") }
            c.sourceStart = a
            c.duration = max(1, Int(((min(b, m.duration) - a) * Double(project.fps) + 0.001).rounded(.down)))
        }
        if let v = try number(o, "volume", in: 0...10) { c.audio.volume = v }
        put(c, t)
    }

    // MARK: それぞれの操作

    mutating func perform(_ o: [String: Any]) throws {
        switch o["op"] as! String {
        case "import":
            let count = project.media.count
            let items = try bring(text(o, "path")!)
            notes.append("素材 \(items.count) 件（新規 \(project.media.count - count) 件）")
        case "remove_media": try project.removeSources([item(text(o, "media")!).id])
        case "add": try add(o)
        case "title":
            let preset = try pick(text(o, "preset")!, "titles", TitlePresets.all, \.id), words = try texts(o["text"]) ?? []
            let slots = preset.spec.texts.count
            if words.count > slots { throw AgentFailure("invalid_argument", "「\(preset.id)」の文字の欄は \(slots) つです。", hint: "初期の文字: \(preset.spec.texts)") }
            put(Clip(content: .title(TitlePresets.spec(preset.id, words)), start: try frame(o, "at")!, duration: try length(o, "duration", preset.seconds), name: words.first ?? preset.label), try lane(o, .video))
        case "subtitles": try subtitles(o)
        case "background":
            let style = try pick(text(o, "style")!, "backgrounds", BackgroundSpec.Style.allCases, \.rawValue)
            let a = try text(o, "color").map(color) ?? .black, b = try text(o, "color2").map(color)
            put(Clip(content: .background(BackgroundSpec(style, a, b)), start: try frame(o, "at")!, duration: try length(o, "duration", 3), name: style.label), try lane(o, .video) ?? project.mainIndex)
        case "overlay":
            let e = try pick(text(o, "id")!, "overlays", Catalog.overlays, \.id)
            put(Clip(content: .overlay(OverlaySpec(e.id, amount: try number(o, "amount", in: 0...1) ?? e.value)), start: try frame(o, "at")!, duration: try length(o, "duration", 5), name: e.label), try lane(o, .video))
        case "graphic":
            let kind = try pick(text(o, "kind")!, "graphics", GraphicSpec.Kind.allCases, \.rawValue)
            put(GraphicSpec(kind).clip(start: try frame(o, "at")!, duration: try length(o, "duration", 4), fps: project.fps), try lane(o, .video))
        case "adjustment":
            put(Clip(content: .adjustment, start: try frame(o, "at")!, duration: try length(o, "duration", 5), name: "調整レイヤー"), try lane(o, .video))
        case "music":
            let style = try pick(text(o, "id")!, "music", Music.styles, \.id)
            let c = project.addBuiltInMusic(style, seconds: try seconds(o, "duration"), volume: try number(o, "volume", in: 0...10) ?? 0.8)
            made.append(c)
            // 短い作品では、曲だけが後ろに残らないように切る
            if o["duration"] == nil, let end = project.mainTrack?.clips.last?.end, let now = project.clip(c), now.end > end, end > now.start {
                let length = end - now.start, fade = min(length / 2, project.frames(1.5))
                project.update(c) { $0.duration = length; $0.audio.fadeOut = fade }
                notes.append("映像の終わりに合わせて切り、音を絞りました。")
            }
        case "sound":
            let e = try pick(text(o, "id")!, "sounds", SoundEffects.all, \.id)
            guard let m = BuiltInAudio.effect(e.id) else { throw AgentFailure("rejected", "効果音「\(e.id)」を作れませんでした。") }
            let item = project.media.first { $0.path == m.path } ?? m
            if !project.media.contains(where: { $0.id == item.id }) { project.media.append(item) }
            var c = project.newClip(for: item, at: try frame(o, "at")!)
            if let v = try number(o, "volume", in: 0...10) { c.audio.volume = v }
            put(c, nil)

        case "split":
            let c = try clip(o), at = try frame(o, "at")!
            guard let id = project.split(c.id, at: at) else { throw AgentFailure("out_of_range", "\(seconds(at)) 秒は、このクリップの途中（\(seconds(c.start))〜\(seconds(c.end)) 秒）ではありません。") }
            made.append(id)
        case "trim": try trim(o)
        case "move": try move(o)
        case "slip":
            let c = try clip(o)
            guard let m = project.mediaItem(for: c), m.kind != .photo else { throw AgentFailure("wrong_clip", "動画か音のクリップを指定してください。") }
            project.slip(c.id, by: try seconds(o, "by", signed: true)!)
        case "speed":
            let c = try clip(o)
            guard c.mediaID != nil || c.sequenceID != nil, !c.isFrozen else { throw AgentFailure("wrong_clip", "動画か音のクリップを指定してください。") }
            project.setSpeed(c.id, try number(o, "value", in: 0.05...20)!)
        case "keep":
            let c = try clip(o)
            guard let m = project.mediaItem(for: c), m.kind != .photo, !c.isReversed, !c.isFrozen, !c.hasTimeCurve else { throw AgentFailure("wrong_clip", "等速で順再生の、動画か音のクリップを指定してください。") }
            guard let raw = o["ranges"] as? [[Double]], !raw.isEmpty, raw.allSatisfy({ $0.count == 2 && $0[0] >= 0 && $0[1] > $0[0] }), zip(raw, raw.dropFirst()).allSatisfy({ $0[1] <= $1[0] }) else {
                throw AgentFailure("invalid_argument", "ranges は、重ならない [始まり, 終わり] を時刻の順に並べてください。")
            }
            let old = Set(project.tracks.flatMap(\.clips).map(\.id))
            let lo = c.sourceStart, hi = lo + c.sourceLength(fps: project.fps)
            guard raw.contains(where: { min(hi, $0[1]) - max(lo, $0[0]) > 2 / Double(project.fps) }) else { throw AgentFailure("out_of_range", "このクリップが使っている範囲（\(lo)〜\(hi) 秒）と重なりません。") }
            project.keepSourceRanges(c.id, raw.map { $0[0]...$0[1] })
            made = [c.id] + project.tracks.flatMap(\.clips).filter { !old.contains($0.id) }.sorted { $0.start < $1.start }.map(\.id)
        case "freeze":
            let c = try clip(o)
            guard let id = project.freeze(c.id, at: try frame(o, "at")!, seconds: try seconds(o, "duration") ?? 2) else { throw AgentFailure("wrong_clip", "動画のクリップと、その中の時刻を指定してください。") }
            made.append(id)
        case "delete": project.delete(Set(try clips(o).map(\.id)), ripple: o["ripple"] as? Bool ?? false)
        case "cut_range":
            let a = try frame(o, "start")!, b = try frame(o, "end")!, ripple = o["ripple"] as? Bool ?? true
            guard b > a, a < project.duration else { throw AgentFailure("out_of_range", "作品の中の範囲を指定してください。長さは \(seconds(project.duration)) 秒です。") }
            let locked = project.locksBlocking(a..<b, ripple: ripple)
            guard locked.isEmpty else { throw AgentFailure("locked", "鍵のかかったトラックがあります: \(locked.joined(separator: "、"))") }
            project.removeTime(a..<b, ripple: ripple)
        case "duplicate": made = project.duplicate(Set(try clips(o).map(\.id))).compactMap(project.clip).sorted { $0.start < $1.start }.map(\.id)
        case "replace":
            let c = try clip(o), m = try source(o)
            guard let l = project.locate(c.id), (project.tracks[l.track].kind == .audio) == (m.kind == .audio), c.mediaID != nil || c.isPlaceholder else {
                throw AgentFailure("wrong_clip", "素材か空き枠のクリップに、同じ種類（映像か音）の素材を指定してください。")
            }
            project.replaceMedia(c.id, with: m)
        case "detach_audio":
            guard let id = project.detachAudio(try clip(o).id) else { throw AgentFailure("wrong_clip", "音のある動画のクリップを指定してください。") }
            made.append(id)

        case "text":
            let c = try clip(o), words = try texts(o["text"])!
            guard let t = c.title else { throw AgentFailure("wrong_clip", "題字か字幕のクリップを指定してください。") }
            guard words.count <= t.texts.count else { throw AgentFailure("invalid_argument", "この題字の文字の欄は \(t.texts.count) つです。", hint: "いまの文字: \(t.texts)") }
            // 渡さなかった欄は元のまま残る
            project.update(c.id) { $0.title = t.withTexts(words); if $0.isCaption || $0.name == t.texts.first { $0.name = words.first ?? $0.name } }
        case "transition":
            let c = try clip(o), id = text(o, "id")!
            if id == "none" { project.update(c.id) { $0.transition = nil }; return }
            let e = try pick(id, "transitions", Catalog.transitions, \.id)
            guard project.previousAdjacent(c.id) != nil else { throw AgentFailure("wrong_clip", "直前に、隙間なく並んだクリップがありません。", hint: "切り替えは、後ろ側のクリップに付けます。") }
            let d = try length(o, "duration", e.value)
            project.update(c.id) { $0.transition = TransitionSpec(type: id, duration: max(2, d)) }
        case "filter":
            let id = text(o, "id")!, targets = try clips(o), amount = try number(o, "amount", in: 0...1) ?? 1
            if id != "none" { _ = try pick(id, "filters", Filters.all, \.id) }
            project.update(Set(targets.map(\.id))) { $0.filterID = id == "none" ? nil : id; $0.filterAmount = amount }
        case "film":
            let id = text(o, "id")!, targets = try clips(o)
            let look = id == "none" ? nil : FilmLook(try pick(id, "films", Films.all, \.id))
            project.update(Set(targets.map(\.id))) { $0.film = look }
        case "effect":
            let e = try pick(text(o, "id")!, "effects", Catalog.effects, \.id), targets = try clips(o), amount = try number(o, "amount", in: 0...1)
            let removes = o["remove"] as? Bool ?? false
            project.update(Set(targets.map(\.id))) { c in
                if removes { c.effects.removeAll { $0.type == e.id } }
                else if let i = c.effects.firstIndex(where: { $0.type == e.id }) { if let amount { c.effects[i].amount = amount; c.effects[i].keyframes = nil } }
                else { c.effects.append(EffectInstance(type: e.id, amount: amount ?? e.value)) }
            }
        case "keyframe":
            let c = try clip(o), property = try pick(text(o, "property")!, "properties", AnimProperty.allCases, \.rawValue), at = try frame(o, "at")! - c.start
            guard (0...c.duration).contains(at) else { throw AgentFailure("out_of_range", "at は、このクリップの中（\(seconds(c.start))〜\(seconds(c.end)) 秒）で指定してください。") }
            if o["remove"] as? Bool == true { project.update(c.id) { $0.removeKeyframe(property, at: at) }; return }
            guard let v = try number(o, "value") else { throw AgentFailure("missing_argument", "keyframe には value が必要です。") }
            let easing = try text(o, "easing").map { try pick($0, "easings", Easing.allCases, \.rawValue) } ?? .easeInOut
            project.update(c.id) { $0.removeKeyframe(property, at: at); $0.setKeyframe(property, at: at, value: v, easing: easing) }
        case "set":
            for c in try clips(o) { let changed = try AgentFields.set(o["values"] as! [String: Any], on: c); project.update(c.id) { $0 = changed } }

        case "marker":
            let kind = try text(o, "kind").map { try pick($0, "markers", [Marker.Kind.note, .chapter], \.rawValue) } ?? .note
            project.markers.append(Marker(frame: try frame(o, "at")!, kind: kind, name: text(o, "name") ?? ""))
            project.markers.sort { $0.frame < $1.frame }
        case "remove_marker":
            let at = try frame(o, "at")!
            guard project.markers.contains(where: { $0.frame == at }) else { throw AgentFailure("out_of_range", "\(seconds(at)) 秒にマーカーはありません。") }
            project.markers.removeAll { $0.frame == at }
        case "add_track":
            guard let kind = TrackKind(rawValue: text(o, "kind")!) else { throw AgentFailure("invalid_argument", "kind は video か audio です。") }
            let i = project.addTrack(kind, name: text(o, "name"))
            notes.append("index \(i)「\(project.tracks[i].name)」")
        case "track":
            let t = try track(o)!
            if let v = text(o, "name") { project.tracks[t].name = v }
            if let v = o["muted"] as? Bool { project.tracks[t].isMuted = v }
            if let v = o["hidden"] as? Bool { project.tracks[t].isHidden = v }
            if let v = o["locked"] as? Bool { project.tracks[t].isLocked = v }
            if let v = try number(o, "volume", in: 0...10) { project.tracks[t].volume = v }
        case "remove_track":
            let t = try track(o)!
            guard t != project.mainIndex else { throw AgentFailure("wrong_track", "メインは消せません。") }
            guard !project.tracks[t].isLocked else { throw AgentFailure("locked", "トラック「\(project.tracks[t].name)」に鍵がかかっています。") }
            project.removeTrack(project.tracks[t].id)
        case "canvas": try canvas(o)
        case "rename":
            let name = text(o, "name")!.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw AgentFailure("invalid_argument", "名前が空です。") }
            project.name = name
        case "master": project.masterVolume = try number(o, "volume", in: 0...2)!
        default: throw AgentFailure("unknown_op", "未対応の操作です。")
        }
    }

    private mutating func subtitles(_ o: [String: Any]) throws {
        guard let rows = o["cues"] as? [[String: Any]], !rows.isEmpty else { throw AgentFailure("missing_argument", "cues か srt を渡してください。") }
        let preset = try text(o, "preset").map { try pick($0, "titles", TitlePresets.all, \.id).id } ?? "caption"
        let cues = try rows.enumerated().map { i, r -> SubtitleCue in
            guard let a = try seconds(r, "start"), let b = try seconds(r, "end"), let t = r["text"] as? String, !t.isEmpty, b > a else { throw AgentFailure("invalid_argument", "字幕 \(i) には、start より後の end と text が必要です。") }
            var cue = SubtitleCue(start: a, end: b, text: t); cue.speaker = r["speaker"] as? String; return cue
        }
        let old = Set(project.tracks.flatMap(\.clips).map(\.id))
        project.addSubtitles(cues, preset: preset, language: text(o, "language"))
        made = project.tracks.flatMap(\.clips).filter { !old.contains($0.id) }.sorted { $0.start < $1.start }.map(\.id)
    }

    private mutating func trim(_ o: [String: Any]) throws {
        let c = try clip(o), a = try frame(o, "start"), b = try frame(o, "end"), d = try seconds(o, "duration").map { max(1, project.frames($0)) }
        guard a != nil || b != nil || d != nil, b == nil || d == nil else { throw AgentFailure("invalid_argument", "start、end、duration のいずれかを渡してください。end と duration は同時に使えません。") }
        let start = a ?? c.start, end = b ?? d.map { start + $0 } ?? c.end
        guard end > start else { throw AgentFailure("out_of_range", "終わりは始まりより後にしてください。") }
        // 先に終わりを決めると、メインで頭が詰められても時刻がずれない
        if end != c.end { project.trim(c.id, edge: .trailing, to: end) }
        if start != c.start { project.trim(c.id, edge: .leading, to: start) }
        if let now = project.clip(c.id), now.duration != end - start { notes.append("素材の端か隣のクリップに当たり、長さは \(seconds(now.duration)) 秒になりました。") }
    }

    private mutating func move(_ o: [String: Any]) throws {
        let c = try clip(o), from = project.locate(c.id)!.track, kind = project.tracks[from].kind
        let to = try frame(o, "to"), target = try lane(o, kind) ?? from
        guard to != nil || target != from else { throw AgentFailure("invalid_argument", "to か track を渡してください。") }
        let start = to ?? c.start
        if from == project.mainIndex, target == from, project.isMagnetic {
            // いちばん近い境目を、このクリップを抜いた並びで探す
            let id = project.tracks[from].id
            project.editingMain { p in
                guard let m = p.trackIndex(id) else { return }
                var list = p.tracks[m].clips.filter { $0.id != c.id }, cursor = 0, index = list.count
                for (i, x) in list.enumerated() { if start < cursor + x.duration / 2 { index = i; break }; cursor += x.duration }
                list.insert(c, at: index); cursor = 0
                for i in list.indices { list[i].start = cursor; cursor += list[i].duration }
                p.tracks[m].clips = list
            }
        } else {
            let peers = project.tracks.indices.filter { project.tracks[$0].kind == kind }
            let step = peers.firstIndex(of: target)! - peers.firstIndex(of: from)!, home = project.tracks[target].id
            project.move([c.id], by: start - c.start, trackDelta: kind == .video ? step : -step)
            if let l = project.locate(c.id), project.tracks[l.track].id != home { notes.append("指定したトラックが埋まっていたので「\(project.tracks[l.track].name)」（\(l.track)）に置きました。") }
        }
        if let now = project.clip(c.id), now.start != start { notes.append("\(seconds(now.start)) 秒に置きました。") }
    }

    private mutating func canvas(_ o: [String: Any]) throws {
        if let a = text(o, "aspect") {
            guard o["width"] == nil, o["height"] == nil else { throw AgentFailure("invalid_argument", "aspect と width・height は同時に使えません。") }
            (project.settings.width, project.settings.height) = try pick(a, "aspects", AspectPreset.allCases, \.rawValue).size
        }
        for (k, path) in [("width", \Project.settings.width), ("height", \Project.settings.height)] {
            guard let v = try number(o, k, in: 16...8192) else { continue }
            guard v.truncatingRemainder(dividingBy: 2) == 0 else { throw AgentFailure("invalid_argument", "\(k) は偶数にしてください。") }
            project[keyPath: path] = Int(v)
        }
        if let v = text(o, "fps") {
            guard let fps = FrameRate(v), (1...240).contains(fps) else { throw AgentFailure("invalid_argument", "fps は 24、23.976、30 などで指定してください。") }
            project.setFPS(fps)
        }
    }
}

// MARK: - 細かな設定

/// クリップを JSON の項目名で読み書きする。画面にある設定のほとんどに、個別の命令を作らずに届く。
enum AgentFields {
    /// 専用の操作で変えるもの。直接書き換えると、並びや音のずれを起こす。
    static let reserved = ["id": "変えられません", "start": "move を使ってください", "duration": "trim を使ってください", "sourceStart": "slip を使ってください",
                           "speed": "speed 操作を使ってください", "timeMap": "Koma の「時間カーブと逆再生」で変えてください", "layerFamily": "変えられません", "takes": "変えられません", "renderedVideo": "変えられません"]

    static func json(_ c: Clip) throws -> [String: Any] {
        guard let d = try JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as? [String: Any] else { throw AgentFailure("rejected", "クリップを読めません。") }
        return d
    }

    static func set(_ values: [String: Any], on clip: Clip) throws -> Clip {
        var root: Any = try json(clip), wanted: [(path: [String], value: Any)] = []
        for (key, raw) in values.sorted(by: { $0.key < $1.key }) {
            let path = key.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            if let why = reserved[path[0]] { throw AgentFailure("reserved_field", "「\(path[0])」は set では変えられません。\(why)。") }
            var value = raw
            if let s = raw as? String, let c = rgba(s, at: path, in: root) { value = c }
            guard put(value, path[...], &root) else { throw unknown(key, path, root) }
            wanted.append((path, value))
        }
        let made: Clip
        do { made = try JSONDecoder().decode(Clip.self, from: JSONSerialization.data(withJSONObject: root)) } catch let e as DecodingError {
            let context: DecodingError.Context? = switch e {
            case .typeMismatch(_, let c), .valueNotFound(_, let c), .keyNotFound(_, let c), .dataCorrupted(let c): c
            @unknown default: nil
            }
            let place = context?.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".") ?? ""
            throw AgentFailure("invalid_value", "「\(place)」の値の形が合いません。", hint: "inspect --clip で、いまの値の形を確かめてください。")
        }
        // 読み書きして残らなかった項目は、名前が違う
        let after: Any = try json(made)
        for (path, value) in wanted where !same(get(path[...], after), value) { throw unknown(path.joined(separator: "."), path, try json(clip)) }
        return made
    }

    private static func rgba(_ s: String, at path: [String], in root: Any) -> [String: Double]? {
        // 色が未設定の欄でも #RRGGBB を受け付ける
        let now = get(path[...], root), isColor = (now as? [String: Any]).map { Set($0.keys) == ["r", "g", "b", "a"] } ?? (now == nil && path.last?.lowercased().contains("color") == true)
        guard isColor, let c = AgentRun.rgba(s) else { return nil }
        return ["r": c.r, "g": c.g, "b": c.b, "a": c.a]
    }
    private static func unknown(_ key: String, _ path: [String], _ root: Any) -> AgentFailure {
        var depth = path.count - 1
        while depth > 0, get(path[..<depth], root) == nil { depth -= 1 }
        let names = (get(path[..<depth], root) as? [String: Any])?.keys.sorted().joined(separator: " ")
        return AgentFailure("unknown_field", "「\(key)」という項目に書き込めません。", hint: names.map { "\(depth == 0 ? "使える項目" : path[..<depth].joined(separator: ".") + " の項目"): \($0)" })
    }
    static func get(_ path: ArraySlice<String>, _ root: Any) -> Any? {
        guard let k = path.first else { return root }
        if let d = root as? [String: Any] { return d[k].flatMap { get(path.dropFirst(), $0) } }
        if let a = root as? [Any], let i = Int(k), a.indices.contains(i) { return get(path.dropFirst(), a[i]) }
        return nil
    }
    private static func put(_ value: Any, _ path: ArraySlice<String>, _ root: inout Any) -> Bool {
        guard let k = path.first else { root = value; return true }
        if var d = root as? [String: Any] {
            if path.count == 1 { d[k] = value is NSNull ? nil : value; root = d; return true }
            guard var next = d[k], put(value, path.dropFirst(), &next) else { return false }
            d[k] = next; root = d; return true
        }
        if var a = root as? [Any], let i = Int(k), a.indices.contains(i) {
            guard put(value, path.dropFirst(), &a[i]) else { return false }
            root = a; return true
        }
        return false
    }
    /// 渡した値が、書き込んだあとも残っているか。省いた項目に初期値が入るのはかまわない。
    private static func same(_ a: Any?, _ b: Any) -> Bool {
        if b is NSNull { return a == nil || a is NSNull }
        guard let a else { return false }
        if let x = a as? NSNumber, let y = b as? NSNumber { return abs(x.doubleValue - y.doubleValue) <= 1e-9 * max(1, abs(y.doubleValue)) }
        if let x = a as? String, let y = b as? String { return x == y }
        if let x = a as? [Any], let y = b as? [Any] { return x.count == y.count && zip(x, y).allSatisfy { same($0, $1) } }
        if let x = a as? [String: Any], let y = b as? [String: Any] { return y.allSatisfy { same(x[$0.key], $0.value) } }
        return false
    }
}

// MARK: - アプリと共通の置き方

public extension Project {
    /// 素材をクリップにする。写真は 3 秒、下見で選んだ範囲があればその区間を取る。
    func newClip(for m: MediaItem, at start: Int) -> Clip {
        var c = Clip(content: .media(m.id), start: start, duration: max(1, frames(m.kind == .photo ? 3 : m.duration)), name: m.name)
        if m.kind != .photo, m.hasUseRange { let r = m.useRange; c.sourceStart = r.lowerBound; c.duration = max(1, Int(((r.upperBound - r.lowerBound) * Double(fps) + 0.001).rounded(.down))) }
        c.focusX = m.focusX ?? 0.5; c.focusY = m.focusY ?? 0.5
        if m.kind == .photo { c.motion = [.zoomIn, .zoomOut, .panLeft, .panRight][abs(m.id.hashValue) % 4]; c.motionAmount = 0.35 }
        let canvas = settings.aspect, a = m.aspect
        if m.kind != .audio, a / canvas < 0.62 || a / canvas > 1.75 { c.fit = .blurFill }
        if m.kind == .audio { c.audio.role = BuiltInAudio.isBuiltIn(m.path) && m.path.contains("sfx") ? .effect : (m.duration > 20 ? .music : .effect) }
        return c
    }

    /// 内蔵 BGM を敷く。前に敷いた内蔵 BGM だけを入れ替え、打ち込んだパターンやほかの曲は残す。
    @discardableResult
    mutating func addBuiltInMusic(_ style: MusicStyle, seconds: Double? = nil, volume: Double = 0.8) -> UUID {
        let m = BuiltInAudio.music(style, duration: seconds ?? max(12, self.seconds(max(mainTrack?.clips.last?.end ?? 0, fps * 12))))
        let old = Set(audioTracks.flatMap(\.clips).filter { c in c.audio.role == .music && (mediaItem(for: c).map { $0.path.hasPrefix("builtin:music/") } ?? false) }.map(\.id))
        delete(old)
        media.append(m)
        var c = Clip(content: .media(m.id), start: 0, duration: frames(m.duration), name: m.name); c.audio.role = .music; c.audio.volume = volume
        return place(c, onTrack: freeTrack(.audio, for: c.range))
    }
}
