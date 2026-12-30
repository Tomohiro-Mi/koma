import Foundation

/// タイムライン上の編集可能な項目に表の列を割り当てる。元の作品は書き換えない。
public struct VariantTable: Sendable {
    public struct Issue: LocalizedError, Sendable, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }
    public struct Field: Identifiable, Sendable, Equatable {
        public enum Target: Sendable, Equatable {
            case title(Int), primary, secondary, series, model(Int)
        }
        public let id: String
        public let target: Target
        public let clipID: UUID
        public let start: Int
        public let preview: Int
        public let original: String
        public let name: String
        fileprivate let track: Int
        fileprivate let clip: Int

        public var help: String {
            switch target {
            case .series: "2〜64 個の数を半角スペースで区切ります。例　12 30 24 60"
            case .model: "物体の色を # と 6 桁の 16 進数で指定します。例　#847BFF"
            default: "表示したい文字を入力します。空欄なら元の文字を使います。"
            }
        }
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public var name: String
        public var values: [String: String]
        public init(_ name: String, _ values: [String: String] = [:]) {
            self.name = name
            self.values = values
        }
    }

    public static let maxColumns = 12
    public static let maxRows = 100
    public static let maxBytes = 2 * 1024 * 1024
    public let original: Project
    public let fields: [Field]
    public var selected: Set<String>
    public var rows: [Row]
    public var columns: [Field] { fields.filter { selected.contains($0.id) } }
    public var header: [String] { ["版名"] + columns.map(\.id) }

    public init(_ p: Project, highlighted: Set<UUID> = []) {
        original = p
        var found: [Field] = [], counts: [String: Int] = [:]
        var locations = [(Int, Int, Int)]()
        for (t, track) in p.tracks.enumerated() where track.kind == .video && !track.isHidden {
            for (i, clip) in track.clips.enumerated() where clip.isEnabled {
                locations.append((clip.start,t,i))
            }
        }
        // 同じ時刻なら上の映像トラックから順に列名を振る。元のクリップ順は変更しない。
        locations.sort { a,b in
            if a.0 != b.0 { return a.0 < b.0 }
            if a.1 != b.1 { return a.1 > b.1 }
            return a.2 < b.2
        }
        var defaults: [String: (id: String, score: Double)] = [:]
        for (_,t,i) in locations {
            let c = p.tracks[t].clips[i]
            func append(_ key: String, _ target: Field.Target, _ original: String, _ name: String, size: Double = 0) {
                let number = (counts[key] ?? 0)+1
                counts[key] = number
                let id = key + String(number)
                let frame = c.start + Int(Double(c.duration-1) * 0.6)
                found.append(Field(id: id, target: target, clipID: c.id, start: c.start, preview: frame,
                                   original: original, name: name, track: t, clip: i))
                let score = (highlighted.contains(c.id) ? 100.0 : 0.0) + size
                if score > (defaults[key]?.score ?? -.infinity) { defaults[key] = (id, score) }
            }
            switch c.content {
            case .title(let title):
                var keys = title.elements.indices.filter { title.elements[$0].kind == .text }
                keys.sort { a,b in
                    let x = title.elements[a].size, y = title.elements[b].size
                    return x == y ? a < b : x > y
                }
                for k in keys {
                    let key = c.isCaption ? "字幕" : "題字"
                    append(key, .title(k), title.elements[k].text, c.name, size: title.elements[k].size)
                }
            case .graphic(let graphic):
                if graphic.kind.hasData {
                    let numbers = graphic.values.map { String($0).replacingOccurrences(of: #"\.0$"#, with: "", options: .regularExpression) }
                    append("数列", .series, numbers.joined(separator: " "), graphic.kind.label)
                }
                if graphic.kind.hasText {
                    append("文字", .primary, graphic.primary, graphic.kind.label)
                    append("補足", .secondary, graphic.secondary, graphic.kind.label)
                }
            case .scene(let scene):
                for (j, m) in scene.models.enumerated() { append("物体色", .model(j), m.tint.hex, m.label) }
            default: break
            }
        }
        fields = found
        selected = Set(defaults.values.map(\.id))
        rows = [Row("版 01")]
    }

    /// プレビューと保存で同じ適用処理を使う。版ごとの UUID は書き出しの都度新しくする。
    public func project(for row: Row) throws -> Project {
        let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty && name.count <= 100 && name.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw Issue("版名には改行を含まない 1〜100 文字を入力してください。") }
        let fields = columns
        guard !fields.isEmpty, fields.count <= Self.maxColumns, fields.count == selected.count
        else { throw Issue("左側で差し替える項目を 1〜\(Self.maxColumns) 個選んでください。") }

        var p = original
        p.id = row.id
        p.name = name
        p.usesRelativePaths = nil
        for field in fields {
            guard let value = row.values[field.id], !value.isEmpty else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.count <= 4096, !value.contains("\0") else { throw Issue("\(field.id) は 4096 文字以内にしてください。") }
            var c = p.tracks[field.track].clips[field.clip]
            switch (field.target,c.content) {
            case (.title(let index),.title(var title)):
                title.elements[index].text = value
                c.content = .title(title)
                if c.isCaption || c.name == field.original { c.name = String(value.prefix(120)) }
            case (.primary,.graphic(var graphic)):
                graphic.primary = value; c.content = .graphic(graphic)
            case (.secondary,.graphic(var graphic)):
                graphic.secondary = value; c.content = .graphic(graphic)
            case (.series,.graphic(var graphic)):
                let parts = trimmed.split { $0.isWhitespace || ",、;|，".contains($0) }
                let numbers = parts.compactMap { Double($0) }
                guard (2...64).contains(numbers.count), numbers.count == parts.count,
                      numbers.allSatisfy({ $0.isFinite && abs($0) <= 1e9 })
                else { throw Issue("\(field.id) は ±10 億以内の数値を 2〜64 個、空白で区切ってください。") }
                graphic.values = numbers; c.content = .graphic(graphic)
            case (.model(let index),.scene(var scene)):
                let digits = trimmed.hasPrefix("#") ? trimmed.dropFirst() : trimmed[...]
                guard digits.utf8.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit })
                else { throw Issue("\(field.id) は # と 6 桁の 16 進数で入力してください。例　#847BFF") }
                let alpha = scene.models[index].tint.a
                scene.models[index].tint = RGBA(hex: String(digits), alpha: alpha)
                c.content = .scene(scene)
            default: throw Issue("\(field.id) に対応するクリップを確認してください。")
            }
            p.tracks[field.track].clips[field.clip] = c
        }
        return p
    }

    /// 1 行目を「版名」で始めると列名で対応する。ヘッダーなしは画面の列順に従う。
    public func importing(_ text: String, delimiter: Character? = nil) throws -> Self {
        var records = try Self.read(text, delimiter: delimiter)
        guard let first = records.first else { throw Issue("表が空です。列名とデータを選び直してください。") }
        var table = self
        var ids = columns.map(\.id)
        if first.first?.trimmingCharacters(in: .whitespaces) == "版名" {
            ids = first.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
            guard Set(ids).count == ids.count else { throw Issue("見出しに同じ項目が 2 回あります。") }
            let available = Set(fields.map(\.id))
            if let missing = ids.first(where: { !available.contains($0) }) {
                throw Issue("見出し「\(missing.prefix(36))」がこの作品にありません。左側の項目名を使ってください。")
            }
            table.selected = Set(ids)
            records.removeFirst()
        }
        guard !ids.isEmpty, ids.count <= Self.maxColumns else { throw Issue("版名の右に 1〜\(Self.maxColumns) 列必要です。") }
        guard (1...Self.maxRows).contains(records.count) else { throw Issue("版の数は 1〜\(Self.maxRows) 行にしてください。") }
        table.rows = []
        for (i, record) in records.enumerated() {
            guard record.count == ids.count + 1 else {
                throw Issue("データ \(i+1) 行目の列数は \(record.count) です。版名を含めた \(ids.count+1) 列が必要です。")
            }
            let row = Row(record[0], Dictionary(uniqueKeysWithValues: zip(ids, record.dropFirst())))
            do { _ = try table.project(for: row) }
            catch { throw Issue("データ \(i+1) 行目　\(error.localizedDescription)") }
            table.rows.append(row)
        }
        return table
    }

    public func importing(file: URL) throws -> Self {
        let size = try file.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey])
        guard size.isRegularFile == true, let bytes = size.fileSize, bytes <= Self.maxBytes else {
            throw Issue("2 MB までの UTF-8 の CSV または TSV を選んでください。")
        }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { throw Issue("表を UTF-8 の CSV または TSV で保存し直してください。") }
        let ext = file.pathExtension.lowercased()
        return try importing(text, delimiter: ext == "tsv" ? "\t" : (ext == "csv" ? "," : nil))
    }

    /// Excel の貼り付けと CSV の引用符、改行、空の末尾セルを同じ規則で扱う。
    static func read(_ text: String, delimiter: Character?, maxRows: Int = 100, maxColumns: Int = 12, maxBytes: Int = 2 * 1024 * 1024) throws -> [[String]] {
        guard text.utf8.count <= maxBytes else { throw Issue("表が \(maxBytes/1024/1024) MB を超えています。分けて読み込んでください。") }
        let source = text.first == "\u{feff}" ? text.dropFirst() : text[...]
        let first = source.prefix(while: { !$0.isNewline })
        let sep: Character = delimiter ?? (first.contains("\t") ? "\t" : ",")
        enum Mode { case start, plain, quoted, endQuote }
        var state: Mode = .start
        var rows = [[String]](), cells = [String](), field = ""
        func closeField() throws {
            guard cells.count < maxColumns+1 else { throw Issue("\(maxColumns+1) 列まで読み込めます。") }
            cells.append(field); field = ""; state = .start
        }
        func closeRow() throws {
            try closeField()
            if cells.count > 1 || cells.first != "" { rows.append(cells) }
            guard rows.count <= maxRows+1 else { throw Issue("1 回の読み込みは \(maxRows) 行以内にしてください。") }
            cells = []
        }
        for char in source {
            if state == .quoted {
                if char == "\"" { state = .endQuote }
                else if char.isNewline { field.append("\n") }
                else { field.append(char) }
            } else if char == sep { try closeField() }
            else if char.isNewline { try closeRow() }
            else if char == "\"" && state == .start { state = .quoted }
            else if char == "\"" && state == .endQuote { field.append(char); state = .quoted }
            else if state == .endQuote || char == "\"" {
                throw Issue("表の \(rows.count+1) 行目の引用符を確認してください。")
            } else { field.append(char); state = .plain }
        }
        guard state != .quoted else { throw Issue("表の最後の引用符が閉じていません。") }
        if !field.isEmpty || !cells.isEmpty || state != .start { try closeRow() }
        return rows
    }
}
