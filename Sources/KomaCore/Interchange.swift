import Foundation

public struct StudioError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public extension Timecode {
    /// 整数のフレーム番号と表示上のラベルを分ける。DF では毎 10 分以外の分頭で 2 または 4 番飛ばす。
    static func smpte(_ frame: Int, fps: FrameRate, drop: Bool = false) -> String {
        guard (1...1000).contains(fps) else { return "—" }
        let d = drop && fps.allowsDropFrame ? fps.base / 15 : 0
        var f = min(max(frame, 0), Int(Int32.max))
        if d > 0 {
            let block = fps * 600 - d * 9
            f += d * 9 * (f / block) + d * (max(0, f % block - d) / (fps * 60 - d))
        }
        let s = f / fps
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) + (d == 0 ? ":" : ";") + String(format: "%02d", f % fps)
    }
    static func parse(_ text: String, fps: FrameRate, drop: Bool = false) -> Int? {
        guard (1...1000).contains(fps) else { return nil }
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(omittingEmptySubsequences: false, whereSeparator: { $0 == ":" || $0 == ";" })
        guard (1...4).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              parts.allSatisfy({ (0...Int(Int32.max)).contains(Int($0) ?? -1) }) else { return nil }
        if parts.count == 1 { return Int(parts[0]) }
        let p = Array(repeating: 0, count: 4-parts.count) + parts.compactMap { Int($0) }
        let d = (drop || text.contains(";")) && fps.allowsDropFrame ? fps.base/15 : 0
        guard p[1] < 60, p[2] < 60, p[3] < fps.base, p[1] % 10 == 0 || p[2] > 0 || p[3] >= d else { return nil }
        let minutes = p[0]*60 + p[1]
        let f = (minutes*60+p[2])*fps + p[3] - d*(minutes-minutes/10)
        return f <= Int(Int32.max) ? f : nil
    }
}

/// 他社のファイルに埋め込まれた素材を自動的に開かず、構造を先に読み取る。
public struct EditDocument: Sendable {
    public enum Format: String, CaseIterable, Identifiable, Sendable {
        case fcpxml, otio, edl
        public var id: String { rawValue }
        public var label: String { switch self { case .fcpxml: "Final Cut Pro XML"; case .otio: "OpenTimelineIO"; case .edl: "CMX 3600 EDL" } }
    }
    public struct Event: Sendable, Equatable {
        public var label: String, path: String, lane: Int, start: Int, duration: Int, source: Double
        public var kind: MediaKind
        public var audio = true
        public var role = AudioRole.original
        public var end: Int { start + duration }
    }
    public var title: String
    public var fps: FrameRate
    public var width: Int = 1920, height: Int = 1080
    public var events: [Event] = []
    public var markers: [Marker] = []
    public var notices: [String] = []
    var sources: [String:MediaItem] = [:]
    public var sourceRate: Double?
    public var origin = 0
    public var usesDropFrame = false
    public var duration: Int { events.map(\.end).max() ?? 0 }
    public var paths: [String] { Array(Set(events.map(\.path))).sorted() }

    init(_ name: String, _ rate: FrameRate) { title = name; fps = rate }

    public init(_ project: Project, format: Format) {
        self.init(project.name, project.fps)
        origin = project.settings.timecodeOffset ?? 0
        width = project.settings.width; height = project.settings.height; markers = project.markers
        let assets = Dictionary(uniqueKeysWithValues: project.media.map { ($0.id,$0) })
        var skipped = 0, generated = 0, retimed = 0, v = 0, a = 0
        for track in project.tracks {
            let video = track.kind == .video
            if video { v += 1 } else { a += 1 }
            let lane = video ? v-1 : -a
            for c in track.clips where c.isEnabled {
                guard !track.isHidden, !(track.isMuted && !video), format != .edl || lane == 0 else { skipped += 1; continue }
                guard case .media(let id) = c.content, let m = assets[id], m.path.hasPrefix("/") else { generated += 1; continue }
                if c.isFrozen || c.speed != 1 || c.isReversed || c.hasTimeCurve { retimed += 1 }
                sources[m.path] = m
                let sound = (m.hasAudio || m.kind == .audio) && !c.audio.isMuted && !track.isMuted && c.audio.volume > 0
                events.append(Event(label: c.name.isEmpty ? m.name : c.name, path: m.path, lane: lane, start: c.start, duration: c.duration,
                                    source: max(0,c.sourceStart), kind: m.kind, audio: sound, role: c.audio.role))
            }
        }
        if skipped > 0 { notices.append("\(skipped) 件は非表示、消音または対象外のトラックです。") }
        if generated > 0 { notices.append("題字・立体・内蔵音源など \(generated) 件は元ファイルがないため転送されません。") }
        if retimed > 0 { notices.append("速度変更・静止・逆再生 \(retimed) 件を等速のカットにします。素材の終端を越える場合があります。") }
        notices.append("カットの位置と素材を渡します。合成、切り替え、色、音量は完成映像で確認してください。")
        if format == .edl { notices.append("EDL はメイン映像のカットのみです。") }
        events.sort { ($0.start,$0.lane) < ($1.start,$1.lane) }
    }

