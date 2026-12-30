import AVFoundation
import CoreImage
import Foundation
import KomaCore
import KomaRender

/// AI エージェント向けの操作。結果はすべて標準出力の JSON 1 つで返し、質問や対話はしない。
struct AgentCLI {
    static let summary = "    koma-cli agent guide                                  AI エージェント向けの操作（JSON で読み書き）"
    static let guide = """
    # koma-cli agent

    Koma（macOS の動画編集アプリ）の作品を、読んで、編集して、目で確かめるためのコマンドです。
    結果は標準出力に JSON 1 つで返ります。成功は {"ok":true,…} で終了コード 0、失敗は {"ok":false,"error":{code,message,hint,op}} で終了コード 1 です。

    ## 対象の選び方

    - ファイル: 作品.koma を渡します。アプリは要りません。
    - --live: 起動中の Koma で開いている作品を操作します。編集はすぐ画面に出て、本人が ⌘Z で戻せます。
      本人が Koma の Command + K →「AI エージェント」で受け付けを入れておく必要があります。
    - 同じ作品を Koma で開いているときは --live を使います。ファイルを直接変えると、アプリの自動保存とぶつかります。

    ## 進め方

    1. koma-cli agent inspect 作品.koma           構成、クリップの id、素材、issues、revision を読む
    2. koma-cli agent catalog titles              使える部品の id を調べる
    3. koma-cli agent apply 作品.koma --ops ops.json --expect <revision> --dry-run
    4. --dry-run を外して反映する
    5. koma-cli agent sheet 作品.koma --out 確認.png   絵を見て確かめる。直して 3 に戻る
    6. koma-cli render 作品.koma --out 完成.mp4 --short 1080

    ## コマンド

    読む
      inspect <対象> [--summary] [--from 秒 --to 秒] [--clip id]   --clip は set で書ける項目をすべて返す
      frame <対象> --at 時刻 --out 画像.png [--width 1280]          1 コマを画像にする
      sheet <対象> --out 画像.png [--count 12] [--from 秒 --to 秒]  等間隔のコマを、時刻つきで 1 枚に並べる
      transcribe <対象> --clip id|--media id [--locale ja-JP]     話し声を時刻つきの文字にする
      voice <対象> --clip id|--media id                            声のある区間。keep の ranges に渡せる
      catalog [種類] [--search 語]                                 部品の一覧
      schema [操作]                                                apply に渡せる操作と引数
      status                                                      起動中の Koma の状態

    書く
      new 作品.koma [--name 名前] [--aspect landscape] [--fps 30]   既存のファイルは上書きしない
      apply <対象> --ops ops.json|- [--expect revision] [--dry-run] [--label 説明] [--analyze] [--out 別名.koma]
          --ops -     標準入力から読む
          --analyze   加える素材の写りや見どころ、拍も調べる（時間がかかる）
          --out       元のファイルを変えずに、別の作品として保存する

    起動中の Koma
      open 作品.koma / save / undo / redo / play / pause / seek --at 時刻 / select --clips id,id
      undo と redo が動かすのは、エージェントの編集だけです。

    ## 操作（apply）

    JSON の配列を上から順に当てます。1 つでも失敗すると、何も変わりません。--live では全体が ⌘Z 1 回分になります。

        [
          {"op":"add","path":"素材/海.mov","from":2,"to":6.5,"as":"sea"},
          {"op":"title","preset":"caption","text":"夏の終わり","at":"$sea.start","duration":3},
          {"op":"add","path":"素材/夕日.jpg","duration":4,"as":"sunset"},
          {"op":"transition","clip":"$sunset","id":"dissolve","duration":0.6},
          {"op":"set","clips":["$sea","$sunset"],"values":{"color.exposure":0.1,"audio.volume":0.4}},
          {"op":"music","id":"bright","volume":0.5}
        ]

    - 時刻: 数は秒。"90f" はコマ、"1:02.5" は分と秒、"00:00:03:12" はタイムコード。"$名前.start"、"<id>.end"、"end" も使えます。
    - クリップ: inspect の id（先頭 4 文字以上でも可）か、先の操作に付けた "as" を "$名前" で指します。
    - トラック: index、id、名前、"main"。上にあるものほど index が大きく、手前に映ります。
    - メインは自動で隙間を詰めます。途中へ入れると、後ろのクリップと上に載せた題字がずれます。音声トラックはずれません。
    - ファイルの場所は、コマンドを実行したフォルダーから数えます。素材は複製せず、元の場所を参照します。

    ## 気をつけること

    - issues に missing_media、placeholder、empty_picture があれば、書き出す前に直します。
    - 鍵のかかったトラックは、本人が守っている所です。頼まれていなければ外しません。
    - ファイルを直接変える前の状態は、Koma の「前の状態に戻す」に残ります。
    - 題字は切れたり重なったりします。文字を置いたら、必ず frame か sheet で見ます。
    - 素材からまとめて下書きを作るなら koma-cli auto <テンプレート> 素材フォルダー --out 作品.koma が早道です。
    - ほかの書き出しや納品のコマンドは、引数なしの koma-cli で見られます。
    """

