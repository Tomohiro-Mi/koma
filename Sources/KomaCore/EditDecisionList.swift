import Foundation

extension EditDocument {
    private static func line(_ value: String) -> String {
        value.components(separatedBy: .newlines).joined(separator: " ").replacingOccurrences(of: "\t", with:" ")
    }

    func edl() throws -> String {
        let cuts = events.filter { $0.lane == 0 }.sorted { $0.start < $1.start }
        guard !cuts.isEmpty, cuts.count <= 999, fps < 100 else { throw StudioError("CMX 3600 には 1〜999 個のメイン映像のカットと 100 fps 未満の設定が必要です。") }
        let drop = usesDropFrame && fps.allowsDropFrame
        func tc(_ f: Int) -> String { Timecode.smpte(f,fps:fps,drop:drop) }
        var out = ["TITLE: " + Self.line(title), drop ? "FCM: DROP FRAME" : "FCM: NON-DROP FRAME", "* KOMA FPS: \(fps)", "* KOMA START: " + tc(origin), ""]
        var reels = [String:Int]()
        for (n, c) in cuts.enumerated() {
            if reels[c.path] == nil { reels[c.path] = reels.count + 1 }
            let start = try Self.checkedFrames(c.source, fps)
            guard start + c.duration < 24*3600*fps, origin + c.end < 24*3600*fps else { throw StudioError("24 時間を超えるタイムコードは EDL に出力できません。") }
            out.append(String(format:"%03d  K%07d V     C        ",n+1,reels[c.path]!) + [start,start+c.duration,origin+c.start,origin+c.end].map(tc).joined(separator:" "))
            out.append("* FROM CLIP NAME: " + Self.line(URL(fileURLWithPath:c.path).lastPathComponent))
            out.append("* SOURCE FILE: " + Self.line(c.path))
            out.append("* KOMA NAME: " + Self.line(c.label))
            out.append("")
        }
        return out.joined(separator:"\n") + "\n"
    }

    static func readEDL(_ data: Data, _ folder: URL, _ fps: FrameRate) throws -> EditDocument {
        guard let str = String(data:data,encoding:.utf8) ?? String(data:data,encoding:.shiftJIS) else { throw StudioError("EDL を UTF-8 で保存してください。") }
        var doc = EditDocument("EDL",fps)
        let lines = str.replacingOccurrences(of:"\u{feff}",with:"").components(separatedBy:.newlines).map { $0.trimmingCharacters(in:.whitespaces) }
        var origin: Int?, unsupported = 0
        struct Pending {
            var reel: String, start: Int, duration: Int, source: Int, sound: Bool
            var name: String?, file: String?, label: String?
        }
        var next: Pending?
        func finish() throws {
            guard let n = next else { return }
            let path = n.file ?? n.name ?? n.reel
            let src = try resolve(path,folder)
            doc.events.append(Event(label:n.label ?? n.name ?? n.reel, path:src,lane:n.sound ? -1 : 0,
                                    start:n.start,duration:n.duration,source:Double(n.source)/Double(doc.fps),kind:n.sound ? .audio : .video))
            next = nil
        }
        for line in lines where !line.isEmpty {
            func tail(_ prefix: String) -> String? {
                line.uppercased().hasPrefix(prefix) ? String(line.dropFirst(prefix.count)).trimmingCharacters(in:.whitespaces) : nil
            }
            if let title = tail("TITLE:") { doc.title = title; continue }
            if let fcm = tail("FCM:") { doc.usesDropFrame = fcm.uppercased().hasPrefix("DROP"); continue }
            if let rate = tail("* KOMA FPS:"), let raw = Double(rate), let f = FrameRate(nearest:raw), (1...99).contains(f), doc.events.isEmpty, next == nil { doc.fps = f; continue }
            if let start = tail("* KOMA START:") { origin = Timecode.parse(start, fps:doc.fps,drop:doc.usesDropFrame); continue }
            if let file = tail("* SOURCE FILE:") { next?.file = file; continue }
            if let name = tail("* FROM CLIP NAME:") ?? tail("* TO CLIP NAME:") { next?.name = name; continue }
            if let label = tail("* KOMA NAME:") { next?.label = label; continue }
            guard line.first?.isNumber == true else { continue }
            try finish()
            let t = line.split(whereSeparator:\.isWhitespace).map(String.init)
            guard t.count >= 8 else { throw StudioError("EDL のイベント行を読み取れません。") }
            if t[1] == "BL" || t[1] == "BLACK" { continue }
            let times = t.suffix(4).compactMap { Timecode.parse($0,fps:doc.fps,drop:doc.usesDropFrame) }
            guard times.count == 4, times[1] >= times[0], times[3] >= times[2] else { throw StudioError("EDL の時刻と読み込み fps を確認してください。") }
            if t[3] != "C" || times[3]-times[2] != times[1]-times[0] { unsupported += 1 }
            if times[3] == times[2] { continue }
            next = Pending(reel:t[1],start:times[2],duration:times[3]-times[2],source:times[0],sound:!t[2].uppercased().contains("V"))
        }
        try finish()
        doc.origin = min(origin ?? doc.events.map(\.start).min() ?? 0,doc.events.map(\.start).min() ?? 0)
        for i in doc.events.indices { doc.events[i].start -= doc.origin }
        if unsupported > 0 { doc.notices.append("切り替えや速度差のある \(unsupported) 件をカットとして解釈しました。") }
        if doc.usesDropFrame { doc.notices.append("ドロップフレームの番号を復元しました。タイムラインは \(doc.fps) fps です。") }
        return doc
    }
}

