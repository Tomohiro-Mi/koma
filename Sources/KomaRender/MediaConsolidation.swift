import AVFoundation
import KomaCore

/// The source address is a (sequence, clip, take) tuple. Clip IDs may repeat across
/// sequence versions, and the active source and alternates do not share an in point.
public struct MediaConsolidation: Sendable {
    struct Use: Hashable, Sendable {
        var sequence: UUID
        var clip: UUID
        var take: Int
    }
    struct Span: Sendable {
        var start, end: Double
        var uses: [Use]
        var duration: Double { end-start }
    }
    struct Mapping: Sendable { var media:UUID; var offset: Double }
    public struct Note: Sendable {
        public let name: String
        public let reason: String
    }
    public struct Result: Sendable {
        public let file: URL
        public let before: Int64
        public let after: Int64
        public let sliced: Int
        public let segments: Int
        public let full: [Note]
    }

    private let project: Project
    private let ranges: [UUID:[Span]]
    public let originalSeconds, selectedSeconds: Double
    public let sources, pieces: Int

    public init(_ project: Project, handles: Double) throws {
        guard handles.isFinite && (0...120).contains(handles), project.fps > 0 else { throw StudioError("前後に残す長さは 0〜120 秒です。") }
        let items = Dictionary(project.media.map{ ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        let frozen = project.renderedPictures
        var spans = [UUID:[Span]]()
        let fps = project.fps
        for s in project.sequences {
            for track in s.tracks {
                let windows = RenderPlan.index(track.kind == .video ? RenderPlan.windows(track) : [])
                for c in track.clips {
                    let r = CompositionBuilder.visible(c,windows[c.id] ?? [])
                    let lag = c.audio.patch.seconds*Double(fps)
                    let use = (r.lowerBound-Int(ceil(max(0,lag))))..<(r.upperBound-Int(floor(min(0,lag))))
                    let span = c.sourceWindow(use,fps:fps)
                    let first = span.lowerBound,last = span.upperBound
                    func record(_ id: UUID, start:Double, take:Int) throws {
                        guard let m = items[id], m.duration.isFinite, m.duration >= 0 else { throw ProjectCollection.Failure.brokenReference }
                        guard m.kind != .photo, !frozen.contains(id) else { return }
                        var lo = min(first,last)-c.sourceStart+start, hi = max(first,last)-c.sourceStart+start
                        if let z = c.stabilization, take == -1 { lo = min(lo,z.from); hi = max(hi,z.to) }
                        // Round outwards. Reserve at least two decoded pictures for interpolation.
                        let dx = Self.unit(m)
                        let pad = handles + (m.kind == .video ? dx * 2 : 0.05)
                        let x = max(0, floor((lo-pad)/dx)*dx), y = min(m.duration,ceil((hi+pad)/dx)*dx)
                        let whole = !(x < y && x.isFinite && y.isFinite && y-x >= 0.08)
                        spans[id,default:[]].append(Span(start:whole ? 0 : x,end:whole ? m.duration : y,
                            uses:[Use(sequence:s.id,clip:c.id,take:take)]))
                    }
                    if let id = c.mediaID { try record(id,start:c.sourceStart,take:-1) }
                    for (index,t) in (c.takes ?? []).enumerated() { try record(t.media,start:t.start,take:index) }
                }
            }
        }
        var original = 0.0, retained = 0.0, count = 0
        for (id,list) in spans {
            var merged = [Span]()
            for span in list.sorted(by:{ $0.start < $1.start }) {
                if let k = merged.indices.last, merged[k].end + 0.25 >= span.start {
                    merged[k].uses += span.uses
                    merged[k].end = max(merged[k].end,span.end)
                } else { merged.append(span) }
            }
            original += items[id]?.duration ?? 0
            retained += merged.reduce(0) { $0+$1.duration }
            count += merged.count
            spans[id] = merged
        }
        ranges = spans; self.project = project
        originalSeconds = original; selectedSeconds = retained; sources = spans.count; pieces = count
    }

    static func unit(_ m:MediaItem) -> Double {
        if m.kind == .audio { return 0.01 }
        let rate = (1...480).contains(m.fps) ? m.fps : 30
        for n in [24,30,48,60,120] where abs(rate-Double(n)*1000/1001) < 0.0006 {
            return 1001/(Double(n)*1000)
        }
        return 1/rate.rounded()
    }

    public func save(into parent:URL, progress:@escaping @Sendable (Double,String)->Void = { _,_ in }) async throws -> Result {
        let original = try await ProjectCollection.prepare(project)
        let spool = parent.appendingPathComponent(".koma-trim-" + UUID().uuidString, isDirectory:true)
        try FileManager.default.createDirectory(at:spool,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:spool) }
        var map = [Use:Mapping](), notes = [Note](), shortened = [MediaItem]()
        var saved = 0, number = 0, done = 0
        var p = project
        let grouped = Dictionary(grouping:p.media.filter{ranges[$0.id] != nil},by:\.path)
        for m in p.media {
            try Task.checkCancellation()
            guard let segments = ranges[m.id], m.path.hasPrefix("/") else { shortened.append(m); continue }
            defer { done += segments.count }
            let length = segments.reduce(0) { $0+$1.duration }
            do {
                guard length < m.duration-0.12 else { throw StudioError("使用区間と余白でほぼ全体を使います。") }
                guard grouped[m.path]?.count == 1 else { throw StudioError("同じ実体の登録が複数あります。") }
                let stat = try FileIdentity.Stat(m.url)
                if let f = m.fingerprint {
                    let now = try FileIdentity.quick(m.url)
                    guard now.sample == f.sample && now.bytes == f.bytes else { throw ProjectCollection.Failure.changed(m.name) }
                    if let expected = f.sha256 {
                        guard try await FileIdentity.verified(m.url).sha256 == expected else { throw ProjectCollection.Failure.changed(m.name) }
                    }
                }
                guard let entry = await AssetStore.shared.load(m.path),
                      entry.videoRange.start.seconds == 0 && entry.soundRanges.allSatisfy({ abs($0.start.seconds) < 0.00001 }),
                      try await entry.asset.load(.tracks).allSatisfy({ $0.mediaType == .video || $0.mediaType == .audio })
                else { throw StudioError("開始時刻のずれ、付属トラック、または読み込めない形式です。") }
                var batch = [MediaItem](), size:Int64 = 0
                for (i,r) in segments.enumerated() {
                    try Task.checkCancellation()
                    progress(Double(done+i)/Double(max(1,pieces))*0.62,"\(m.name) ・ \(i+1) / \(segments.count)")
                    let folder = spool.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
                    let name = ProjectCollection.clean(m.name) + (segments.count > 1 ? " \(i+1)" : "")
                    let target = folder.appendingPathComponent(name+".mov")
                    let part = try await Self.cut(m,entry,r,to:target,index:i,name:name)
                    size += try FileIdentity.Stat(target).size
                    batch.append(part)
                }
                try stat.recheck(m.url)
                guard size < stat.size else { throw StudioError("分割すると元のファイルより大きくなります。") }
                for (part,r) in zip(batch,segments) {
                    for use in r.uses { map[use] = Mapping(media:part.id,offset:r.start) }
                }
                shortened += batch; saved += 1; number += batch.count
            } catch is CancellationError { throw CancellationError() }
              catch let e as ProjectCollection.Failure { throw e }
              catch {
                try Task.checkCancellation()
                notes.append(Note(name:m.name,reason:error.localizedDescription))
                shortened.append(m)
            }
        }
        p.media = shortened
        let key = p.activeSequence.id
        Self.relink(&p.tracks,sequence:key,map:map)
        if var bank = p.sequenceBank {
            for i in bank.indices {
                let id = bank[i].id
                Self.relink(&bank[i].tracks,sequence:id,map:map)
            }
            p.sequenceBank = bank
        }
        p.name += "・使用区間"
        let package = try await ProjectCollection.prepare(p)
        let file = try await package.write(into:parent) { progress(0.62+$0*0.38,$1) }
        return Result(file:file,before:original.bytes,after:package.bytes,sliced:saved,segments:number,full:notes)
    }

    static func relink(_ tracks: inout [Track],sequence:UUID,map:[Use:Mapping]) {
        for t in tracks.indices {
            for index in tracks[t].clips.indices {
                var c = tracks[t].clips[index], takes = c.takes
                if let m = map[Use(sequence:sequence,clip:c.id,take:-1)] {
                    c.takes = nil
                    c.content = .media(m.media)
                    c.sourceStart -= m.offset
                    if var z = c.stabilization { z.from -= m.offset; z.to -= m.offset; c.stabilization = z }
                }
                if var entries = takes {
                    for k in entries.indices {
                        if let m = map[Use(sequence:sequence,clip:c.id,take:k)] {
                            entries[k].media = m.media; entries[k].start -= m.offset
                        }
                    }
                    takes = entries
                }
                c.takes = takes
                tracks[t].clips[index] = c
            }
        }
    }


    static func cut(_ m:MediaItem,_ source:AssetStore.Entry,_ r:Span,to target:URL,index:Int,name:String) async throws -> MediaItem {
        let error = StudioError("切り出し後の映像・音声・長さを確認できませんでした。")
        guard let session = AVAssetExportSession(asset:source.asset,presetName:AVAssetExportPresetPassthrough),
              session.supportedFileTypes.contains(.mov) else { throw StudioError("再圧縮なしで MOV に保存できない形式です。") }
        func time(_ t:Double) -> CMTime { CMTime(seconds:t,preferredTimescale:6_000_000) }
        session.timeRange = CMTimeRange(start:time(r.start),end:time(r.end))
        try await session.export(to:target,as:.mov)
        defer { AssetStore.shared.forget(target.path) }
        guard let copy = await MediaImporter.item(target), let e = AssetStore.shared.entry(target.path),
              m.kind == copy.kind, abs(copy.duration-r.duration) <= 0.002,
              copy.width == m.width, copy.height == m.height, copy.orientation == m.orientation,
              e.streams.count == source.streams.count, e.isHDR == source.isHDR,
              abs(e.videoRange.start.seconds) < 0.00001, e.soundRanges.allSatisfy({ abs($0.start.seconds) < 0.00001 })
        else { throw error }
        if m.kind == .video {
            func generator(_ entry:AssetStore.Entry) -> AVAssetImageGenerator {
                let g = AVAssetImageGenerator(asset:entry.asset)
                g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
                g.dynamicRangePolicy = .forceSDR; g.maximumSize = CGSize(width:160,height:160)
                return g
            }
            let a = generator(source), b = generator(e)
            func pixels(_ g:AVAssetImageGenerator,_ t:Double) async throws -> Data {
                let image = try await g.image(at:time(t)).image
                guard let data = image.dataProvider?.data else { throw error }
                // Do not compare row padding. Some decoders leave it unspecified.
                let bytes = data as Data
                let row = (image.width*image.bitsPerPixel+7)/8
                var useful = Data(capacity:row*image.height)
                for y in 0..<image.height {
                    let i = y*image.bytesPerRow
                    guard i+row <= bytes.count else { throw error }
                    useful.append(bytes[i..<i+row])
                }
                return useful
            }
            let step = min(source.frameDuration,r.duration/3)
            for t in [step*0.3,r.duration*0.51,r.duration-step*0.3] {
                let original = try await pixels(a,r.start+t)
                guard try await original == pixels(b,t) else { throw StudioError("切り出し後の映像が元のコマと一致しません。") }
            }
        }
        for i in source.streams.indices {
            let length = min(r.end,source.soundRanges[i].duration.seconds)-r.start
            guard abs(e.soundRanges[i].duration.seconds-length) < 0.002, length > 0.06 else { throw error }
            let match = try await MediaWork.perform { flag in
                func sound(_ file:AssetStore.Entry,_ pos:Double) throws -> [Float] {
                    var pcm = [Float]()
                    let range = CMTimeRange(start:CMTime(value:Int64((pos*48000).rounded()),timescale:48000),
                                            duration:CMTime(value:1440,timescale:48000))
                    try AudioReader.read(file.asset,file.streams[i],rate:48000,channels:2,range:range,checking:flag) { pcm += $0 }
                    return pcm
                }
                // Seeking into an AAC packet may round the first decoded sample by
                // one tick. Probe a nearby boundary too, without shifting the PCM
                // against itself or accepting a sustained one-sample discrepancy.
                for point in [length*0.22,length*0.75] {
                    let first = min(length-0.037,max(0.004,point-0.016))
                    var matched = false
                    for delta in [0.0,0.003,-0.002,0.0005,0.006] {
                        let start = first+delta
                        let a = try sound(source,r.start+start), b = try sound(e,start)
                        let n = min(a.count,b.count)
                        guard n >= 1900, abs(a.count-b.count) <= 2 else { continue }
                        let diff = zip(a[200..<(n-200)],b[200..<(n-200)]).reduce(0.0) { $0 + Double(abs($1.0-$1.1)) }
                        if diff/Double(n-400) <= 0.0001 { matched = true; break }
                    }
                    if !matched { return false }
                }
                return true
            }
            if !match { throw StudioError("切り出し後の音声が元の波形と一致しません。") }
        }

        var item = m
        if index > 0 { item.id = UUID() }
        item.name = name; item.duration = copy.duration
        item.path = target.path; item.attachedProxy = nil; item.fingerprint = copy.fingerprint
        item.stackID = nil; item.isStackTop = nil
        item.createdAt = m.createdAt?.addingTimeInterval(r.start)
        item.highlight = m.highlight.flatMap { t in t < r.start || t >= r.end ? nil : t-r.start }
        let lo = max(m.useRange.lowerBound,r.start), hi = min(m.useRange.upperBound,r.end)
        item.useFrom = m.hasUseRange && lo < hi ? lo-r.start : nil
        item.useTo = m.hasUseRange && lo < hi ? hi-r.start : nil
        if var map = m.beatMap {
            map.downbeatOffset -= map.beats.prefix(while:{ $0 < r.start }).count
            map.downbeatOffset = ((map.downbeatOffset%4)+4)%4
            map.beats = map.beats.filter{ $0 >= r.start && $0 < r.end }.map{ $0-r.start }
            item.beatMap = map
        }
        if var log = item.log {
            log.ranges = log.ranges.compactMap { sub in
                let x = max(sub.start,r.start), y = min(sub.end,r.end)
                guard x < y else { return nil }
                var z = sub; z.start = x-r.start; z.end = min(copy.duration,y-r.start)
                return z.start < z.end ? z : nil
            }
            item.log = log
        }
        return item
    }
}