    let args: [String]

    // MARK: 引数

    private static let flags: Set<String> = ["live", "summary", "dry-run", "analyze"]
    private struct Input { var words: [String] = [], options: [String: String] = [:], flags: Set<String> = [] }
    private static let commands: [String: (words: ClosedRange<Int>, options: Set<String>)] = [
        "guide": (0...0, []), "schema": (0...1, []), "catalog": (0...1, ["search"]), "status": (0...0, []),
        "inspect": (0...1, ["live", "summary", "from", "to", "clip"]), "frame": (0...1, ["live", "at", "out", "width"]), "sheet": (0...1, ["live", "out", "count", "from", "to"]),
        "transcribe": (0...1, ["live", "clip", "media", "locale"]), "voice": (0...1, ["live", "clip", "media"]),
        "new": (1...1, ["name", "aspect", "fps"]), "apply": (0...1, ["live", "ops", "expect", "dry-run", "label", "analyze", "out"]),
        "open": (1...1, []), "save": (0...0, ["live"]), "undo": (0...0, ["live"]), "redo": (0...0, ["live"]), "play": (0...0, ["live"]), "pause": (0...0, ["live"]),
        "seek": (0...0, ["live", "at"]), "select": (0...0, ["live", "clips"]),
    ]
    private static func read(_ name: String, _ rest: [String]) throws -> Input {
        guard let rule = commands[name] else { throw AgentFailure("unknown_command", "「\(name)」というコマンドはありません。", hint: "koma-cli agent guide で使い方を見られます。") }
        var out = Input(), i = 0
        while i < rest.count {
            let a = rest[i]; i += 1
            guard a.hasPrefix("--") else { out.words.append(a); continue }
            let key = String(a.dropFirst(2))
            guard rule.options.contains(key) else { throw AgentFailure("unknown_argument", "\(name) に --\(key) はありません。", hint: rule.options.isEmpty ? nil : "使える引数: " + rule.options.sorted().map { "--" + $0 }.joined(separator: " ")) }
            if flags.contains(key) { out.flags.insert(key); continue }
            guard i < rest.count, rest[i] == "-" || !rest[i].hasPrefix("--") else { throw AgentFailure("missing_argument", "--\(key) の値を指定してください。") }
            out.options[key] = rest[i]; i += 1
        }
        guard rule.words.contains(out.words.count) else { throw AgentFailure("invalid_argument", out.words.count < rule.words.lowerBound ? "対象を指定してください。" : "余分な引数があります: \(out.words.dropFirst(rule.words.upperBound).joined(separator: " "))") }
        return out
    }

    // MARK: 対象

