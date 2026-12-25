import Foundation

// MARK: - 保存と読み込み

public enum ProjectFile {
    public static let fileExtension = "koma"

    public enum LoadError: LocalizedError {
        case unreadable, newerFormat(Int)
        public var errorDescription: String? {
            switch self {
            case .unreadable: "プロジェクトを読み込めませんでした。ファイルが壊れているか、Koma のファイルではありません。"
            case .newerFormat(let v): "新しい版の Koma で保存されたプロジェクトです（形式 \(v)）。アプリを更新してください。"
            }
        }
    }

    public static func encode(_ project: Project) throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(project)
    }

    public static func decode(_ data: Data) throws -> Project {
        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LoadError.unreadable }
        let format = root["formatVersion"] as? Int ?? 1
        guard format <= Project.currentFormat else { throw LoadError.newerFormat(format) }
        fillDefaults(&root)
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        do { return try d.decode(Project.self, from: JSONSerialization.data(withJSONObject: root)) } catch { throw LoadError.unreadable }
    }

    public static func save(_ project: Project, to url: URL) throws { try encode(project).write(to: url, options: .atomic) }
    public static func load(_ url: URL) throws -> Project { try decode(Data(contentsOf: url)) }

    // MARK: 旧版の補完
    //
    // 項目が増えたあとも昔のファイルを開けるよう、足りないキーを初期値で埋めてから読む。

    private static func json<T: Encodable>(_ value: T) -> [String: Any] {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        return (try? JSONSerialization.jsonObject(with: e.encode(value))) as? [String: Any] ?? [:]
    }

    private static let projectDefaults: [String: Any] = {
        var p = json(Project(name: "")); p["tracks"] = [Any](); return p
    }()
    private static let trackDefaults = json(Track(kind: .video, name: ""))
    private static let clipDefaults: [String: Any] = {
        var c = json(Clip(content: .adjustment, start: 0, duration: 1)); c["content"] = nil; return c
    }()
    private static let mediaDefaults = json(MediaItem(kind: .photo, path: "", name: ""))
    private static let elementDefaults = json(TitleElement(kind: .text))

    static func merge(_ target: [String: Any], defaults: [String: Any], skip: Set<String> = []) -> [String: Any] {
        var out = target
        for (k, v) in defaults where !skip.contains(k) {
            if out[k] == nil { out[k] = v } else if let a = out[k] as? [String: Any], let b = v as? [String: Any] { out[k] = merge(a, defaults: b) }
        }
        return out
    }

    private static func fillDefaults(_ root: inout [String: Any]) {
        root = merge(root, defaults: projectDefaults)
        root["media"] = (root["media"] as? [[String: Any]] ?? []).map { merge($0, defaults: mediaDefaults) }
        root["tracks"] = (root["tracks"] as? [[String: Any]] ?? []).map { raw -> [String: Any] in
            var t = merge(raw, defaults: trackDefaults)
            t["clips"] = (t["clips"] as? [[String: Any]] ?? []).map { rawClip -> [String: Any] in
                var c = merge(rawClip, defaults: clipDefaults, skip: ["keyframes"])
                if c["keyframes"] == nil { c["keyframes"] = [String: Any]() }
                if var content = c["content"] as? [String: Any], var wrapper = content["title"] as? [String: Any], var spec = wrapper["_0"] as? [String: Any] {
                    spec["elements"] = (spec["elements"] as? [[String: Any]] ?? []).map { merge($0, defaults: elementDefaults) }
                    if spec["isRoll"] == nil { spec["isRoll"] = false }
                    wrapper["_0"] = spec; content["title"] = wrapper; c["content"] = content
                }
                return c
            }
            return t
        }
    }
}
