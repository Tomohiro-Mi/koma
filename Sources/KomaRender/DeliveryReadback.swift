import AVFoundation
import CoreImage
import Foundation
import ImageIO
import KomaCore

/// Decode the finished delivery, independently from the project. An encoded peak can differ from the PCM peak.
public struct DeliveryReadback:Codable,Sendable {
    public var item:String
    public var check:String
    public var seconds:Double?
    public var frames:Int?
    public var size:[Int]?
    public var audioChannels:Int?
    public var audioRate:Int?
    public var lufs:Double?
    public var truePeak:Double?
    public var subtitleTracks:Int?
    public var codec:String?
    public var messages=[String]()
    public var timed:Bool { seconds != nil }
    public var json:Data { get throws {
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return try encoder.encode(self)
    }}
    private final class Source:@unchecked Sendable {
        let asset:AVURLAsset
        let video:AVAssetTrack?
        let audio:AVAssetTrack?
        let duration:Double
        let text:Int
        let info:AudioStreamBasicDescription?
        init(_ file:URL) async throws {
            let src=AVURLAsset(url:file)
            let all=try await src.load(.tracks)
            video=all.first { $0.mediaType == .video }
            let a=all.first { $0.mediaType == .audio }
            audio=a
            info=try await a?.load(.formatDescriptions).first?.audioStreamBasicDescription
            text=all.filter { $0.mediaType == .subtitle || $0.mediaType == .closedCaption }.count
            duration=try await src.load(.duration).seconds
            asset=src
            guard duration.isFinite,duration>0,video != nil || audio != nil else { throw StudioError("出力ファイルを読み戻せません。") }
        }
    }
    public static func read(_ url:URL,progress:@escaping @Sendable(Double)->Void = { _ in }) async throws -> Self {
        guard url.isFileURL,FileManager.default.isReadableFile(atPath:url.path) else { throw StudioError("検査できるファイルを選んでください。") }
        let name=url.lastPathComponent
        if url.pathExtension.lowercased()=="gif" {
            return try await MediaWork.perform { flag in
                guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),CGImageSourceGetCount(source)>0 else { throw StudioError("GIF を読み取れません。") }
                let count=CGImageSourceGetCount(source)
                var t=0.0
                for n in 0..<count {
                    try flag.check()
                    guard let meta=CGImageSourceCopyPropertiesAtIndex(source,n,nil) as? [String:Any],
                          let gif=meta[kCGImagePropertyGIFDictionary as String] as? [String:Any],
                          let d=gif[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double ?? gif[kCGImagePropertyGIFDelayTime as String] as? Double else { throw StudioError("GIF の表示時間を読めません。") }
                    t+=d
                }
                return Self(item:name,check:"ImageIO",seconds:t,frames:count,codec:"gif")
            }
        }
        if ["webm","mxf","opus"].contains(url.pathExtension.lowercased()) { return try await external(url,progress) }
        do {
            let media=try await Source(url)
            return try await MediaWork.perform { flag in
                var r=Self(item:name,check:"AVFoundation",seconds:media.duration,subtitleTracks:media.text)
                let videoShare=media.video == nil ? 0.0 : (media.audio == nil ? 1.0 : 0.76)
                if let video=media.video {
                    let reader=try AVAssetReader(asset:media.asset)
                    let output=AVAssetReaderTrackOutput(track:video,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
                    output.alwaysCopiesSampleData=false
                    guard reader.canAdd(output) else { throw StudioError("書き出した映像を再生できません。") }
                    reader.add(output)
                    guard reader.startReading() else { throw reader.error ?? StudioError("映像を読み戻せません。") }
                    let pending=VideoReadMonitor(reader,flag)
                    defer { pending.end();if reader.status == .reading { reader.cancelReading() } }
                    var count=0,last = -1,prior = -Double.infinity
                    while let b=output.copyNextSampleBuffer() {
                        try flag.check()
                        guard let image=b.imageBuffer,b.presentationTimeStamp.isNumeric else { throw StudioError("映像のフレームまたは時刻が欠けています。") }
                        if count==0 { r.size=[CVPixelBufferGetWidth(image),CVPixelBufferGetHeight(image)] }
                        let time=b.presentationTimeStamp.seconds
                        guard time>prior else { throw StudioError("出力の時刻が単調に進みません。\(count) コマ目を確認してください。") }
                        prior=time;count+=1
                        let n=min(500,Int(max(0,time/media.duration*500)))
                        if last != n { pending.received();last=n;progress(videoShare*Double(n)/500) }
                    }
                    try flag.check()
                    guard count>0,reader.status == .completed else { throw reader.error ?? StudioError("映像を最後まで読み戻せません。") }
                    r.frames=count
                }
                if let audio=media.audio {
                    r.audioChannels=media.info.map { Int($0.mChannelsPerFrame) }
                    r.audioRate=media.info.map { Int($0.mSampleRate) }
                    let reader=try AVAssetReader(asset:media.asset)
                    let output=AVAssetReaderAudioMixOutput(audioTracks:[audio],audioSettings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:48000,
                            AVNumberOfChannelsKey:2,AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsBigEndianKey:false,AVLinearPCMIsNonInterleaved:false])
                    guard reader.canAdd(output) else { throw StudioError("出力した音声の検査に失敗しました。") }
                    reader.add(output)
                    guard reader.startReading() else { throw reader.error ?? StudioError("音声を読み戻せません。") }
                    let pending=VideoReadMonitor(reader,flag)
                    defer { pending.end();if reader.status == .reading { reader.cancelReading() } }
                    var meter=LoudnessMeter(),tp=TruePeakMeter()
                    var seen=0,last = -1
                    while let b=output.copyNextSampleBuffer() {
                        try flag.check()
                        guard let raw=b.dataBuffer else { throw StudioError("音声が途中で途切れました。") }
                        try raw.withUnsafeMutableBytes { bytes in
                            let samples=UnsafeBufferPointer(bytes.bindMemory(to:Float.self))
                            meter.add(samples);tp.add(samples);seen+=samples.count/2
                        }
                        let n=min(500,Int(Double(seen)/48000/media.duration*500))
                        if last != n { pending.received();last=n;progress(videoShare+(1-videoShare)*Double(n)/500) }
                    }
                    try flag.check()
                    guard seen>0,reader.status == .completed else { throw reader.error ?? StudioError("音声を最後まで読み戻せません。") }
                    r.truePeak=tp.finish();let l=meter.integrated;r.lufs=l > -70 ? l : nil
                    if (r.audioChannels ?? 0)>2 { r.messages.append("音量は 2 チャンネルにダウンミックスして計測しました。") }
                }
                progress(1);return r
            }
        } catch {
            try Task.checkCancellation()
            if CodecBridge.binary != nil { return try await external(url,progress) }
            throw error
        }
    }
    static func external(_ url:URL,_ progress:@escaping @Sendable(Double)->Void) async throws -> Self {
        guard let encoder=CodecBridge.binary,let probe=LocalProgram.find("ffprobe",override:"KOMA_FFMPEG_DIR") else { throw StudioError("このファイルの読み戻しには ffmpeg と ffprobe が必要です。") }
        return try await LocalProgram.workspace { folder,flag in
            var args=["-v","error","-threads","2","-count_frames","-show_entries","stream=codec_type,codec_name,width,height,nb_read_frames,channels,sample_rate:format=duration","-of","json"]
            args+=CodecBridge.fileOnly+[url.path]
            let log=try LocalProgram.run(probe,args:args,in:folder,flag:flag,timeout:86400)
            guard let jsonStart=log.firstIndex(of:"{"),let jsonEnd=log.lastIndex(of:"}"),jsonStart<jsonEnd,
                  let doc=try? JSONSerialization.jsonObject(with:Data(log[jsonStart...jsonEnd].utf8)) as? [String:Any],let list=doc["streams"] as? [[String:Any]],!list.isEmpty else {
                throw StudioError("ffprobe が出力の構成を読み取れません。")
            }
            var r=Self(item:url.lastPathComponent,check:"FFmpeg")
            let meta=doc["format"] as? [String:Any]
            if let s=meta?["duration"] as? String,let t=Double(s),t.isFinite { r.seconds=t }
            r.subtitleTracks=list.filter { ($0["codec_type"] as? String)=="subtitle" }.count
            if let info=list.first(where:{ ($0["codec_type"] as? String)=="video" }) {
                guard let n=Int(info["nb_read_frames"] as? String ?? ""),n>0 else { throw StudioError("映像のデコードに失敗しました。") }
                r.frames=n;r.codec=info["codec_name"] as? String
                r.size=[info["width"] as? Int ?? 0,info["height"] as? Int ?? 0]
            }
            progress(0.75)
            if let audio=list.first(where:{ ($0["codec_type"] as? String)=="audio" }) {
                r.audioChannels=audio["channels"] as? Int;r.audioRate=Int(audio["sample_rate"] as? String ?? "")
                r.codec=r.codec ?? audio["codec_name"] as? String
                let pre=["-nostdin","-hide_banner","-nostats","-threads","2"]+CodecBridge.fileOnly
                let values=try LocalProgram.run(encoder,args:pre+["-i",url.path,"-map","0:a:0","-af","loudnorm=print_format=json","-f","null","-"],in:folder,flag:flag,timeout:86400)
                if let a=values.lastIndex(of:"{"),let b=values.lastIndex(of:"}"),b>a,
                   let json=try JSONSerialization.jsonObject(with:Data(values[a...b].utf8)) as? [String:Any] {
                    if let l=Double(json["input_i"] as? String ?? ""),l.isFinite { r.lufs=l }
                    if let tp=Double(json["input_tp"] as? String ?? ""),tp.isFinite { r.truePeak=tp }
                } else { throw StudioError("圧縮後の音量を取得できません。") }
            }
            progress(1)
            return r
        }
    }
}
extension OutputRecipe {
    func confirm(_ p:Project,output:URL,folder:URL,sets:Int,progress:@escaping @Sendable(Double)->Void) async throws {
        let span=settings.range ?? 0..<p.duration
        let fps=Double(settings.fps>0 ? settings.fps : p.fps)*(ntsc ? 1000.0/1001.0 : 1)
        let duration=Double(span.count)/Double(p.fps)
        var r:DeliveryReadback
        if format == .images {
            r=try await MediaWork.perform { flag in
                var sampleSize:[Int]?
                for i in 0..<span.count {
                    try flag.check()
                    let url=output.appendingPathComponent(series.filename(series.first+i))
                    try autoreleasepool {
                        guard let image=CIImage(contentsOf:url,options:[.cacheImmediately:true]) else { throw StudioError("\(i+1) 枚目の画像を読み戻せません。") }
                        let size=[Int(image.extent.width),Int(image.extent.height)]
                        if let sampleSize,sampleSize != size { throw StudioError("画像の大きさが途中で変化しています。") }
                        sampleSize=size
                    }
                    if i%16==0 { progress(Double(i+1)/Double(span.count)) }
                }
                return DeliveryReadback(item:"Frames",check:"Core Image",seconds:duration,frames:span.count,size:sampleSize,codec:series.kind.rawValue)
            }
            let wav=output.appendingPathComponent("Mix.wav")
            if FileManager.default.fileExists(atPath:wav.path) {
                let mix=try await DeliveryReadback.read(wav)
                r.lufs=mix.lufs;r.truePeak=mix.truePeak;r.audioChannels=mix.audioChannels;r.audioRate=mix.audioRate
            }
        } else if format == .hls {
            // Verify each locally generated variant. Only files inside this private output are opened.
            let master=try String(contentsOf:output.appendingPathComponent("master.m3u8"),encoding:.utf8)
            let refs=master.split(separator:"\n").filter { $0.hasSuffix("/index.m3u8") }
            guard !refs.isEmpty else { throw StudioError("HLS のプレイリストが空です。") }
            var seconds=0.0
            for (i,ref) in refs.enumerated() {
                try Task.checkCancellation()
                guard ref=="v\(i)/index.m3u8" else { throw StudioError("HLS の構成が正しくありません。") }
                let tier=output.appendingPathComponent("v\(i)")
                let text=try String(contentsOf:tier.appendingPathComponent("index.m3u8"),encoding:.utf8)
                let lines=text.components(separatedBy:"\n")
                let parts=lines.filter { $0.hasSuffix(".ts") }
                let lengths=lines.filter { $0.hasPrefix("#EXTINF:") }.compactMap { Double($0.dropFirst(8).split(separator:",").first ?? "") }
                guard !parts.isEmpty,parts.count==lengths.count,lines.contains("#EXT-X-ENDLIST") else { throw StudioError("HLS が途中で切れています。") }
                for n in parts.indices {
                    guard parts[n]==String(format:"part-%06d.ts",n),
                          (try tier.appendingPathComponent(parts[n]).resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0)>0 else { throw StudioError("HLS の断片を見つけられません。") }
                }
                let t=lengths.reduce(0,+)
                if i>0,abs(t-seconds)>1/fps { throw StudioError("HLS の画質によって時間がずれています。") }
                seconds=t
            }
            r=DeliveryReadback(item:"HLS",check:"プレイリスト・全区間・ファイル有無",seconds:seconds,codec:"HLS \(refs.count) 種類")
        } else {
            r=try await DeliveryReadback.read(output,progress:progress)
        }
        let target=settings.loudnessTarget ?? LoudnessTarget()
        if let x=r.seconds,abs(x-duration)>max(0.08,1.2/fps) { r.messages.append(String(format:"作品との差が %.3f 秒あります。",x-duration)) }
        if !format.sound && ![.hls,.gif].contains(format),let n=r.frames,abs(Double(n)-fps*duration)>1.01 { r.messages.append("予定と異なるフレーム数です。") }
        if let a=r.lufs,abs(a-target.lufs)>1.0 { r.messages.append(String(format:"目標音量との差が %.1f LU あります。",a-target.lufs)) }
        if let a=r.truePeak,a>target.ceiling { r.messages.append(String(format:"ピークが上限を %.2f dB 上回っています。",a-target.ceiling)) }
        if captions == .embed,r.subtitleTracks != sets { r.messages.append("埋め込んだ字幕の数を確認してください。") }
        try r.json.write(to:folder.appendingPathComponent("QC-output.json"),options:.withoutOverwriting)
    }
}