    private struct Target { var project: Project, file: URL?, isLive: Bool }
    private static func file(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL }
    private static func same(_ a: URL, _ b: URL) -> Bool { a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }
    private static func live(_ r: AgentLink.Request) throws -> [String: Any] { try JSONSerialization.jsonObject(with: AgentLink.send(r)) as? [String: Any] ?? [:] }
    private static func isLive(_ i: Input) throws -> Bool {
        guard i.flags.contains("live") != (i.words.count == 1) else { throw AgentFailure("missing_target", "作品.koma か --live のどちらか一方を指定してください。") }
        return i.flags.contains("live")
    }
    private static func load(_ url: URL) throws -> Project {
        guard FileManager.default.fileExists(atPath: url.path) else { throw AgentFailure("file_not_found", "ファイルがありません: \(url.path)") }
        do { return try ProjectFile.load(url) } catch { throw AgentFailure("unreadable_project", error.localizedDescription) }
    }
    private static func target(_ i: Input) throws -> Target {
        guard try isLive(i) else { let u = file(i.words[0]); return Target(project: try load(u), file: u, isLive: false) }
        let r = try live(.init(.project))
        guard let s = r["project"] as? String, let d = Data(base64Encoded: s) else { throw AgentFailure("no_reply", "Koma の返事を読めません。") }
        return Target(project: try ProjectFile.decode(d), file: (r["file"] as? String).map { URL(fileURLWithPath: $0) }, isLive: true)
    }
    private static func number(_ i: Input, _ k: String, _ range: ClosedRange<Double>) throws -> Double? {
        guard let raw = i.options[k] else { return nil }
        guard let v = Double(raw), range.contains(v) else { throw AgentFailure("invalid_argument", "--\(k) は \(range.lowerBound.formatted())〜\(range.upperBound.formatted()) の数で指定してください。") }
        return v
    }
    /// "3.5"（秒）か "90f"（コマ）か "00:00:03:12"
    private static func time(_ i: Input, _ k: String, _ p: Project) throws -> Double? {
        guard let raw = i.options[k] else { return nil }
        let v = raw.hasSuffix("f") ? Int(raw.dropLast()).map(p.seconds) : raw.contains(":") ? Timecode.parse(raw, fps: p.fps).map(p.seconds) : Double(raw)
        guard let v, v.isFinite, v >= 0, v <= 1e6 else { throw AgentFailure("invalid_time", "--\(k) の時刻「\(raw)」を読めません。", hint: "秒の数、90f、00:00:03:12 が使えます。") }
        return v
    }
    private static func picture(_ i: Input) throws -> URL {
        guard let raw = i.options["out"] else { throw AgentFailure("missing_argument", "--out で PNG の保存先を指定してください。") }
        let u = file(raw)
        guard u.pathExtension.lowercased() == "png" else { throw AgentFailure("invalid_argument", "--out は .png にしてください。") }
        return u
    }

    // MARK: 実行

