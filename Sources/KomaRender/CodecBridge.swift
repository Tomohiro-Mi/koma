import Foundation
import KomaCore

/// Optional local encoders. All media paths are supplied by the app, with no shell, URL or user filter strings.
enum CodecBridge {
    static var binary:URL? { LocalProgram.find("ffmpeg",override:"KOMA_FFMPEG_DIR") }
    static let unavailable="この形式には FFmpeg が必要です。インストール後にやり直すか、標準の MP4 / ProRes を選んでください。"
    static let safe = ["-nostdin","-hide_banner","-nostats","-loglevel","error","-n","-filter_threads","2","-filter_complex_threads","2"]
    static let fileOnly = ["-protocol_whitelist","file"]
    static func convert(_ spec:OutputRecipe,_ p:Project,media:URL,output:URL,work:URL,sets:[CaptionSet],audio:Bool,
                        progress:@escaping @Sendable (Double)->Void) async throws {
        guard let encoder=binary else { throw StudioError(unavailable) }
        let span=spec.settings.range ?? 0..<p.duration,seconds=Double(span.count)/Double(p.fps)
        let fps=spec.settings.fps > 0 ? spec.settings.fps : p.fps
        let target=spec.ntsc ? FrameRate(fps.base,ntsc:true) : fps
        let rate="\(target.timescale)/\(target.tick)"
        try await MediaWork.perform { flag in
            func run(_ args:[String],folder:URL,progress:@escaping @Sendable(Double)->Void) throws {
                let log=work.appendingPathComponent(UUID().uuidString+".progress")
                let pre=safe+["-progress",log.path,"-stats_period","0.4"]
                try LocalProgram.run(encoder,args:pre+args,in:folder,flag:flag,timeout:max(300,seconds*90),watch:{
                    guard let f=try? FileHandle(forReadingFrom:log) else { return }
                    defer { try? f.close() }
                    if let length=try? f.seekToEnd(),length>0 {
                        try? f.seek(toOffset:length>1280 ? length-1280 : 0)
                        if let data=try? f.read(upToCount:1280) {
                            let text=String(decoding:data,as:UTF8.self)
                            if let raw=text.components(separatedBy:"\n").last(where:{ $0.hasPrefix("out_time_us=") }),
                               let value=Double(raw.dropFirst(12)) { progress((value/1_000_000/seconds).clamped(to:0...0.99)) }
                        }
                    }
                })
                progress(1)
            }
            let input=fileOnly+["-threads","2","-i",media.path]
            let format=spec.format
            if format == .hls {
                let size=spec.native.size(for:p.settings)
                let minAxis=Int(min(size.height,size.width))
                let tiers=Array(Set([360,720,1080,min(2160,minAxis)].filter { $0<=minAxis })).sorted()
                try FileManager.default.createDirectory(at:output,withIntermediateDirectories:false)
                var playlist="#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-INDEPENDENT-SEGMENTS\n"
                for (index,side) in tiers.enumerated() {
                    try flag.check()
                    let w=Int((size.width*Double(side)/Double(minAxis)/2).rounded())*2
                    let h=Int((size.height*Double(side)/Double(minAxis)/2).rounded())*2
                    let kbps=max(280,min(36000,Int(Double(w*h)*min(60,Double(fps))*0.115/1000)))
                    let name="v\(index)"
                    try FileManager.default.createDirectory(at:output.appendingPathComponent(name),withIntermediateDirectories:false)
                    var args=input+["-map","0:v:0","-map","0:a:0?","-vf","scale=\(w):\(h):flags=lanczos,setsar=1","-pix_fmt","yuv420p"]
                    args += ["-threads","2","-c:v","libx264","-preset","fast","-b:v","\(kbps)k","-maxrate","\(kbps*11/10)k","-bufsize","\(kbps*2)k"]
                    args += ["-g","\(fps*4)","-sc_threshold","0","-force_key_frames","expr:gte(t,n_forced*4)","-c:a","aac","-b:a","160k"]
                    args += ["-f","hls","-hls_playlist_type","vod","-hls_time","4","-hls_flags","independent_segments","-hls_segment_filename","\(name)/part-%06d.ts","\(name)/index.m3u8"]
                    // Encoder diagnostics stay outside the delivery. Relative segment URLs are portable.
                    try run(args,folder:output) { progress((Double(index)+$0)/Double(tiers.count)) }
                    playlist += "#EXT-X-STREAM-INF:BANDWIDTH=\((kbps+200)*1300),RESOLUTION=\(w)x\(h),FRAME-RATE=\(String(format:"%.3f",Double(fps)))\n\(name)/index.m3u8\n"
                }
                try Data(playlist.utf8).write(to:output.appendingPathComponent("master.m3u8"),options:.withoutOverwriting)
                return
            }
            var args=input
            guard sets.count<=64 else { throw StudioError("埋め込める字幕トラックは最大 64 です。字幕を別ファイルにするか、トラックを選び直してください。") }
            for (i,set) in sets.enumerated() {
                let file=work.appendingPathComponent("text\(i).srt")
                try CaptionFormat.srt.write(set.cues,language:set.language,fps:p.fps).write(to:file,options:.withoutOverwriting)
                args+=fileOnly+["-f","srt","-i",file.path]
            }
            if spec.metadata && !format.isMXF {
                let info=work.appendingPathComponent("chapters.ffmeta")
                try Data(CaptionSet.chapters(p,range:span).utf8).write(to:info,options:.withoutOverwriting)
                args+=fileOnly+["-f","ffmetadata","-i",info.path]
                args+=["-map_metadata","\(1+sets.count)","-map_chapters","\(1+sets.count)"]
            } else { args+=["-map_metadata","-1","-map_chapters","-1"] }
            if !format.sound { args+=["-map","0:v:0"] }
            if audio { args+=["-map","0:a:0"] }
            for i in sets.indices { args+=["-map","\(i+1):s:0"] }
            args+=["-threads","2"]
            let quality=spec.settings.quality
            let crf=quality == .best ? "19" : (quality == .high ? "27" : "37")
            if spec.ntsc { args+=["-vf","fps=\(rate)","-fps_mode","cfr"] }
            switch format {
            case .dnxhr,.dnxhrmov:
                args+=["-c:v","dnxhd","-profile:v",spec.profile.rawValue,"-pix_fmt",spec.profile.pix,"-c:a","pcm_s24le"]
                if format == .dnxhr { args+=["-f","mxf"] }
            case .xdcam:
                args+=["-c:v","mpeg2video","-pix_fmt","yuv422p","-b:v","50000k","-maxrate","50000k","-minrate","50000k"]
                args+=["-bufsize","17825792","-g",fps.base == 30 ? "15" : "12","-bf","2","-flags","+ildct","-c:a","pcm_s24le","-f","mxf"]
            case .av1:
                args+=["-c:v","libsvtav1","-svtav1-params","lp=2","-preset",quality == .best ? "6" : "9"]
                args+=["-crf",crf,"-pix_fmt",spec.settings.signal == .standard ? "yuv420p" : "yuv420p10le","-c:a","aac","-b:a","256k"]
            case .webm:
                args+=["-c:v","libvpx-vp9","-row-mt","1","-cpu-used",quality == .best ? "2" : "5","-b:v","0","-crf",crf]
                args+=["-pix_fmt",spec.settings.signal == .standard ? "yuv420p" : "yuv420p10le","-c:a","libopus","-b:a","192k"]
            case .aiff:args+=["-c:a",spec.bits == 16 ? "pcm_s16be" : "pcm_s24be"]
            case .flac:args+=["-c:a","flac","-compression_level","8"]
            case .mp3:args+=["-c:a","libmp3lame","-b:a",quality == .best ? "320k" : quality == .high ? "256k" : "160k"]
            case .opus:args+=["-c:a","libopus","-b:a",quality == .best ? "256k" : quality == .high ? "192k" : "96k"]
            default:args+=["-c:v","copy","-c:a","copy"]
            }
            if !sets.isEmpty {
                args+=["-c:s",format == .webm ? "webvtt" : "mov_text"]
                if format.suffix=="mov" { args+=["-tag:s","tx3g"] }
                for (i,set) in sets.enumerated() {
                    let name=String(set.name.filter { !$0.isNewline && $0 != "\0" }.prefix(128))
                    args+=["-metadata:s:s:\(i)","language="+set.iso,"-metadata:s:s:\(i)","handler_name="+name,
                           "-metadata:s:s:\(i)","title="+name,"-disposition:s:\(i)",i==0 ? "default" : "0"]
                }
            }
            if format.isMXF || (spec.metadata && format.suffix=="mov") {
                let start=(p.settings.timecodeOffset ?? 0)+span.lowerBound
                let scale=(spec.ntsc && fps != 24) ? 1000.0/1001.0 : 1.0
                let offset=Int((Double(start)*Double(fps)*scale/Double(p.fps)).rounded())
                args+=["-timecode",Timecode.smpte(offset,fps:fps,drop:spec.ntsc && fps != 24)]
            }
            if format != .alpha && ["mp4","mov"].contains(format.suffix) { args+=["-movflags","+faststart"] }
            args.append(output.path)
            try run(args,folder:work,progress:progress)
            if format == .alpha { try QuickTimeAlpha.preserve(source:media,movie:output,flag:flag) }
        }
        try Task.checkCancellation()
    }
}
