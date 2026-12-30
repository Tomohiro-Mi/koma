import Foundation

/// CSV is keyed to the stable source UUID. Filesystem paths are deliberately absent.
public enum MediaTable {
    public static let header = ["Koma ID","File","Name","Bin","Rating","Status","Label","Keywords","Reel","Camera","Lens","Scene","Shot","Take","Notes","Favorite"]
    static func quote(_ value: String) -> String {
        // Prevent spreadsheet formula execution, including text starting with spaces or a tab.
        let unsafe = value.trimmingCharacters(in:.whitespacesAndNewlines).first.map { "=+-@'＝＋－＠".contains($0) } ?? false
        let safe = unsafe || value.first == "\t" || value.first == "\r" ? "'" + value : value
        return "\"" + safe.replacingOccurrences(of:"\"",with:"\"\"") + "\""
    }
    private static func unquote(_ value: String) -> String { value.first == "'" ? String(value.dropFirst()) : value }
    public static func csv(_ items: [MediaItem]) throws -> Data {
        let extra = Set(items.flatMap { Array($0.log?.columns.keys ?? Dictionary<String,String>().keys) }).sorted()
        guard extra.count<=64 else { throw StudioError("追加列を 64 種類以内に絞ってください。") }
        var rows = [(header+extra.map { quote("Koma." + $0) }).joined(separator:",")]
        for m in items {
            let x = m.log ?? MediaLog()
            let fields = [m.id.uuidString,m.url.lastPathComponent,m.name,m.bin ?? "",String(x.rating),x.status.rawValue,x.color.rawValue] +
                x.fields + [m.isFavorite ? "1" : "0"]
            rows.append((fields+extra.map { x.columns[$0] ?? "" }).map(quote).joined(separator:","))
        }
        let data = Data(("\u{FEFF}" + rows.joined(separator:"\r\n") + "\r\n").utf8)
        guard items.count <= 100_000, data.count <= 64*1024*1024 else { throw StudioError("素材を絞ってから書き出してください。1 回に 10 万行、64 MB まで扱えます。") }
        return data
    }
    @discardableResult public static func apply(_ data: Data, to p: inout Project) throws -> Int {
        guard data.count <= 64*1024*1024, let text = String(data:data,encoding:.utf8) else { throw StudioError("64 MB 以下の UTF-8 の CSV を選んでください。") }
        let rows = try VariantTable.read(text, delimiter:",", maxRows:100_000, maxColumns:header.count+63, maxBytes:64*1024*1024)
        let suffix = Array((rows.first ?? []).dropFirst(header.count))
        let keys = suffix.map { String($0.dropFirst(5)) }
        guard let first = rows.first,Array(first.prefix(header.count)) == header,rows.count > 1,
              suffix.allSatisfy({ $0.hasPrefix("Koma.") }),keys.allSatisfy(MediaLog.validColumn),Set(keys).count == keys.count else { throw StudioError("「素材台帳」で出した CSV の見出しを残し、1 件以上の素材を指定してください。") }
        var next = p.media, seen = Set<UUID>()
        let index = Dictionary(next.enumerated().map { ($1.id,$0) },uniquingKeysWith:{ a,_ in a })
        for (line, row) in rows.enumerated().dropFirst() {
            let r = row.map(unquote)
            guard r.count == first.count, let id = UUID(uuidString:r[0]), let i = index[id],
                  seen.insert(id).inserted, r[1] == next[i].url.lastPathComponent else {
                throw StudioError("\(line+1) 行目の ID・ファイル名・重複を確認してください。元の台帳は変更していません。")
            }
            var x = next[i].log ?? MediaLog()
            guard !r[2].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, r[2].utf8.count <= 4096,
                  r[3].utf8.count <= 4096, let stars = Int(r[4]), (0...5).contains(stars),
                  let status = TakeRating(rawValue:r[5]), let label = LogLabel(rawValue:r[6]), r[15] == "0" || r[15] == "1" else {
                throw StudioError("\(line+1) 行目の名前・分類・評価・採否・色・お気に入りを確認してください。")
            }
            next[i].name = r[2]; next[i].bin = r[3].isEmpty ? nil : r[3]; next[i].isFavorite = r[15] == "1"
            x.rating = stars; x.status = status; x.color = label; x.keywords = r[7]
            x.reel = r[8]; x.camera = r[9]; x.lens = r[10]; x.scene = r[11]; x.shot = r[12]; x.take = r[13]; x.note = r[14]
            for (j,key) in keys.enumerated() {
                let v = r[header.count+j]
                x.columns[key] = v.isEmpty ? nil:v
            }
            next[i].log = x
            guard next[i].validLog else { throw StudioError("\(line+1) 行目に長すぎる項目があります。") }
        }
        p.media = next
        return seen.count
    }
}