public enum MarkerList {
    public static func text(_ p: Project, chapters: Bool = false) -> String {
        let sorted = p.markers.sorted { $0.frame < $1.frame }
        if chapters {
            return sorted.filter { $0.kind == .chapter }.map { m in
                let s = m.frame / p.fps
                return String(format:"%02d:%02d:%02d ", s / 3600, s / 60 % 60, s % 60) + m.name.components(separatedBy:.newlines).joined(separator:" ")
            }.joined(separator:"\n") + "\n"
        }
        return "Timecode,Kind,Name\n" + sorted.map { m in
            let s = m.name.components(separatedBy:.newlines).joined(separator:" ").replacingOccurrences(of:"\"",with:"\"\"")
            let safe = s.first.map { "=+-@\t".contains($0) } == true ? "'" + s : s
            return Timecode.smpte(m.frame,fps:p.fps) + "," + m.kind.rawValue + ",\"" + safe + "\""
        }.joined(separator:"\n") + "\n"
    }

    public static func parse(_ text: String, fps: FrameRate) throws -> [Marker] {
        var rows = [Marker]()
        for (index,line) in text.replacingOccurrences(of:"\u{FEFF}",with:"").components(separatedBy:.newlines).enumerated() {
            if line.trimmingCharacters(in:.whitespaces).isEmpty || line.hasPrefix("Timecode,") { continue }
            let fields = line.split(separator:",",maxSplits:2,omittingEmptySubsequences:false).map(String.init)
            if fields.count == 3, let frame = Timecode.parse(fields[0],fps:fps), let kind = Marker.Kind(rawValue:fields[1]) {
                var name = fields[2]
                if name.count >= 2, name.first == "\"",name.last == "\"" { name = String(name.dropFirst().dropLast()).replacingOccurrences(of:"\"\"",with:"\"") }
                rows.append(Marker(frame:frame,kind:kind,name:name))
            } else {
                let pair = line.split(maxSplits:1,whereSeparator:\.isWhitespace)
                guard pair.count == 2, let f = Timecode.parse(String(pair[0]) + ":00", fps:fps) else { throw StudioError("マーカーの \(index+1) 行目を確認してください。") }
                rows.append(Marker(frame:f,kind:.chapter,name:String(pair[1])))
            }
        }
        guard !rows.isEmpty, rows.count <= 100_000 else { throw StudioError("マーカーは 1〜100,000 件にしてください。") }
        return rows
    }
}