    public func encoded(_ format: Format) throws -> Data {
        try validate()
        switch format {
        case .edl: return Data(try edl().utf8)
        case .fcpxml: return Data(try fcpxml().utf8)
        case .otio: return try otio()
        }
    }
    public static func read(_ data: Data, format: Format, folder: URL, fps: FrameRate = 30) throws -> EditDocument {
        guard (1...240).contains(fps), data.count <= 48*1024*1024 else { throw StudioError("48 MB 以下の編集データと正しいフレームレートが必要です。") }
        var doc: EditDocument
        switch format {
        case .edl: doc = try readEDL(data, folder, fps)
        case .otio: doc = try readOTIO(data, folder, fps)
        case .fcpxml: doc = try readXML(data, folder, fps)
        }
        try doc.validate()
        doc.events.sort { ($0.start, $0.lane) < ($1.start, $1.lane) }
        doc.notices.append("変換したカットを新しい作品として開きます。元のソフト固有の合成・効果は含みません。")
        return doc
    }

    private func validate() throws {
        guard !events.isEmpty else { throw StudioError("ファイルを参照するカットがありません。素材のある作品を選ぶか、完成動画を出力してください。") }
        guard events.count <= 80_000, (1...240).contains(fps), (1...16384).contains(width), (1...16384).contains(height),
              events.allSatisfy({ e in
                  (0...Int(Int32.max)).contains(e.start) && e.duration > 0 && e.duration <= Int(Int32.max) - e.start &&
                  (0...Double(Int32.max)).contains(e.source) && !e.path.isEmpty && !e.path.contains("\0") && (-1000...1000).contains(e.lane)
              }), markers.allSatisfy({ (0...Int(Int32.max)).contains($0.frame) }) else {
            throw StudioError("時刻、トラックまたはサイズの範囲を確認してください。")
        }
    }

    public func project(matching known: [String:MediaItem] = [:]) throws -> Project {
        try validate()
        var p = Project(name: String(title.prefix(110)), settings: .init(width:width,height:height,fps:fps))
        if p.name.isEmpty { p.name = "読み込んだ編集" }
        p.isMagnetic = false; p.markers = markers
        p.settings.timecodeOffset = origin > 0 ? origin : nil
        var items: [String:MediaItem] = [:], lanes: [Int:[Track]] = [:]
        for e in events.sorted(by: { $0.start < $1.start }) {
            var item = items[e.path] ?? known[e.path] ?? MediaItem(kind:e.kind, path:e.path, name: URL(fileURLWithPath:e.path).deletingPathExtension().lastPathComponent,
                                                                 duration:0, width:width, height:height, fps:Double(fps), hasAudio:e.audio || e.kind == .audio)
            if known[e.path] == nil {
                item.duration = max(item.duration, e.source + Double(e.duration)/Double(fps))
                item.hasAudio = item.hasAudio || e.audio
            }
            items[e.path] = item
            var c = Clip(content:.media(item.id), start:e.start, duration:e.duration, name:e.label)
            c.sourceStart = e.source; c.audio.isMuted = !e.audio; c.audio.role = e.role; c.fit = .fit
            let video = e.lane >= 0
            if let slot = lanes[e.lane]?.firstIndex(where: { ($0.clips.last?.end ?? 0) <= e.start }) {
                lanes[e.lane]![slot].clips.append(c)
            } else {
                guard lanes[e.lane, default: []].count < 100 else { throw StudioError("同時に重なるカットが多すぎます。") }
                lanes[e.lane, default: []].append(Track(kind: video ? .video : .audio, name: video ? "映像 \(e.lane+1)" : "音声 \(-e.lane)", clips:[c]))
            }
        }
        var seen = Set<UUID>()
        p.media = paths.compactMap { items[$0] }.filter { seen.insert($0.id).inserted }
        p.tracks = lanes.keys.sorted { $0 >= 0 && $1 >= 0 ? $0 < $1 : $0 > $1 }.flatMap { lanes[$0]! }
        if p.videoTracks.isEmpty { p.tracks.insert(Track(kind:.video,name:"メイン"),at:0) }
        if p.audioTracks.isEmpty { p.tracks.append(Track(kind:.audio,name:"音声 1")) }
        return p
    }

    static func resolve(_ path: String, _ folder: URL) throws -> String {
        let path = path.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !path.isEmpty, !path.contains("\0"), path.utf8.count < 8192 else { throw StudioError("素材の場所を読み取れません。") }
        if let url = URL(string:path), let scheme = url.scheme {
            guard scheme.lowercased() == "file", url.host == nil || url.host == "" || url.host == "localhost",
                  url.path.hasPrefix("/") else { throw StudioError("外部 URL の素材は開けません。ローカルの素材に変換してください。") }
            return url.standardizedFileURL.path
        }
        guard !path.hasPrefix("//") else { throw StudioError("外部サーバーの参照は現在読み込めません。") }
        return URL(fileURLWithPath:path,relativeTo:folder).standardizedFileURL.path
    }
    static func checkedFrames(_ seconds: Double, _ rate: FrameRate) throws -> Int {
        let x = (seconds * Double(rate)).rounded()
        guard x.isFinite, abs(x) <= Double(Int32.max) else { throw StudioError("時刻が範囲を超えています。") }
        return Int(x)
    }
}

