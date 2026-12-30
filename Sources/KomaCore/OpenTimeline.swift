import Foundation

extension EditDocument {
    private typealias JSON = [String:Any]
    func otio() throws -> Data {
        func t(_ value: Double) -> JSON { ["OTIO_SCHEMA":"RationalTime.1","rate":Double(fps),"value":value] }
        func span(_ start: Double, _ duration: Int) -> JSON { ["OTIO_SCHEMA":"TimeRange.1","start_time":t(start),"duration":t(Double(duration))] }
        func base(_ schema: String, _ name: String) -> JSON {
            ["OTIO_SCHEMA":schema,"name":name,"metadata":JSON(),"effects":[],"markers":[],"enabled":true,"color":NSNull(),"source_range":NSNull()]
        }
        let durationByPath = Dictionary(grouping:events,by:\.path).mapValues { group in
            group.map { $0.source * Double(fps) + Double($0.duration) }.max() ?? 1
        }
        var tracks = [JSON]()
        func track(_ clips: [Event],_ label: String,_ video: Bool, linked: Bool = false) throws {
            guard !clips.isEmpty else { return }
            var items: [JSON] = [], cursor = 0
            for e in clips.sorted(by: { $0.start < $1.start }) {
                guard cursor <= e.start else { throw StudioError("同じトラックに重なるクリップがあります。トラックを分けてください。") }
                if cursor < e.start {
                    var gap = base("Gap.1","")
                    gap["source_range"] = span(0,e.start-cursor)
                    items.append(gap)
                }
                var clip = base("Clip.2",e.label)
                let ref: JSON = ["OTIO_SCHEMA":"ExternalReference.1", "name":URL(fileURLWithPath:e.path).lastPathComponent, "metadata":JSON(),
                                 "available_range":span(0,Int(ceil(max(durationByPath[e.path] ?? 1, min(Double(Int32.max), (sources[e.path]?.duration ?? 0) * Double(fps)))))), "available_image_bounds":NSNull(),
                                 "target_url":URL(fileURLWithPath:e.path).absoluteString]
                clip["source_range"] = span(e.source * Double(fps),e.duration)
                clip["active_media_reference_key"] = "DEFAULT_MEDIA"
                clip["media_references"] = ["DEFAULT_MEDIA":ref]
                clip["metadata"] = ["Koma":["kind":e.kind.rawValue,"role":e.role.rawValue,"paired":linked] as JSON]
                items.append(clip)
                cursor = e.end
            }
            var tr = base("Track.1",label)
            tr["kind"] = video ? "Video" : "Audio"
            tr["children"] = items
            tracks.append(tr)
        }
        let lanes = Dictionary(grouping:events,by:\.lane)
        let video = lanes.keys.filter { $0 >= 0 }.sorted()
        for lane in video { try track(lanes[lane]!,"V\(lane+1)",true) }
        for lane in video { try track(lanes[lane]!.filter(\.audio),"V\(lane+1) 音声",false,linked:true) }
        for lane in lanes.keys.filter({ $0 < 0 }).sorted(by:>) { try track(lanes[lane]!,"A\(-lane)",false) }
        var stack = base("Stack.1","tracks"); stack["children"] = tracks
        stack["markers"] = markers.map { m -> JSON in
            ["OTIO_SCHEMA":"Marker.2","marked_range":span(Double(m.frame),1),"color":m.kind == .chapter ? "PURPLE" : m.kind == .beat ? "GREEN" : "YELLOW",
             "name":m.name,"comment":"","metadata":["Koma":["kind":m.kind.rawValue]]]
        }
        let doc: JSON = ["OTIO_SCHEMA":"Timeline.1","name":title, "tracks":stack, "global_start_time":t(Double(origin)),
                         "metadata":["Koma":["width":width,"height":height,"fps":Double(fps)]]]
        return try JSONSerialization.data(withJSONObject:doc,options:[.sortedKeys,.withoutEscapingSlashes,.prettyPrinted])
    }

