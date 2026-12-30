import AVFoundation
import Foundation
import KomaCore

/// Locally selected files only. No URL protocols, input filters, scripts, concat or playlist demuxers.
public struct InputMedia: Sendable, Identifiable {
    public enum Format: String, CaseIterable, Sendable, Identifiable {
        case prores, lt, hq, rgba, avc, hevc, pcm, alac
        public var id: String { rawValue }
        public var audio: Bool { self == .pcm || self == .alac }
        public var suffix: String { switch self {
        case .pcm: "wav"
        case .alac: "m4a"
        case .avc,.hevc: "mp4"
        default: "mov"
        } }
        public var title: String { switch self {
        case .prores: "ProRes 422"
        case .lt: "ProRes 422 LT"
        case .hq: "ProRes 422 HQ"
        case .rgba: "ProRes 4444"
        case .avc: "H.264 / AAC"
        case .hevc: "HEVC 10 bit / AAC"
        case .pcm: "WAV 24 bit"
        case .alac: "Apple Lossless"
        } }
    }
    public struct Stream: Sendable, Identifiable, Equatable {
        public let id: Int
        public let kind: String
        public let format: String
        public let language: String
        public let title: String
        public let channels: Int
        public let details: String
        public var text: Bool { ["subrip","mov_text","webvtt","ass","ssa","text","eia_608","srt","microdvd","sami","realtext"].contains(format) }
    }
    public var id: String { url.path }
    public let url: URL
    public let streams: [Stream]
    public let duration: Double
    public let timecode: String?
    let original: FileIdentity.Stat
    private let demuxer: String
    public var videos: [Stream] { streams.filter { $0.kind == "video" } }
    public var audio: [Stream] { streams.filter { $0.kind == "audio" } }
    public var captions: [Stream] { streams.filter { $0.kind == "subtitle" } }
    public static var available: Bool { CodecBridge.binary != nil && probeURL != nil }
    static var probeURL: URL? { LocalProgram.find("ffprobe",override:"KOMA_FFMPEG_DIR") }
    private static let containers = [
        "mov","mp4","m4a","3gp","3g2","mj2","matroska","webm","avi","mpeg","mpegts","mpegvideo","mxf","asf","flv","ogg","wav","aiff",
        "au","caf","w64","mp3","aac","flac","ac3","eac3","dts","opus","h264","hevc","dv","scc","mcc","rcwt","ass","srt","webvtt","sami"
    ]
    private static let limits = CodecBridge.fileOnly + ["-format_whitelist",containers.joined(separator:","),"-max_streams","512"]
    public static func inspect(_ selected: URL) async throws -> Self {
        guard let probe = probeURL else { throw StudioError(CodecBridge.unavailable) }
        let url = selected.standardizedFileURL.resolvingSymlinksInPath()
        return try await LocalProgram.workspace { folder,flag in
            let source = try FileIdentity.Stat(url)
            let fields = "stream=index,codec_type,codec_name,width,height,pix_fmt,sample_rate,channels,avg_frame_rate,color_transfer:stream_tags=language,timecode,title:stream_disposition=attached_pic:format=duration,format_name:format_tags=timecode"
            let result = try LocalProgram.run(probe,args:["-v","error","-of","json","-show_entries",fields]+limits+["-i",url.path],in:folder,flag:flag)
            guard let data = try JSONSerialization.jsonObject(with:Data(result.utf8)) as? [String:Any],
                  let lines = data["streams"] as? [[String:Any]],let format = data["format"] as? [String:Any],
                  let code = (format["format_name"] as? String)?.split(separator:",").first,containers.contains(String(code)) else {
                throw StudioError("映像・音声・字幕の構成を取得できません。")
            }
            let duration = Double(format["duration"] as? String ?? "") ?? 0
            guard duration >= 0,duration <= 2_000_000,lines.count <= 512 else { throw StudioError("長さまたはストリーム数が範囲外です。") }
            var tc = (format["tags"] as? [String:String])?["timecode"]
            var streams = [Stream]()
            for a in lines {
                if (a["disposition"] as? [String:Int])?["attached_pic"] == 1 { continue }
                guard let index = a["index"] as? Int,let kind = a["codec_type"] as? String,(0...65535).contains(index) else { continue }
                let tags = (a["tags"] as? [String:String]) ?? [:]
                let lang = tags["language"]?.lowercased() ?? "und"
                if tc == nil { tc = tags["timecode"] }
                var info = [String]()
                if let w = a["width"] as? Int,let h = a["height"] as? Int { info.append("\(w)×\(h)") }
                if let fmt = a["pix_fmt"] as? String { info.append(fmt) }
                if let x = a["color_transfer"] as? String { info.append(x) }
                if let raw = a["avg_frame_rate"] as? String {
                    let v = raw.split(separator:"/").compactMap { Double($0) }
                    if v.count == 2 && v[1] > 0 && v[0] > 0 { info.append(String(format:"%.3f fps",v[0]/v[1])) }
                }
                let channels = a["channels"] as? Int ?? 0
                if channels > 0 { info.append("\(channels) ch") }
                if let hz = a["sample_rate"] as? String { info.append(hz+" Hz") }
                let language = lang.count < 24 && lang.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) ? lang : "und"
                streams.append(.init(id:index,kind:kind,format:a["codec_name"] as? String ?? "?",language:language,
                                     title:String((tags["title"] ?? "").prefix(128)),channels:channels,details:info.joined(separator:"  ")))
            }
            guard !streams.isEmpty, Set(streams.map(\.id)).count == streams.count else { throw StudioError("ストリームを認識できません。") }
            try source.recheck(url)
            return Self(url:url,streams:streams,duration:duration,timecode:tc,original:source,demuxer:String(code))
        }
    }
    /// Extraction never adds tracks until the entire selection has decoded.
    public func extract(_ stream: Stream? = nil) async throws -> [SubtitleCue] {
        guard let ff = CodecBridge.binary else { throw StudioError(CodecBridge.unavailable) }
        return try await LocalProgram.workspace { folder,flag in
            try original.recheck(url)
            let output = folder.appendingPathComponent("Captions.srt")
            var args = CodecBridge.safe
            if let stream {
                guard captions.contains(stream),stream.text else { throw StudioError("画像字幕はテキストに変換できません。テキスト字幕を選んでください。") }
                args += Self.limits + ["-i",url.path,"-map","0:\(stream.id)"]
            } else {
                guard ["mov","mxf","mpegts","mpeg","matroska","avi","dv","h264","hevc"].contains(demuxer),!videos.isEmpty else {
                    throw StudioError("このファイルは映像に含まれる CC の検査に対応していません。")
                }
                // Fixed private alias keeps all file characters outside the filter grammar.
                let local = folder.appendingPathComponent("input.dat")
                try FileManager.default.createSymbolicLink(at:local,withDestinationURL:url)
                args += ["-f","lavfi","-i","movie=input.dat:format_name=\(demuxer):format_opts=protocol_whitelist=file[out+subcc]","-map","0:s:0"]
            }
            args += ["-c:s","srt","-f","srt",output.path]
            try LocalProgram.run(ff,args:args,in:folder,flag:flag,timeout:max(90,duration*6))
            try original.recheck(url)
            guard (try? FileIdentity.Stat(output).size) ?? 0 > 0 else { throw StudioError("文字を取り出せませんでした。字幕または CC のあるファイルを選んでください。") }
            guard try FileIdentity.Stat(output).size <= 16*1024*1024 else { throw StudioError("字幕が 16 MB を超えます。") }
            var cues = try CaptionFormat.srt.read(Data(contentsOf:output))
            // FFmpeg includes legacy ASS position directives in otherwise plain SRT.
            for i in cues.indices {
                cues[i].text = cues[i].text.replacingOccurrences(of:#"\{\\an[1-9]\}"#,with:"",options:.regularExpression)
            }
            return cues
        }
    }
    public func transcode(to destination:URL,format:Format,video:Int? = nil,sound:Int? = nil,
                          progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> MediaItem {
        guard let ff = CodecBridge.binary else { throw StudioError(CodecBridge.unavailable) }
        let videoID = video ?? videos.first?.id, soundID = sound ?? audio.first?.id
        guard destination.pathExtension.lowercased() == format.suffix,
              format.audio ? soundID != nil : videoID != nil,
              videoID == nil || videos.contains(where:{ $0.id == videoID }),
              soundID == nil || audio.contains(where:{ $0.id == soundID }) else { throw StudioError("形式と対象ストリームを確認してください。") }
        let staged = try DeliveryPath.prepare(destination,directory:false)
        defer { try? FileManager.default.removeItem(at:staged); AssetStore.shared.forget(staged.path) }
        if !format.audio, ["mov","mp4","m4v"].contains(url.pathExtension.lowercased()), videos.first?.format == "hevc",
           let t = try? await AVURLAsset(url:url).loadTracks(withMediaType:.video).first,
           (try? await t.load(.mediaCharacteristics).contains(.containsAlphaChannel)) == true {
            throw StudioError("多層 HEVC の透明度を保持するには、原本を読み込んで Koma 標準の ProRes 4444 に書き出してください。")
        }
        try await LocalProgram.workspace { folder,flag in
            try original.recheck(url)
            let meter = folder.appendingPathComponent("progress")
            var args = CodecBridge.safe + ["-progress",meter.path,"-stats_period","0.4"] + Self.limits
            args += ["-threads","2","-i",url.path]
            if format.audio,let soundID { args += ["-map","0:\(soundID)","-vn"] }
            else if let videoID {
                args += ["-map","0:\(videoID)","-map",sound.map { "0:\($0)" } ?? "0:a?","-fps_mode","passthrough"]
                switch format {
                case .avc,.hevc:
                    args += ["-vf","pad=ceil(iw/2)*2:ceil(ih/2)*2","-c:v",format == .avc ? "libx264" : "libx265",
                             "-crf","17","-preset","fast","-pix_fmt",format == .avc ? "yuv420p" : "yuv420p10le"]
                    if format == .hevc { args += ["-tag:v","hvc1","-x265-params","pools=2:frame-threads=2:log-level=error"] }
                default:
                    let profile = format == .lt ? "1" : format == .hq ? "3" : format == .rgba ? "4" : "2"
                    args += ["-c:v","prores_ks","-profile:v",profile,"-pix_fmt",format == .rgba ? "yuva444p10le" : "yuv422p10le"]
                    if format == .rgba { args += ["-alpha_bits","16"] }
                }
                args += ["-threads:v","2","-map_metadata","0","-map_chapters","0"]
                if let tc = timecode,tc.count == 11,tc.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ":" || $0 == ";") }) { args += ["-timecode",tc] }
            }
            if format == .alac { args += ["-c:a","alac"] }
            else if format == .avc || format == .hevc { args += ["-c:a","aac","-b:a","256k"] }
            else { args += ["-c:a","pcm_s24le"] }
            if format == .pcm { args += ["-rf64","auto"] }
            else { args += ["-movflags","+faststart+write_colr"] }
            args += ["-sn","-dn",staged.path]
            try LocalProgram.run(ff,args:args,in:folder,flag:flag,timeout:max(300,duration*90),watch:{
                guard duration > 0,let f = try? FileHandle(forReadingFrom:meter) else { return }
                defer { try? f.close() }
                guard let n = try? f.seekToEnd(),n > 0 else { return }
                try? f.seek(toOffset:n > 4096 ? n-4096 : 0)
                guard let data = try? f.read(upToCount:4096),let last = String(decoding:data,as:UTF8.self).components(separatedBy:"\n").last(where:{ $0.hasPrefix("out_time_us=") }),
                      let us = Double(last.dropFirst(12)) else { return }
                progress((us/1e6/duration).clamped(to:0...0.99))
            })
            try original.recheck(url)
        }
        try Task.checkCancellation()
        guard let result = await MediaImporter.item(staged),result.duration > 0,result.kind == (format.audio ? .audio : .video),
              let asset = await AssetStore.shared.load(staged.path),
              asset.streams.count == (format.audio || sound != nil ? 1 : audio.count) else {
            throw StudioError("変換後の映像または音声が揃いません。別の形式で試してください。")
        }
        try DeliveryPath.finish(staged,to:destination)
        var m = result; m.path = destination.path; m.name = destination.deletingPathExtension().lastPathComponent
        progress(1)
        return m
    }
}
