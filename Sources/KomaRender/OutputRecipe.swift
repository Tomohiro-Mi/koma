import Foundation
import KomaCore

/// A typed, portable recipe. Never stores a command, executable or external URL.
public struct OutputRecipe:Codable,Sendable,Equatable {
    public enum Format:String,Codable,CaseIterable,Sendable {
        case h264,hevc,prores,alpha,gif,images
        case dnxhr,dnxhrmov,xdcam,av1,webm,hls
        case aac,wav,aiff,flac,mp3,opus
        public var label:String {
            switch self {
            case .h264:"MP4 · H.264";case .hevc:"MP4 · HEVC";case .prores:"MOV · ProRes";case .alpha:"MOV · HEVC 透過"
            case .gif:"アニメーション GIF";case .images:"画像連番"
            case .dnxhr:"MXF · DNxHR";case .dnxhrmov:"MOV · DNxHR";case .xdcam:"MXF · MPEG-2 4:2:2 50 Mb/s"
            case .av1:"MP4 · AV1";case .webm:"WebM · VP9";case .hls:"HLS · 複数解像度"
            case .aac:"M4A · AAC";case .wav:"WAV · BWF / RF64";case .aiff:"AIFF · PCM"
            case .flac:"FLAC";case .mp3:"MP3";case .opus:"Ogg · Opus"
            }
        }
        public var suffix:String {
            switch self {
            case .hevc,.h264,.av1:"mp4";case .prores,.alpha,.dnxhrmov:"mov"
            case .dnxhr,.xdcam:"mxf";case .aac:"m4a";case .hls,.images:""
            default:rawValue
            }
        }
        public var sound:Bool { [.aac,.wav,.flac,.aiff,.mp3,.opus].contains(self) }
        public var isMXF:Bool { self == .dnxhr || self == .xdcam }
        public var hasText:Bool { [.h264,.hevc,.prores,.alpha,.dnxhrmov,.av1,.webm].contains(self) }
        public var external:Bool { [.dnxhr,.dnxhrmov,.xdcam,.av1,.webm,.hls,.flac,.aiff,.mp3,.opus].contains(self) }
        public var supportsWide:Bool { [.hevc,.prores,.images,.dnxhr,.dnxhrmov,.av1,.webm].contains(self) }
    }
    public enum CaptionMode:String,CaseIterable,Codable,Sendable {
        case burn = "表示中の字幕を焼き込む", clean = "字幕を外す", embed = "選べる字幕を埋め込む"
    }
    public enum Profile:String,CaseIterable,Codable,Sendable {
        case lb = "dnxhr_lb",sq = "dnxhr_sq",hq = "dnxhr_hq",hqx = "dnxhr_hqx",rgb = "dnxhr_444"
        public var label:String { String(rawValue.dropFirst(6)).uppercased() }
        var pix:String {
            switch self { case .rgb:"yuv444p10le";case .hqx:"yuv422p10le";default:"yuv422p" }
        }
    }
    public var format:Format = .h264
    public var captions:CaptionMode = .burn
    public var includeHiddenCaptions = false
    public var sidecars = false
    public var metadata = false
    public var ntsc = false
    public var profile:Profile = .hqx
    public var waveLayout:WaveLayout = .stereo
    public var bits = 24
    public var trim = 0.0
    public var settings=ExportSettings()
    public var series=ImageSeries()
    public var qc = false
    public var name = ""
    public init() {}
    public var directory:Bool { format.suffix.isEmpty || sidecars || qc }
    public var needsBridge:Bool { format.external || captions == .embed || metadata }
    public static var hasBridge:Bool { CodecBridge.binary != nil }
    public var native:ExportSettings {
        var s=settings
        switch format {
        case .h264:s.format = .h264
        case .hevc:s.format = .hevc
        case .alpha:s.format = .alpha
        case .gif:s.format = .gif
        case .aac,.wav,.aiff,.flac,.mp3,.opus:s.format = .audio
        case .prores: s.format = .prores
        default: s.format = .prores;s.proRes = .hq
        }
        if format != .prores { s.transparent=false }
        if !format.supportsWide { s.signal = .standard }
        if ![.h264,.hevc,.alpha].contains(format) { s.kilobits=nil;s.keySeconds=nil }
        return s
    }
    public func check(_ p:Project) throws {
        guard format.hasText || captions != .embed else { throw StudioError("字幕埋め込みには MOV、MP4 または WebM を選んでください。") }
        if metadata && !format.hasText && !format.isMXF { throw StudioError("この形式は章・タイムコードの格納対象外です。") }
        if [.mp3,.opus].contains(format) && waveLayout != .stereo { throw StudioError("MP3 と Opus はステレオを選んでください。") }
        if format.sound && sidecars { throw StudioError("音声だけを書き出す場合は字幕の同梱を外してください。") }
        guard !(needsBridge && !Self.hasBridge) else { throw StudioError(CodecBridge.unavailable) }
        let fps=settings.fps > 0 ? settings.fps : p.fps
        guard (1...240).contains(fps),(16 == bits || 24 == bits),(-90...18).contains(trim),
              settings.kilobits.map({ (64...600000).contains($0) }) ?? true else { throw StudioError("出力のコマ数または音質・画質を確認してください。") }
        if ntsc && (![24,30,60].contains(fps) || ![.dnxhr,.dnxhrmov,.xdcam,.av1,.webm].contains(format)) {
            throw StudioError("1000/1001 は 24、30、60 fps から DNxHR、MPEG-2、AV1、VP9 を出力する場合に使えます。")
        }
        if let issue=ExportInspection(p,native).issue { throw StudioError(issue) }
        let size=native.size(for:p.settings)
        if !format.sound {
            guard (2...16384).contains(size.width),(2...16384).contains(size.height),size.width*size.height<=80_000_000 else { throw StudioError("出力画像の大きさを確認してください。") }
        }
        if [.dnxhr,.dnxhrmov].contains(format) {
            guard size.width>=256,size.height>=120 else { throw StudioError("DNxHR は幅 256、高さ 120 px 以上で保存します。") }
            if settings.signal.hdr && ![.hqx,.rgb].contains(profile) { throw StudioError("HDR には HQX または 444 を指定してください。") }
        }
        if format.isMXF && ![24,25,30,50,60].contains(fps.base) { throw StudioError("MXF は 23.976、24、25、29.97、30、50、59.94、60 fps に対応しています。") }
        if format == .xdcam && !(size.width == 1920 && size.height == 1080 && [24,25,30].contains(fps.base)) {
            throw StudioError("MPEG-2 50 Mb/s は 1920 × 1080 の 23.976、24、25、29.97、30 fps に対応しています。")
        }
        if format == .images && fps != p.fps { throw StudioError("連番のコマ数は作品に合わせてください。") }
        if format == .hls && min(size.width,size.height)<144 { throw StudioError("HLS には短辺 144 px 以上を指定します。") }
        if format == .av1 && min(size.width,size.height)<64 { throw StudioError("AV1 には短辺 64 px 以上を指定します。") }
        if captions == .embed || sidecars {
            guard !CaptionSet.collect(p,range:settings.range,hidden:includeHiddenCaptions).isEmpty else { throw StudioError("この範囲に出力できる字幕がありません。") }
        }
        if let span=settings.range,span.isEmpty || span.lowerBound<0 || span.upperBound>p.duration { throw StudioError("書き出し範囲が作品の外です。") }
    }