    static func readOTIO(_ data: Data, _ folder: URL, _ fallback: FrameRate) throws -> EditDocument {
        let bad = StudioError("OTIO のタイムラインを確認してください。")
        func schema(_ j: JSON) -> String { String((j["OTIO_SCHEMA"] as? String ?? "").prefix { $0 != "." }) }
        func meta(_ j: JSON) -> JSON { (j["metadata"] as? JSON)?["Koma"] as? JSON ?? [:] }
        func time(_ object: Any?) throws -> Double {
            guard let j = object as? JSON, let rate = j["rate"] as? Double, let value = j["value"] as? Double,
                  rate > 0, rate <= 1_000_000, value.isFinite, abs(value/rate) <= Double(Int32.max) else { throw bad }
            return value/rate
        }
        guard let root = try JSONSerialization.jsonObject(with:data) as? JSON, schema(root) == "Timeline", let stack = root["tracks"] as? JSON,
              let tracks = stack["children"] as? [JSON], tracks.count <= 1000 else { throw bad }
        let sample = tracks.lazy.compactMap { ($0["children"] as? [JSON])?.first?["source_range"] as? JSON }.first
        let rawRate = (root["global_start_time"] as? JSON)?["rate"] as? Double ?? (sample?["duration"] as? JSON)?["rate"] as? Double ?? Double(fallback)
        let rate = (1...240).contains(rawRate.rounded()) ? FrameRate(nearest:rawRate,tolerance:0.5) ?? fallback : fallback
        var doc = EditDocument(root["name"] as? String ?? "OTIO", rate)
        doc.width = meta(root)["width"] as? Int ?? 1920; doc.height = meta(root)["height"] as? Int ?? 1080
        if root["global_start_time"] is JSON { doc.origin = max(0,try checkedFrames(time(root["global_start_time"]),rate)) }
        if abs(rawRate-Double(rate)) > 0.002 { doc.sourceRate = rawRate; doc.notices.append("\(rawRate) fps の時刻を \(rate) fps のフレームに合わせます。") }
        func markers(_ j: JSON, shift: Double) throws {
            for mark in j["markers"] as? [JSON] ?? [] {
                guard let span = mark["marked_range"] as? JSON else { continue }
                let f = try checkedFrames(time(span["start_time"]) + shift,rate)
                if f >= 0 { doc.markers.append(Marker(frame:f,kind:Marker.Kind(rawValue:meta(mark)["kind"] as? String ?? "") ?? .note,name:mark["name"] as? String ?? "")) }
            }
        }
        try markers(stack, shift:0)
        var v = 0, a = 0, omitted = 0, transitions = 0
        for track in tracks {
            guard schema(track) == "Track", let clips = track["children"] as? [JSON] else { throw StudioError("入れ子の OTIO はトラック単位で書き出してください。") }
            let video = (track["kind"] as? String)?.lowercased() != "audio"
            let lane = video ? v : -(a+1)
            let countBefore = doc.events.count
            if video { v += 1 }
            guard track["enabled"] as? Bool != false else { omitted += 1; continue }
            let trim = track["source_range"] as? JSON
            let lo = try trim.map { try time($0["start_time"]) } ?? 0
            let hi = try trim.map { try time($0["duration"]) } ?? Double(Int32.max)
            try markers(track,shift:-lo)
            var pos = -lo
            for child in clips {
                if schema(child) == "Transition" { transitions += 1; continue }
                let refs = child["media_references"] as? [String:JSON]
                let ref = refs?[child["active_media_reference_key"] as? String ?? "DEFAULT_MEDIA"] ?? child["media_reference"] as? JSON
                let available = ref?["available_range"] as? JSON
                guard let span = child["source_range"] as? JSON ?? available else { throw StudioError("OTIO に長さのない項目があります。範囲を指定してください。") }
                let duration = try time(span["duration"])
                guard duration >= 0 else { throw bad }
                defer { pos += duration }
                if schema(child) == "Gap" || pos + duration <= 0 || pos >= hi { continue }
                guard schema(child) == "Clip", let raw = ref?["target_url"] as? String, child["enabled"] as? Bool != false else { omitted += 1; continue }
                let url = try resolve(raw,folder)
                let mediaStart = try available.map { try time($0["start_time"]) } ?? 0
                let source = try time(span["start_time"])
                try markers(child,shift:pos-source)
                let start = try checkedFrames(max(0,pos),rate), end = try checkedFrames(min(hi,pos+duration),rate)
                guard end > start else { continue }
                let kind = MediaKind(rawValue:meta(child)["kind"] as? String ?? "") ?? (video ? .video : .audio)
                let item = Event(label:child["name"] as? String ?? URL(fileURLWithPath:url).lastPathComponent,
                                 path:url,lane:lane,start:start,duration:end-start,source:max(0,source-mediaStart-min(0,pos)),
                                 kind:kind,audio:!video,role:AudioRole(rawValue:meta(child)["role"] as? String ?? "") ?? .original)
                if !video && meta(child)["paired"] as? Bool == true,
                   let pair = doc.events.firstIndex(where: { $0.lane >= 0 && !$0.audio && $0.path == item.path && $0.start == start && $0.end == end && abs($0.source-item.source) < 0.0001 }) {
                    doc.events[pair].audio = true
                } else { doc.events.append(item) }
            }
            if !video && doc.events.count > countBefore { a += 1 }
        }
        if omitted > 0 { doc.notices.append("無効または外部参照のない \(omitted) 個の項目を省きました。") }
        if transitions > 0 { doc.notices.append("\(transitions) 個の切り替えをカットにしました。") }
        return doc
    }
}
