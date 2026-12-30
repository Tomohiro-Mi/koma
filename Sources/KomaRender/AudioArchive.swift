import Foundation
import AVFoundation
import KomaCore

/// AAF の読み書きは同梱の pyaaf2 に限定。波形処理と編集時刻の計算は再生と同じコードを使う。
public enum AudioArchive {
    public enum Mode:String,CaseIterable,Codable,Sendable {
        case source, clips, stems
        public var label:String {
            switch self { case .source:"素材＋のりしろ"; case .clips:"カット別"; case .stems:"役割別" }
        }
    }
    public struct Imported:Sendable {
        public let project:Project
        public let notes:[String]
    }
    private struct Segment:Codable {
        var name:String, file:String, at:Int, start:Int, length:Int
    }
    private struct Lane:Codable {
        var name:String, cuts:[Segment]
    }
    private struct Mark:Codable { var frame:Int, text:String }
    private struct List:Codable {
        var name:String, fps:FrameRate, origin:Int, length:Int, lanes:[Lane], marks:[Mark]
        var notes:[String]?
    }
    private struct Unit {
        var name:String, range:Range<Int>, role:AudioRole? = nil, clip:Clip? = nil, source:MediaItem? = nil
    }
    private static var script:URL? {
        var locations = [URL]()
        if let dir = ProcessInfo.processInfo.environment["KOMA_AAF_DIR"],dir.hasPrefix("/") {
            locations.append(URL(fileURLWithPath:dir))
        }
        if let dir = Bundle.main.resourceURL { locations.append(dir.appendingPathComponent("AAF")) }
        locations.append(Bundle.main.bundleURL.appendingPathComponent("Koma.app/Contents/Resources/AAF"))
        // Koma.app/Contents/Helpers の koma-cli から見た場所
        locations.append(Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Resources/AAF"))
        return locations.compactMap { dir -> URL? in
            let file = dir.appendingPathComponent("audio-aaf.py")
            guard FileManager.default.fileExists(atPath:file.path),
                  FileManager.default.fileExists(atPath:dir.appendingPathComponent("pyaaf2.whl").path) else { return nil }
            return file
        }.first
    }
    private static var python:URL? {
        let helper = LocalProgram.find("python3")
        if helper?.path == "/usr/bin/python3" &&
           !["/Library/Developer/CommandLineTools/usr/bin/python3","/Applications/Xcode.app/Contents/Developer/usr/bin/python3"]
            .contains(where:FileManager.default.isExecutableFile(atPath:)) { return nil }
        return helper
    }
    public static var unavailable:String? {
        if script == nil { return "AAF ツールが見つかりません。配布版の Koma.app で開いてください。" }
        if python == nil { return "AAF の入出力には Mac の Python 3 が必要です。Xcode または Homebrew 版を使用できます。" }
        return nil
    }
    private static func invoke(_ args:[String],_ folder:URL,_ flag:MediaWork.Cancellation) throws {
        guard let tool = script,let py = python else { throw StudioError(unavailable ?? "AAF を利用できません。") }
        try LocalProgram.run(py,args:["-I","-S",tool.path]+args,in:folder,flag:flag,timeout:3600)
    }
    private static func media(_ range:Range<Int>,p:Project,mode:Mode) -> [(String,[Unit])] {
        if mode == .stems {
            return p.soundingRoles.map { role in (role.label,[Unit(name:role.label,range:range,role:role)]) }
        }
        let index = Dictionary(p.media.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        var result = [(String,[Unit])]()
        for t in p.tracks where !t.isMuted && t.volume > 0 {
            var rows = [[Unit]]()
            for c in t.clips.sorted(by: { $0.start < $1.start }) where c.isEnabled && c.audibleTime && !c.audio.isMuted {
                guard let id = c.mediaID,let item = index[id],item.hasAudio,p.mix.isAudible(c.audio.role) else { continue }
                let span = c.range.clamped(to:range)
                guard !span.isEmpty else { continue }
                let unit = Unit(name:c.name.isEmpty ? item.name : c.name,range:span,clip:c,source:item)
                if let i = rows.firstIndex(where: { $0.last!.range.upperBound <= span.lowerBound }) {
                    rows[i].append(unit)
                } else { rows.append([unit]) }
            }
            for (n,lane) in rows.enumerated() { result.append((t.name + (n == 0 ? "" : " \(n+1)"),lane)) }
        }
        return result
    }
    private static func raw(_ unit:Unit,_ p:Project,_ frames:Int,_ handles:Double) -> (BuiltTimeline,CMTimeRange,Int)? {
        guard let c = unit.clip,c.speed == 1,!c.hasTimeCurve,let m = unit.source,
              let e = AssetStore.shared.entry(m.path),e.streams.indices.contains(c.audio.patch.stream) else { return nil }
        let audio = e.streams[c.audio.patch.stream], available = e.range(audio)
        let local = unit.range.lowerBound-c.start
        let offset = Int((c.sourceTime(atLocal:Double(local),fps:p.fps)*48000).rounded()) - c.audio.patch.offset
        let maxSamples = AudioDelivery.samples(available.duration)
        guard offset >= 0, offset+frames <= maxSamples else { return nil }
        let extra = Int(handles.clamped(to:0...10)*48000)
        let lo = max(0,offset-extra), hi = min(maxSamples,offset+frames+extra)
        let ctn = AVMutableComposition()
        guard let row = ctn.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid) else { return nil }
        let start = available.start + CMTime(value:CMTimeValue(lo),timescale:48000)
        let duration = CMTime(value:CMTimeValue(hi-lo),timescale:48000)
        let dst = CMTimeRange(start:.zero,duration:duration)
        row.segments = [AVCompositionTrackSegment(url:e.asset.url,trackID:audio.trackID,sourceTimeRange:.init(start:start,duration:duration),targetTimeRange:dst)]
        let timeline = BuiltTimeline(composition:ctn,audioMix:nil,duration:hi-lo,fps:48000,audioTracks:[c.id:row.trackID],videoTracks:[:],colorHints:[:],blank:kCMPersistentTrackID_Invalid,timings:[:])
        return (timeline,dst,offset-lo)
    }
    private static func split(_ timeline:BuiltTimeline,_ span:CMTimeRange,path:URL,_ flag:MediaWork.Cancellation,_ report:@Sendable (Double)->Void) throws {
        guard AudioDelivery.samples(span.duration) < (Int(UInt32.max)-4096)/3 else {
            throw StudioError("1 チャンネルの音声が 4 GB を超えます。I / O で区間を分けてください。")
        }
        let settings:[String:Any] = [AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:48000,
                                     AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:24,AVLinearPCMIsFloatKey:false,AVLinearPCMIsBigEndianKey:false]
        let files = try ["L","R"].map { try AVAudioFile(forWriting:path.appendingPathExtension($0+".wav"),settings:settings) }
        defer { for file in files { file.close() } }
        guard let buffer = AVAudioPCMBuffer(pcmFormat:files[0].processingFormat,frameCapacity:8192),
              let out = buffer.floatChannelData?[0] else { throw StudioError("モノラル音声を用意できません。") }
        try AudioDelivery.stream(timeline,range:span,flag:flag,progress:report) { data in
            var i = 0
            while i < data.count/2 {
                let n = min(data.count/2-i,8192); buffer.frameLength = AVAudioFrameCount(n)
                for side in 0..<2 {
                    for j in 0..<n { out[j] = data[(i+j)*2+side] }
                    try files[side].write(from:buffer)
                }
                i += n
            }
        }
    }
    @discardableResult public static func write(_ project:Project,to file:URL,mode:Mode = .clips,handles:Double = 2,
                                              range:Range<Int>? = nil,origin:Int? = nil,replace:Bool = false,
                                              progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> [String] {
        let fm = FileManager.default
        guard file.pathExtension.lowercased() == "aaf", handles.isFinite else { throw StudioError("保存先は .aaf を指定してください。") }
        if !replace && fm.fileExists(atPath:file.path) { throw CocoaError(.fileWriteFileExists) }
        if let issue = unavailable { throw StudioError(issue) }
        let p = project.renderTimeline
        let r = (range ?? 0..<p.duration).clamped(to:0..<p.duration)
        _ = try await AudioDelivery.prepare(p,r)
        let rows = media(r,p:p,mode:mode)
        guard !rows.isEmpty else { throw StudioError("指定した範囲に音声がありません。") }
        let start = origin ?? (p.settings.timecodeOffset ?? 0) + r.lowerBound
        guard (0...Int(Int32.max)).contains(start), (1...240).contains(p.fps) else { throw StudioError("開始タイムコードまたは fps が AAF の範囲外です。") }
        let tmp = file.deletingLastPathComponent().appendingPathComponent(".koma-\(UUID()).aaf")
        defer { try? fm.removeItem(at:tmp) }
        let notes:[String] = try await LocalProgram.workspace { folder,flag in
            func sample(_ f:Int) -> Int { MixPoint.sample(frame:f-r.lowerBound,fps:p.fps) }
            let marks = p.markers.filter { r.contains($0.frame) }.map { Mark(frame:$0.frame-r.lowerBound,text:String($0.name.prefix(2000))) }
            var list = List(name:String(p.name.prefix(220)),fps:p.fps,origin:start,length:sample(r.upperBound),lanes:[],marks:marks)
            var fallback = 0, n = 0
            let count = rows.map { $0.1.count }.reduce(0,+)
            for (title,units) in rows {
                var lane = Lane(name:String(title.prefix(180)),cuts:[])
                for unit in units {
                    try flag.check()
                    let prefix = folder.appendingPathComponent("input-\(n)")
                    let at = sample(unit.range.lowerBound)
                    let size = sample(unit.range.upperBound)-at
                    let index = n
                    let update:@Sendable (Double)->Void = { progress(0.84*(Double(index)+$0)/Double(count)) }
                    let mediaStart:Int
                    if mode == .source,let (timeline,span,offset) = raw(unit,p,size,handles) {
                        try split(timeline,span,path:prefix,flag,update)
                        mediaStart = offset
                    } else {
                        if mode == .source { fallback += 1 }
                        let timeline = CompositionBuilder.build(p,stem:unit.role,onlySound:unit.clip?.id)
                        let t = p.fps.time(unit.range.lowerBound)
                        try split(timeline,.init(start:t,duration:.init(value:Int64(size),timescale:48000)),path:prefix,flag,update)
                        mediaStart = 0
                    }
                    lane.cuts.append(.init(name:String(unit.name.prefix(180)),file:prefix.path,at:at,start:mediaStart,length:size))
                    n += 1
                }
                list.lanes.append(lane)
            }
            let manifest = folder.appendingPathComponent("manifest.json")
            try JSONEncoder().encode(list).write(to:manifest)
            try invoke(["write",manifest.path,tmp.path],folder,flag)
            try flag.check()
            return fallback > 0 ? ["速度変更や端の無音がある \(fallback) カットは処理済み音声で保存しました。"] : []
        }
        try Task.checkCancellation()
        if replace && fm.fileExists(atPath:file.path) { _ = try fm.replaceItemAt(file,withItemAt:tmp) }
        else { try fm.moveItem(at:tmp,to:file) }
        progress(1)
        return notes
    }


    public static func read(_ file:URL,mediaFolder folder:URL,fps:FrameRate = 30) async throws -> Imported {
        guard file.pathExtension.lowercased() == "aaf", (1...240).contains(fps) else { throw StudioError("AAF と 1〜240 fps を指定してください。") }
        let fm = FileManager.default
        guard !fm.fileExists(atPath:folder.path) else { throw CocoaError(.fileWriteFileExists) }
        let temp = folder.deletingLastPathComponent().appendingPathComponent(".koma-\(UUID())",isDirectory:true)
        try fm.createDirectory(at:temp,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:temp) }
        let imported = try await LocalProgram.workspace { work,flag -> Imported in
            let manifest = work.appendingPathComponent("manifest.json")
            try invoke(["read",file.path,manifest.path,String(Double(fps))],work,flag)
            let data = try Data(contentsOf:manifest)
            guard data.count < 64*1024*1024 else { throw StudioError("AAF の編集点が多すぎます。") }
            let list = try JSONDecoder().decode(List.self,from:data)
            let limit = 24*3600*48000
            guard (1...240).contains(list.fps),(0...Int(Int32.max)).contains(list.origin),
                  (1...limit).contains(list.length) else { throw StudioError("AAF の長さかフレームレートを確認してください。") }
            var p = Project(name:String(list.name.prefix(140)),settings:.init(fps:list.fps))
            p.settings.timecodeOffset = list.origin > 0 ? list.origin : nil
            p.tracks.removeAll { $0.kind == .audio }; p.isMagnetic = false
            p.markers = list.marks.filter { (0...Int(Int32.max)).contains($0.frame) }.map { .init(frame:$0.frame,name:$0.text) }
            var items = [String:MediaItem]()
            var notes = list.notes ?? []
            for lane in list.lanes {
                let role = AudioRole.allCases.first { $0.label == lane.name } ?? .original
                var rows = [Track(kind:.audio,name:String(lane.name.prefix(120)))]
                for unit in lane.cuts {
                    try flag.check()
                    guard unit.file.range(of:#"^(audio-\d+|stereo-\d+-\d+)\.wav$"#,options:.regularExpression) != nil,
                          (0...limit).contains(unit.at),(1...limit).contains(unit.length),unit.at+unit.length <= limit,
                          (0...limit).contains(unit.start) else { throw StudioError("AAF の時刻または収録音声が不正です。") }
                    let m:MediaItem
                    if let known = items[unit.file] { m = known }
                    else {
                        let src = work.appendingPathComponent(unit.file)
                        let f = try AVAudioFile(forReading:src)
                        let span = Double(f.length)/f.fileFormat.sampleRate
                        guard span.isFinite, span > 0, span <= 86400 else { throw StudioError("音声の長さが不正です。") }
                        try FileManager.default.copyItem(at:src,to:temp.appendingPathComponent(unit.file))
                        m = MediaItem(kind:.audio,path:folder.appendingPathComponent(unit.file).path,name:String(unit.name.prefix(160)),duration:span,hasAudio:true)
                        items[unit.file] = m; p.media.append(m)
                    }
                    let head = list.fps.frame(atSample:unit.at)
                    let tail = list.fps.frames(coveringSamples:unit.at+unit.length)
                    var c = Clip(content:.media(m.id),start:head,duration:tail-head,name:String(unit.name.prefix(160)))
                    c.sourceStart = Double(unit.start)/48000; c.audio.role = role
                    let trimHead = unit.at-MixPoint.sample(frame:head,fps:list.fps)
                    let trimTail = MixPoint.sample(frame:tail,fps:list.fps) - unit.at-unit.length
                    if trimHead > 0 { c.audio.patch.head = trimHead; c.audio.patch.offset = trimHead }
                    if trimTail > 0 { c.audio.patch.tail = trimTail }
                    if let i = rows.firstIndex(where:{ ($0.clips.last?.end ?? 0) <= head }) { rows[i].clips.append(c) }
                    else { rows.append(Track(kind:.audio,name:lane.name+" \(rows.count+1)",clips:[c])) }
                }
                p.tracks += rows
            }
            guard !p.media.isEmpty else { throw StudioError("読み込める音声がありません。") }
            if MixPoint.sample(frame:p.duration,fps:p.fps) < list.length {
                notes.append("最後の音より後にある空白は省略しました。")
            }
            _ = try ProjectFile.decode(ProjectFile.encode(p))
            return Imported(project:p,notes:notes)
        }
        try Task.checkCancellation()
        try fm.moveItem(at:temp,to:folder)
        return imported
    }
}