    public func write(_ project:Project,to url:URL,note:@escaping @Sendable(String)->Void = { _ in },
                      progress:@escaping @Sendable(Double)->Void = { _ in }) async throws {
        let p=project.renderTimeline
        try check(p)
        guard directory || url.pathExtension.lowercased()==format.suffix else { throw StudioError("保存する拡張子は .\(format.suffix) です。") }
        let stage=try DeliveryPath.prepare(url,directory:directory)
        let fm=FileManager.default
        defer { try? fm.removeItem(at:stage) }
        let output=directory ? stage.appendingPathComponent(format.suffix.isEmpty ? (format == .hls ? "HLS" : "Frames") : "Master."+format.suffix) : stage
        let work=stage.deletingLastPathComponent().appendingPathComponent(".koma-work-\(UUID())",isDirectory:true)
        try fm.createDirectory(at:work,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:work) }
        var options=DeliveryBundle()
        options.includeCaptions=captions == .burn
        let picture=options.videoProject(p)
        let fraction=qc ? 0.65 : 0.98
        let sets=(captions == .embed || sidecars) ? CaptionSet.collect(p,range:settings.range,hidden:includeHiddenCaptions) : []
        if sidecars { try CaptionSet.store(sets,at:stage.appendingPathComponent("Subtitles"),fps:p.fps) }
        if qc {
            note("品質を確認中")
            try await inspection(p,at:stage) { progress($0*0.2) }
        }
        let start=qc ? 0.2 : 0
        let render:@Sendable (Double)->Void = { progress(start+$0*fraction) }
        let audio=ExportInspection(p,native).hasAudio
        switch format {
        case .images:
            var config=series;config.settings=native
            note("画像連番を作成中")
            try await config.write(picture,to:output,progress:render)
        case .wav,.flac,.mp3,.aiff,.opus:
            let before=needsBridge ? work.appendingPathComponent("sound.wav") : output
            note("ミックスを作成中")
            try await AudioDelivery.wave(p,to:before,layout:waveLayout,bits:bits,range:settings.range,trim:trim) { render($0*(needsBridge ? 0.6 : 1)) }
            if needsBridge {
                note(format.label+" に変換中")
                try await CodecBridge.convert(self,p,media:before,output:output,work:work,sets:[],audio:true) { render(0.6+0.4*$0) }
            }
        default:
            let target=needsBridge ? work.appendingPathComponent("export."+native.format.fileExtension) : output
            let value=needsBridge ? (format.external ? 0.52 : 0.87) : 1
            note("映像と音声を作成中")
            try await Exporter().run(picture,native,to:target,note:note) { render($0*value) }
            if needsBridge {
                note(format.label+" に格納中")
                try await CodecBridge.convert(self,p,media:target,output:output,work:work,sets:capturesEmbedded ? sets : [],audio:audio) { render(value+(1-value)*$0) }
            }
        }
        if qc {
            note("出力結果を読み戻しています")
            try await confirm(p,output:output,folder:stage,sets:sets.count) { progress(0.85+0.14*$0) }
        }
        try DeliveryPath.finish(stage,to:url);note("");progress(1)
    }
    private var capturesEmbedded:Bool { captions == .embed }
}
