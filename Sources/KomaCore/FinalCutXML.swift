import Foundation

enum EditXML {
    static func escape(_ text: String) -> String {
        let cleaned = String(text.unicodeScalars.filter { $0.value >= 32 || [9,10,13].contains($0.value) })
        return cleaned.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;")
            .replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;")
            .replacingOccurrences(of:"\n",with:"&#10;").replacingOccurrences(of:"\r",with:"&#13;")
    }
    static func root(_ data: Data) throws -> XMLElement {
        guard data.count < 48*1024*1024, let s = String(data:data,encoding:.utf8), !s.contains("\0"),
              !s.localizedCaseInsensitiveContains("<!ENTITY"), !s.localizedCaseInsensitiveContains("<!ATTLIST"),
              !s.localizedCaseInsensitiveContains("<!ELEMENT") else { throw StudioError("外部定義を含まない UTF-8 の XML を選んでください。") }
        let xml = s.replacingOccurrences(of:"<!DOCTYPE fcpxml>",with:"")
        guard !xml.localizedCaseInsensitiveContains("<!DOCTYPE") else { throw StudioError("外部定義は読み込めません。") }
        let doc = try XMLDocument(data:Data(xml.utf8),options:[.nodeLoadExternalEntitiesNever])
        guard let root = doc.rootElement(), let copy = root.copy() as? XMLElement else { throw StudioError("XML の内容がありません。") }
        return copy
    }
}
extension XMLElement {
    func field(_ name: String) -> String? { attribute(forName:name)?.stringValue }
    var nodes: [XMLElement] { children?.compactMap { $0 as? XMLElement } ?? [] }
    func childrenNamed(_ key: String) -> [XMLElement] { nodes.filter { $0.localName == key } }
}

