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
        var saved = project
        // 読み込んだ旧プロジェクトでも、拡張データを旧版が黙って落とさないよう版を付け直す。
        saved.formatVersion = Project.currentFormat
        return try e.encode(saved)
    }

    public static func decode(_ data: Data) throws -> Project {
        // 現行形式では JSON の辞書化・全項目の再構築を省ける。
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        if let p = try? d.decode(Project.self, from: data) {
            return try checked(p)
        }
        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LoadError.unreadable }
        let format = root["formatVersion"] as? Int ?? 1
        guard format <= Project.currentFormat else { throw LoadError.newerFormat(format) }
        // 壊れた配列を空のプロジェクトとして復元し、元の内容を上書きしない。
        guard let tracks = root["tracks"] as? [[String: Any]],
              tracks.allSatisfy({ $0["clips"] == nil || $0["clips"] is [[String: Any]] }),
              root["media"] == nil || root["media"] is [[String: Any]] else { throw LoadError.unreadable }
        root["formatVersion"] = format
        fillDefaults(&root)
        do { return try checked(d.decode(Project.self, from: JSONSerialization.data(withJSONObject: root))) }
        catch { throw LoadError.unreadable }
    }

    /// 読み込み時にタイムコードの分母、整数演算の範囲、参照の一意性を確認する。
    /// 見つからないメディア自体は接続し直せるので、ここでは除外しない。
    private static func checked(_ p: Project, full:Bool = true) throws -> Project {
        guard p.formatVersion <= Project.currentFormat else { throw LoadError.newerFormat(p.formatVersion) }
        let limit = Int(Int32.max)
        guard p.formatVersion >= 1, (1...1000).contains(p.fps), (0...limit).contains(p.settings.timecodeOffset ?? 0),
              (1...65536).contains(p.settings.width), (1...65536).contains(p.settings.height),
              Set(p.tracks.map(\.id)).count == p.tracks.count,
              (!full || p.mix.channels.values.allSatisfy(\.valid)),
              (!full || p.mix.submix.map { (try? $0.validate()) != nil } != false),
              Set(p.media.map(\.id)).count == p.media.count,
              p.media.allSatisfy(\.validLog), p.validMediaQueries,
              p.media.allSatisfy({ $0.squeeze.map { (0.25...4).contains($0) } ?? true }),
              p.screenplay?.isValid != false, p.spatial?.isValid != false, p.voiceCues?.allSatisfy(\.isValid) != false,
              Set(p.markers.map(\.id)).count == p.markers.count,
              p.markers.allSatisfy({ (0...limit).contains($0.frame) }),
              p.media.allSatisfy({ (0...Double(limit)).contains($0.duration) && !$0.path.contains("\0") })
        else { throw LoadError.unreadable }
        if full { try p.colorFlow?.validate() }
        var clips = Set<UUID>()
        for track in p.tracks {
            guard track.renderParent == nil else { throw LoadError.unreadable }
            for c in track.clips {
                try c.scene?.validate()
                try c.timeMap?.validate()
                for e in c.title?.elements ?? [] { try e.validateTypography() }
                try c.graphic?.art?.validate()
                try c.gradeGraph?.validate()
                guard c.reframe?.valid != false, c.audio.patch.valid,
                      clips.insert(c.id).inserted, (0...limit).contains(c.start),
                      c.duration > 0, c.duration <= limit-c.start,
                      abs(c.sourceStart) <= Double(limit), c.speed > 0, c.speed <= 1_000_000,
                      abs(Double(c.transition?.duration ?? 0)) <= Double(limit)
                else { throw LoadError.unreadable }
            }
        }
        try p.validateLayers()
        if full && (p.sequenceBank != nil || p.tracks.contains(where:{ $0.clips.contains(where:{ $0.sequenceID != nil }) })) {
            try p.checkSequenceLinks()
            for seq in p.sequenceBank ?? [] {
                var other = p; other.tracks = seq.tracks; other.markers = seq.markers; other.media = []
                _ = try checked(other,full:false)
            }
        }
        return p
    }

    static func encode(_ project: Project, relativeTo file: URL?) throws -> Data {
        var disk = project
        if let url = file, disk.usesRelativePaths == true {
            let root = url.deletingLastPathComponent().standardizedFileURL
            disk.transformFilePaths { path, kind in
                guard path.hasPrefix("/") else { return path }
                let file = URL(fileURLWithPath: path).standardizedFileURL
                guard file.deletingLastPathComponent().path == root.appendingPathComponent(kind).path else { return path }
                return "./" + kind + "/" + file.lastPathComponent
            }
        }
        return try encode(disk)
    }

    /// 「別名で保存」や履歴からの復元でも、保存先のバージョンを直接確認する。
    /// 旧版は再エンコードせず保管し、コピーに失敗したら元のファイルを変更しない。
    public static func save(_ project: Project, to url: URL) throws {
        let data = try encode(project, relativeTo: url)
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            struct Header: Decodable { let formatVersion: Int? }
            let previous = try Data(contentsOf: url, options: .mappedIfSafe)
            let version = previous.isEmpty ? Project.currentFormat : (try JSONDecoder().decode(Header.self, from: previous).formatVersion ?? 1)
            guard version <= Project.currentFormat else { throw LoadError.newerFormat(version) }
            if version < Project.currentFormat {
                let folder = url.deletingLastPathComponent().appendingPathComponent("Koma \(version) バックアップ", isDirectory: true)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                var target = folder.appendingPathComponent(url.lastPathComponent)
                var index = 2
                while fm.fileExists(atPath: target.path) {
                    if fm.contentsEqual(atPath: target.path, andPath: url.path) { break }
                    target = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent + " \(index).koma")
                    index += 1
                }
                if !fm.fileExists(atPath: target.path) { try fm.copyItem(at: url, to: target) }
            }
        }
        try data.write(to: url, options: .atomic)
    }
    public static func load(_ url: URL) throws -> Project {
        try decode(Data(contentsOf: url), relativeTo: url)
    }

    static func decode(_ data: Data, relativeTo file: URL?) throws -> Project {
        var project = try decode(data)
        if let url = file, project.usesRelativePaths == true {
            let root = url.deletingLastPathComponent().standardizedFileURL
            let actual = root.resolvingSymlinksInPath().path
            try project.transformFilePaths { path, kind in
                if path.hasPrefix("/") || path.hasPrefix("builtin:") { return path }
                let prefix = "./" + kind + "/"
                guard path.hasPrefix(prefix) else { throw LoadError.unreadable }
                let name = String(path.dropFirst(prefix.count))
                guard !name.isEmpty, !name.contains("/"), !name.contains("\0"), name != ".", name != ".." else { throw LoadError.unreadable }
                let file = root.appendingPathComponent(kind).appendingPathComponent(name)
                guard file.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().path == actual else {
                    throw LoadError.unreadable
                }
                return file.path
            }
        }
        return project
    }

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
        func identified(_ value: [String: Any]) -> [String: Any] {
            guard value["id"] == nil else { return value }
            var fresh = value
            fresh["id"] = UUID().uuidString
            return fresh
        }
        root = merge(identified(root), defaults: projectDefaults)
        root["media"] = (root["media"] as? [[String: Any]] ?? []).map { merge(identified($0), defaults: mediaDefaults) }
        root["tracks"] = (root["tracks"] as? [[String: Any]] ?? []).map { raw -> [String: Any] in
            var t = merge(identified(raw), defaults: trackDefaults)
            t["clips"] = (t["clips"] as? [[String: Any]] ?? []).map { rawClip -> [String: Any] in
                var c = merge(identified(rawClip), defaults: clipDefaults, skip: ["keyframes"])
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

public extension Project {
    /// ファイルを直接参照する箇所を 1 か所で扱う。内蔵音源と埋め込まれた立体は外部ファイルを持たない。
    mutating func transformFilePaths(_ path: (String, String) throws -> String) rethrows {
        for i in media.indices where !media[i].path.hasPrefix("builtin:") {
            media[i].path = try path(media[i].path, "Media")
        }
        func change(_ tracks:inout [Track],using path:(String,String)throws -> String) rethrows {
            for t in tracks.indices {
                for c in tracks[t].clips.indices {
                    if let lut = tracks[t].clips[c].lutPath, !lut.isEmpty {
                        tracks[t].clips[c].lutPath = try path(lut,"LUT")
                    }
                }
            }
        }
        try change(&tracks,using:path)
        for i in sequenceBank?.indices ?? 0..<0 { try change(&sequenceBank![i].tracks,using:path) }
    }
}