    func run() async {
        let name = args.count > 1 ? args[1] : "guide"
        if name == "guide" || name == "--help" || name == "help" { print(Self.guide); return }
        do {
            var out = try await Self.perform(name, Self.read(name, Array(args.dropFirst(2))))
            out["ok"] = true
            Self.emit(out)
        } catch {
            let e = error as? AgentFailure ?? AgentFailure("failed", error.localizedDescription)
            var body: [String: Any] = ["code": e.code, "message": e.message]
            if let h = e.hint { body["hint"] = h }
            if let n = e.op { body["op"] = n }
            Self.emit(["ok": false, "error": body])
            exit(1)
        }
    }
    /// 2.88 が 2.8799999999999999 と出ないよう、小数は元に戻せるいちばん短い書き方にする
    private static func tidy(_ v: Any) -> Any {
        if let d = v as? [String: Any] { return d.mapValues(tidy) }
        if let a = v as? [Any] { return a.map(tidy) }
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), CFNumberIsFloatType(n), n.doubleValue.isFinite else { return v }
        return NSDecimalNumber(string: "\(n.doubleValue)", locale: Locale(identifier: "en_US_POSIX"))
    }
    private static func emit(_ body: [String: Any]) {
        let d = (try? JSONSerialization.data(withJSONObject: tidy(body), options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data(#"{"ok":false,"error":{"code":"failed","message":"結果を JSON にできませんでした。"}}"#.utf8)
        FileHandle.standardOutput.write(d + Data("\n".utf8))
    }

    private static func perform(_ name: String, _ i: Input) async throws -> [String: Any] {
        switch name {
        case "schema": return ["ops": try AgentReport.schema(i.words.first), "common": ["as": "クリップを作る操作に付ける名前。後の操作から $名前 で指す"], "time": "数は秒。90f、1:02.5、00:00:03:12、$名前.end、end も使える"]
        case "catalog": return try catalog(i)
        case "status":
            guard AgentLink.isListening() else { return ["listening": false, "hint": "Koma が起動していないか、Command + K →「AI エージェント」の受け付けが切れています。"] }
            return try live(.init(.status)).merging(["listening": true]) { a, _ in a }
        case "inspect":
            let t = try target(i)
            if let c = i.options["clip"] { return try AgentReport.fields(c, in: t.project) }
            var s = AgentReport.Scope(); s.isSummary = i.flags.contains("summary")
            if i.options["from"] != nil || i.options["to"] != nil { s.range = try range(i, t.project) }
            var out: [String: Any] = ["project": AgentReport.project(t.project, scope: s)]
            if let f = t.file { out["file"] = f.path }
            return out
        case "frame": return try await frame(i)
        case "sheet": return try await contact(i)
        case "transcribe", "voice": return try await listen(name, i)
        case "new": return try make(i)
        case "apply": return try await apply(i)
        case "open": var r = AgentLink.Request(.open); r.path = file(i.words[0]).path; _ = try load(file(i.words[0])); return try live(r)
        case "seek":
            guard i.options["at"] != nil else { throw AgentFailure("missing_argument", "--at に時刻を指定してください。") }
            var r = AgentLink.Request(.seek); var q = i; q.flags = ["live"]; r.seconds = try time(i, "at", try target(q).project); return try live(r)
        case "select":
            var r = AgentLink.Request(.select); r.clips = i.options["clips"]?.split(separator: ",").map(String.init) ?? []; return try live(r)
        default: return try live(.init(AgentLink.Request.Action(rawValue: name)!))
        }
    }

    private static func range(_ i: Input, _ p: Project) throws -> ClosedRange<Double> {
        let a = try time(i, "from", p) ?? 0, b = try time(i, "to", p) ?? p.seconds(p.duration)
        guard b > a else { throw AgentFailure("out_of_range", "--from より後の --to を指定してください。") }
        return a...b
    }

    private static func catalog(_ i: Input) throws -> [String: Any] {
        let all = AgentReport.catalogs, word = i.options["search"]?.lowercased()
        func hits(_ rows: [[String: Any]]) -> [[String: Any]] {
            guard let word else { return rows }
            return rows.filter { r in r.values.contains { (($0 as? String) ?? ($0 as? [String])?.joined(separator: " "))?.lowercased().contains(word) == true } }
        }
        if let k = i.words.first {
            guard let c = all.first(where: { $0.name == k }) else { throw AgentFailure("unknown_catalog", "「\(k)」という一覧はありません。", hint: "種類: " + all.map(\.name).joined(separator: " ")) }
            return ["catalog": k, "note": c.note, "items": hits(c.rows())]
        }
        if word != nil { return ["items": all.flatMap { c in hits(c.rows()).map { $0.merging(["catalog": c.name]) { a, _ in a } } }] }
        return ["catalogs": all.map { ["name": $0.name, "note": $0.note, "count": $0.rows().count] as [String: Any] }]
    }

    // MARK: 見る・聞く

    private static func frame(_ i: Input) async throws -> [String: Any] {
        let t = try target(i), p = t.project, out = try picture(i)
        guard let at = try time(i, "at", p) else { throw AgentFailure("missing_argument", "--at に時刻を指定してください。") }
        let f = p.frames(at)
        guard f < p.duration else { throw AgentFailure("out_of_range", "作品の長さは \(p.seconds(p.duration)) 秒です。") }
        let w = try number(i, "width", 64...4096) ?? min(1280, Double(p.settings.width)), k = w / Double(p.settings.width)
        let size = CGSize(width: (w / 2).rounded() * 2, height: max(2, (Double(p.settings.height) * k / 2).rounded() * 2))
        savePNG(try await Exporter.still(p, frame: f, size: size), out.path)
        let shown = p.tracks.filter { $0.kind == .video && !$0.isHidden }.compactMap { $0.clip(at: f) }.map { ["id": $0.id.uuidString, "name": $0.name] }
        return ["image": out.path, "at": p.seconds(f), "frame": f, "width": Int(size.width), "height": Int(size.height), "clips": shown]
    }

    private static func contact(_ i: Input) async throws -> [String: Any] {
        let p = try target(i).project, out = try picture(i), n = Int(try number(i, "count", 1...60) ?? 12), r = try range(i, p)
        guard p.duration > 0, r.lowerBound < p.seconds(p.duration) else { throw AgentFailure("out_of_range", "作品の長さは \(p.seconds(p.duration)) 秒です。") }
        let k = 400 / Double(max(p.settings.width, p.settings.height)), size = CGSize(width: (Double(p.settings.width) * k).rounded(), height: (Double(p.settings.height) * k).rounded())
        let big = CGSize(width: size.width * 2, height: size.height * 2), end = min(r.upperBound, p.seconds(p.duration))
        let frames = (0..<n).map { min(p.duration - 1, p.frames(r.lowerBound + (Double($0) + 0.5) / Double(n) * (end - r.lowerBound))) }
        let images = try await Exporter.stills(p, frames: frames, size: big)
        let cells = zip(frames, images).map { (String(format: "%.2f s", p.seconds($0)), CIImage(cgImage: $1).transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))) }
        savePNG(contactSheet(cells, columns: min(n, size.width > size.height ? 4 : 6), cell: size), out.path)
        return ["image": out.path, "times": frames.map(p.seconds)]
    }

    private static func listen(_ name: String, _ i: Input) async throws -> [String: Any] {
        let p = try target(i).project
        guard (i.options["clip"] == nil) != (i.options["media"] == nil) else { throw AgentFailure("missing_argument", "--clip か --media のどちらか一方を指定してください。") }
        let c = try i.options["clip"].map { try AgentReport.find($0, in: p) }
        let ref = i.options["media"]?.uppercased() ?? ""
        let found = c.map { p.mediaItem(for: $0).map { [$0] } ?? [] } ?? p.media.filter { ref.count >= 4 && $0.id.uuidString.hasPrefix(ref) }
        guard found.count == 1, let m = found.first else { throw AgentFailure("unknown_media", "素材を 1 つに決められません。", hint: "inspect の media にある id を渡してください。") }
        guard m.hasAudio || m.kind == .audio else { throw AgentFailure("no_audio", "「\(m.name)」に音がありません。") }
        let used = c.map { $0.sourceStart...($0.sourceStart + $0.sourceLength(fps: p.fps)) }
        func trimmed(_ a: Double, _ b: Double) -> (Double, Double)? { let lo = max(a, used?.lowerBound ?? 0), hi = min(b, used?.upperBound ?? b); return hi > lo ? (lo, hi) : nil }
        var out: [String: Any] = ["media": m.id.uuidString]
        if name == "voice" {
            guard let r = await Analyzer.voicedRanges(m) else { throw AgentFailure("no_audio", "音を読み取れませんでした。") }
            out["ranges"] = r.compactMap { trimmed($0.lowerBound, $0.upperBound) }.map { [($0.0 * 1000).rounded() / 1000, ($0.1 * 1000).rounded() / 1000] }
            out["note"] = "素材の秒。apply の keep に、そのまま ranges として渡せる"
            return out
        }
        let cues = try await Transcriber.transcribe(m, locale: Locale(identifier: i.options["locale"] ?? "ja-JP")) { _ in }
        // 等速で順再生のクリップだけ、作品の時刻にも直せる
        let base = c.flatMap { !$0.isReversed && !$0.isFrozen && !$0.hasTimeCurve ? $0 : nil }
        out["cues"] = cues.compactMap { q -> [String: Any]? in
            guard let (a, b) = trimmed(q.start, q.end) else { return nil }
            var row: [String: Any] = ["text": q.text, "source_start": (a * 1000).rounded() / 1000, "source_end": (b * 1000).rounded() / 1000]
            if let base { for (k, v) in [("start", a), ("end", b)] { row[k] = ((p.seconds(base.start) + (v - base.sourceStart) / base.speed) * 1000).rounded() / 1000 } }
            return row
        }
        if c != nil { out["note"] = base == nil ? "速さの変わるクリップなので、素材の秒だけを返しました" : "start と end は作品の秒。apply の subtitles に使える" }
        return out
    }

    // MARK: 書く

    private static func make(_ i: Input) throws -> [String: Any] {
        let u = file(i.words[0])
        guard u.pathExtension.lowercased() == "koma" else { throw AgentFailure("invalid_argument", "ファイル名の終わりを .koma にしてください。") }
        guard !FileManager.default.fileExists(atPath: u.path) else { throw AgentFailure("file_exists", "同じ名前のファイルがあります: \(u.path)", hint: "別の名前にするか、apply で編集してください。") }
        guard let a = AspectPreset(rawValue: i.options["aspect"] ?? "landscape") else { throw AgentFailure("unknown_id", "--aspect が違います。", hint: AspectPreset.allCases.map(\.rawValue).joined(separator: " ")) }
        guard let fps = FrameRate(i.options["fps"] ?? "30"), (1...240).contains(fps) else { throw AgentFailure("invalid_argument", "--fps は 24、23.976、30 などで指定してください。") }
        let p = Project(name: i.options["name"] ?? u.deletingPathExtension().lastPathComponent, settings: ProjectSettings(width: a.size.0, height: a.size.1, fps: fps))
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ProjectRevision.save(p, to: u, expecting: nil)
        return ["file": u.path, "revision": p.workStamp]
    }

    private static func apply(_ i: Input) async throws -> [String: Any] {
        guard let from = i.options["ops"] else { throw AgentFailure("missing_argument", "--ops に JSON ファイルか - を指定してください。") }
        let isLive = try isLive(i), isTrial = i.flags.contains("dry-run")
        guard let data = from == "-" ? FileHandle.standardInput.readDataToEndOfFile() : try? Data(contentsOf: file(from)) else { throw AgentFailure("file_not_found", "操作のファイルを読めません: \(from)") }
        let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        if isLive {
            guard i.options["out"] == nil else { throw AgentFailure("invalid_argument", "--live と --out は同時に使えません。") }
            var r = AgentLink.Request(.apply)
            r.batch = try await AgentEdit.prepare(data, base: here, analyze: i.flags.contains("analyze")); r.label = i.options["label"]; r.expect = i.options["expect"]; r.isTrial = isTrial
            return try live(r)
        }
        let u = file(i.words[0]), dest = i.options["out"].map(file)
        if let dest {
            guard dest.pathExtension.lowercased() == "koma", !FileManager.default.fileExists(atPath: dest.path) else { throw AgentFailure("file_exists", "--out には、まだない .koma の名前を指定してください。") }
        } else if !isTrial, AgentLink.isListening(), let now = try? live(.init(.status)), let open = now["file"] as? String, same(URL(fileURLWithPath: open), u) {
            throw AgentFailure("open_in_app", "この作品は Koma で開かれています。", hint: "ファイルの代わりに --live を指定してください。")
        }
        // 読んでから書くまでに、ほかの保存が入っていれば止まる
        let seen = try ProjectRevision.read(u), before = try load(u)
        if let want = i.options["expect"], want != before.workStamp { throw AgentFailure("revision_conflict", "読んだあとに作品が変わっています。", hint: "inspect で読み直してから、操作を作り直してください。いまの revision は \(before.workStamp) です。") }
        let done = try AgentEdit.apply(try await AgentEdit.prepare(data, base: here, analyze: i.flags.contains("analyze")), to: before)
        var p = done.project
        var out: [String: Any] = ["steps": try JSONSerialization.jsonObject(with: done.steps), "changed": p != before, "duration": p.seconds(p.duration), "issues": AgentReport.issues(p)]
        if isTrial { out["dry_run"] = true; out["revision"] = p.workStamp; return out }
        if let dest {
            // 写しは別の作品として扱い、前の状態の記録を混ぜない
            p.id = UUID()
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ProjectRevision.save(p, to: dest, expecting: nil)
        } else if p != before {
            do { try versions.add(before, from: u, force: true) } catch { out["warning"] = "前の状態を残せませんでした。\(error.localizedDescription)" }
            try ProjectRevision.save(p, to: u, expecting: seen)
            _ = try? versions.add(p, from: u, force: true)
        }
        out["file"] = (dest ?? u).path; out["revision"] = p.workStamp
        return out
    }
    /// アプリの「前の状態に戻す」と同じ場所
    private static var versions: VersionStore {
        if let p = ProcessInfo.processInfo.environment["KOMA_VERSIONS"], p.hasPrefix("/") { return VersionStore(URL(fileURLWithPath: p)) }
        return VersionStore(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Koma/versions", isDirectory: true))
    }
}