extension EditDocument {
    func fcpxml() throws -> String {
        let x = EditXML.escape
        func sec(_ f:Int) -> String { !fps.isNTSC && f % fps == 0 ? "\(f / fps)s" : "\(f*fps.tick)/\(fps.timescale)s" }
        func real(_ seconds:Double) -> String {
            let frame = (seconds * Double(fps)).rounded()
            return abs(frame/Double(fps)-seconds) < 1e-8 ? sec(Int(frame)) : "\(Int64((seconds*1_000_000).rounded()))/1000000s"
        }
        func format(_ id:String,_ w:Int,_ h:Int,_ rate:Double) -> String {
            let base = (rate*1001).rounded()
            let frame = abs(rate - rate.rounded()) < 0.0001 ? "1/\(Int(rate.rounded()))s" : "1001/\(Int(base))s"
            return "<format id=\"\(id)\" frameDuration=\"\(frame)\" width=\"\(w)\" height=\"\(h)\" colorSpace=\"1-1-1 (Rec. 709)\"/>"
        }
        var resources = [format("r1",width,height,Double(fps))], ids = [String:String]()
        let byFile = Dictionary(grouping:events,by:\.path)
        for (idx,path) in byFile.keys.sorted().enumerated() {
            guard let group = byFile[path], let sample = group.first else { continue }
            let m = sources[path], id = "a\(idx+1)", kind = m?.kind ?? sample.kind
            ids[path] = id
            let audio = m?.hasAudio == true || kind == .audio || group.contains(where:\.audio)
            var extra = ""
            if kind != .audio {
                let rate = m?.fps ?? 0
                let key = "f\(idx+1)"
                resources.append(format(key,max(1,m?.width ?? width),max(1,m?.height ?? height),rate >= 1 && rate <= 240 ? rate : Double(fps)))
                extra += " hasVideo=\"1\" format=\"\(key)\""
            }
            if audio { extra += " hasAudio=\"1\"" }
            let available = group.map { $0.source + Double($0.duration)/Double(fps) }.max() ?? 1
            let length = (m?.duration ?? 0) > 0 ? m!.duration : available
            let media = URL(fileURLWithPath:path)
            resources.append("<asset id=\"\(id)\" name=\"\(x(media.lastPathComponent))\" start=\"0s\" duration=\"\(real(length))\"\(extra)><media-rep kind=\"original-media\" src=\"\(x(media.absoluteString))\"/></asset>")
        }
        func startTag(_ c:Event,_ offset:Double,connected:Bool) -> String {
            let lane = connected ? " lane=\"\(c.lane)\"" : ""
            let role = switch c.role { case .voice,.original: "dialogue"; case .music: "music"; case .effect: "effects" }
            let audio = c.audio ? " audioRole=\"\(role)\"" : ""
            let src = c.lane < 0 ? " srcEnable=\"audio\"" : !c.audio && c.kind == .video ? " srcEnable=\"video\"" : ""
            return "<asset-clip ref=\"\(ids[c.path]!)\" name=\"\(x(c.label))\" offset=\"\(real(offset))\" start=\"\(real(c.source))\" duration=\"\(sec(c.duration))\"\(lane)\(audio)\(src)>"
        }
        let primary = events.filter { $0.lane == 0 }.sorted { $0.start < $1.start }
        let rest = events.filter { $0.lane != 0 }.sorted { $0.start < $1.start }
        var spans = [(Int,Int,Event?)](), pos = 0
        for c in primary {
            guard pos <= c.start else { throw StudioError("メイン映像の重複を解消してください。") }
            if c.start > pos { spans.append((pos,c.start,nil)) }
            spans.append((c.start,c.end,c)); pos = c.end
        }
        if pos < duration { spans.append((pos,duration,nil)) }
        var spine = "", next = 0, mi = 0
        let marks = markers.sorted { $0.frame < $1.frame }
        for (start,end,clip) in spans {
            let anchor = clip?.source ?? 0
            if let c = clip { spine += startTag(c,Double(start+origin)/Double(fps),connected:false) }
            else { spine += "<gap name=\"Gap\" offset=\"\(sec(start+origin))\" start=\"0s\" duration=\"\(sec(end-start))\">" }
            while next < rest.count, rest[next].start < end {
                let c = rest[next]; next += 1
                spine += startTag(c,anchor+Double(c.start-start)/Double(fps),connected:true) + "</asset-clip>"
            }
            while mi < marks.count, marks[mi].frame < end {
                let m = marks[mi]; mi += 1
                let tag = m.kind == .chapter ? "chapter-marker" : "marker"
                let note = m.kind == .beat ? " note=\"Koma beat\"" : ""
                spine += "<\(tag) start=\"\(real(anchor+Double(m.frame-start)/Double(fps)))\" duration=\"\(sec(1))\" value=\"\(x(m.name))\"\(note)/>"
            }
            spine += clip == nil ? "</gap>\n" : "</asset-clip>\n"
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.10">
        <resources>\(resources.joined(separator:"\n"))</resources>
        <library><event name="Koma"><project name="\(x(title))">
        <sequence format="r1" duration="\(sec(duration))" tcStart="\(sec(origin))" tcFormat="NDF">
        <spine>\(spine)</spine></sequence></project></event></library></fcpxml>
        """
    }


    static func xmlSeconds(_ text: String?, fallback: Double = 0) throws -> Double {
        guard var s = text else { return fallback }
        if s.last == "s" { s.removeLast() }
        let parts = s.split(separator:"/",omittingEmptySubsequences:false)
        guard (1...2).contains(parts.count), let n = Double(parts[0]),
              let d = parts.count == 2 ? Double(parts[1]) : 1, n.isFinite, d.isFinite, d > 0, abs(n/d) <= Double(Int32.max) else {
            throw StudioError("XML に正しくない時刻があります。")
        }
        return n / d
    }

    static func readXML(_ data:Data, _ folder:URL, _ fallback:FrameRate) throws -> EditDocument {
        let xml = try EditXML.root(data)
        guard xml.localName == "fcpxml", let resources = xml.childrenNamed("resources").first else { throw StudioError("FCPXML のリソースがありません。") }
        let libraries = [xml] + xml.childrenNamed("library")
        let projects = (libraries + libraries.flatMap { $0.childrenNamed("event") }).flatMap { $0.childrenNamed("project") }
        guard let project = projects.first, let seq = project.childrenNamed("sequence").first, let spine = seq.childrenNamed("spine").first else {
            throw StudioError("プロジェクトを含む FCPXML を選んでください。")
        }
        var table = [String:XMLElement]()
        for node in resources.nodes {
            guard let id = node.field("id") else { continue }
            if table[id] != nil { throw StudioError("同じリソース番号が複数あります。") }
            table[id] = node
        }
        let fmt = table[seq.field("format") ?? ""]
        let tick = try xmlSeconds(fmt?.field("frameDuration"),fallback:1/Double(fallback))
        guard tick > 0, (1.0...240.0).contains((1 / tick).rounded()) else { throw StudioError("この XML のフレームレートには対応していません。") }
        guard let rate = FrameRate(nearest:1/tick,tolerance:0.5) else { throw StudioError("この XML のフレームレートには対応していません。") }
        var doc = EditDocument(project.field("name") ?? "Final Cut Pro",rate)
        doc.width = Int(fmt?.field("width") ?? "") ?? 1920; doc.height = Int(fmt?.field("height") ?? "") ?? 1080
        let tc = try xmlSeconds(seq.field("tcStart"))
        doc.origin = max(0,try checkedFrames(tc,rate)); doc.usesDropFrame = seq.field("tcFormat") == "DF"
        if projects.count > 1 { doc.notices.append("複数のプロジェクトから最初の 1 件を選びました。") }
        if abs(Double(rate)*tick-1) > 0.000001 { doc.sourceRate = 1/tick; doc.notices.append("時刻を \(rate) fps の近いフレームに合わせます。") }
        var unknown = 0
        func read(_ node:XMLElement, start:Double, lane:Int, depth:Int) throws -> Double {
            guard depth < 32, doc.events.count < 80_000 else { throw StudioError("XML の入れ子が深すぎます。") }
            let tag = node.localName ?? ""
            let res = table[node.field("ref") ?? ""]
            let clock = try xmlSeconds(node.field("start"))
            let length = try xmlSeconds(node.field("duration") ?? res?.field("duration"))
            guard length >= 0 else { throw StudioError("XML の長さを確認してください。") }
            if node.field("enabled") == "0" { return length }
            if ["asset-clip","video","audio"].contains(tag), let asset = res, asset.localName == "asset" {
                let alternatives = asset.childrenNamed("media-rep")
                let raw = (alternatives.first { $0.field("kind") == "original-media" } ?? alternatives.first)?.field("src") ?? asset.field("src")
                guard let raw else { throw StudioError("XML に素材の場所がありません。") }
                let path = try resolve(raw,folder)
                let hasPicture = asset.field("hasVideo") == "1" || asset.field("format") != nil || tag == "video"
                let useAudio = tag == "audio" || node.field("srcEnable") == "audio" || !hasPicture
                let isPhoto = ["jpg","jpeg","png","tif","tiff","heic","webp","gif"].contains(URL(fileURLWithPath:path).pathExtension.lowercased())
                let audio = useAudio || (tag != "video" && node.field("srcEnable") != "video" && asset.field("hasAudio") != "0" && !isPhoto)
                let role = node.field("audioRole") ?? ""
                let a = try checkedFrames(max(0,start),rate), b = try checkedFrames(start+length,rate)
                let source = clock - (try xmlSeconds(asset.field("start"))) - min(0,start)
                if b > a {
                    let item = Event(label:node.field("name") ?? asset.field("name") ?? URL(fileURLWithPath:path).lastPathComponent,
                                     path:path,lane:useAudio ? min(-1,lane) : max(0,lane),start:a,duration:b-a,source:max(0,source),
                                     kind:isPhoto ? .photo : hasPicture ? .video : .audio,audio:audio,
                                     role:role.hasPrefix("music") ? .music : role.hasPrefix("effects") ? .effect : role.hasPrefix("dialogue") ? .voice : .original)
                    doc.events.append(item)
                }
            } else if !["gap","clip","spine"].contains(tag) { unknown += 1 }
            var cursor = clock
            for child in node.nodes {
                let key = child.localName ?? ""
                if ["marker","chapter-marker","rating","keyword"].contains(key) {
                    let pos = try checkedFrames(start+tryTime(child.field("start"),defaultValue:clock)-clock,rate)
                    let kind: Marker.Kind = key == "chapter-marker" ? .chapter : child.field("note") == "Koma beat" ? .beat : .note
                    if pos >= 0 { doc.markers.append(Marker(frame:pos,kind:kind,name:child.field("value") ?? "")) }
                }
                if ["video","audio","asset-clip","gap","clip","spine","title","ref-clip","mc-clip","sync-clip","transition"].contains(key) {
                    let offset = try xmlSeconds(child.field("offset"),fallback:tag == "spine" ? cursor : clock)
                    let attached = Int(child.field("lane") ?? "") ?? lane
                    let length = try read(child,start:start+offset-clock,lane:attached,depth:depth+1)
                    if key != "transition" { cursor = offset+length }
                }
                if key == "timeMap" { unknown += 1 }
            }
            return length
        }
        func tryTime(_ s:String?,defaultValue:Double) throws -> Double { try xmlSeconds(s,fallback:defaultValue) }
        let first = spine.nodes.first?.field("offset")
        let base = first == nil ? 0 : tc
        _ = try read(spine,start:-base,lane:0,depth:0)
        if unknown > 0 { doc.notices.append("タイトル、複合、速度変化など \(unknown) 件は変換されません。") }
        return doc
    }
}
