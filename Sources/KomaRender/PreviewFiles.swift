import AVFoundation
import CoreImage
import Foundation
import KomaCore

/// プレビュー専用の映像。プロジェクト本体、音声、書き出しのメディア参照を変更しない。
public struct PreviewFiles: Sendable, Equatable {
    private var paths: [String: String] = [:]
    private var offline: Set<String> = []
    public func offline(_ m: MediaItem) -> Bool { offline.contains(m.path) }
    public func location(_ m: MediaItem) -> URL? { paths[m.path].map { URL(fileURLWithPath:$0) } }
    func sound(_ m: MediaItem) -> AssetStore.Entry? { offline.contains(m.path) ? entry(m) : AssetStore.shared.entry(m.path) }
    public init() {}
    public var count: Int { paths.count }
    public func contains(_ m: MediaItem) -> Bool { paths[m.path] != nil }
    func entry(_ m: MediaItem) -> AssetStore.Entry? {
        paths[m.path].flatMap { AssetStore.shared.entry($0) }
    }
    public enum Preset:Int,CaseIterable,Sendable,Identifiable {
        case compact = 512, standard = 960, hd = 1280, fullHD = 1920
        public var id:Int { rawValue }
        public var label:String { switch self {
        case .compact: "軽量 512"
        case .standard: "標準 960"
        case .hd: "HD 1280"
        case .fullHD: "フル HD 1920"
        } }
        public func applies(_ m:MediaItem) -> Bool {
            m.kind == .video && max(m.width,m.height) > rawValue && m.duration > 0
        }
    }
    public static let longEdge = Preset.standard.rawValue
    public static func canReduce(_ m: MediaItem) -> Bool {
        m.kind == .video && max(m.width,m.height) > longEdge && m.duration > 0
    }
    public static func bitRate(_ m: MediaItem, preset:Preset = .standard) -> Double {
        min(6_000_000, max(2_400_000, m.fps * 80_000))*pow(Double(preset.rawValue)/960,1.5)
    }
    public static func estimatedBytes(_ items: [MediaItem],preset:Preset = .standard,options:ProxyOptions = .init()) -> Int64 {
        let size = items.filter(preset.applies).reduce(0.0) { sum,m in
            var bps = bitRate(m,preset:preset)
            if options.format != .avc {
                let w = Double(preset.rawValue), ratio = max(0.1,min(m.aspect,1/max(0.1,m.aspect)))
                bps = (options.format == .proxy ? 45_000_000 : 102_000_000) * (w*w*ratio/(1920*1080)) * max(1,m.fps)/30
            }
            if options.includeSound && m.hasAudio { bps += 2_304_000 }
            return sum + m.duration*bps/8
        }
        return Int64(max(0,min(size,9e18)))
    }
    public static var folder: URL { CacheFolder.root.appendingPathComponent("previews-v1",isDirectory:true) }
    public static func storage(_ options: ProxyOptions) -> URL {
        guard let path = options.directory, path.hasPrefix("/") else { return folder }
        return URL(fileURLWithPath:path,isDirectory:true).appendingPathComponent("Koma Proxies",isDirectory:true)
    }
    private static func key(_ preset: Preset, _ o: ProxyOptions) -> String {
        let original = preset == .standard ? "" : "\(preset.rawValue)-"
        if o.format == .avc && !o.burnIn && !o.includeSound { return original }
        return "\(preset.rawValue)-\(o.format.rawValue)-\(o.burnIn ? 1 : 0)\(o.includeSound ? 1 : 0)-"
    }
    static func file(_ m: MediaItem,preset:Preset = .standard,options:ProxyOptions = .init()) -> URL {
        storage(options).appendingPathComponent(key(preset,options) + CacheFolder.key(CacheFolder.stamp(m.path)) + ".mov")
    }
    /// The hint contains a local basename, never an arbitrary path. Only used if the original is unavailable.
    private static func hint(_ m:MediaItem,_ preset:Preset,_ options:ProxyOptions) -> URL {
        let mark = m.fingerprint.map { "\($0.bytes):\($0.sample)" } ?? m.id.uuidString
        return storage(options).appendingPathComponent(".source-"+key(preset,options)+CacheFolder.key(mark))
    }
    private static func remembered(_ m:MediaItem,_ preset:Preset,_ options:ProxyOptions) -> URL? {
        let entry = hint(m,preset,options)
        guard let size = try? FileIdentity.Stat(entry).size, size < 128,
              let name = try? String(contentsOf:entry,encoding:.utf8),
              name.hasPrefix(key(preset,options)),name.hasSuffix(".mov"),name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }) else { return nil }
        return storage(options).appendingPathComponent(name)
    }
    private static func associate(_ target:URL,_ m:MediaItem,_ preset:Preset,_ options:ProxyOptions) {
        try? target.lastPathComponent.write(to:hint(m,preset,options),atomically:true,encoding:.utf8)
    }
    public static func validateAttachment(_ file:URL, for m:MediaItem) async throws -> MediaItem {
        guard m.kind == .video,file.isFileURL,file.standardizedFileURL.resolvingSymlinksInPath() != m.url.standardizedFileURL.resolvingSymlinksInPath(),
              let other = await MediaImporter.item(file),other.kind == .video,
              other.orientation == m.orientation || other.orientation == 1,
              abs(other.duration-m.duration) < 0.002,
              m.fps <= 0 || abs(other.fps-m.fps) < 0.05 else {
            throw StudioError("元と同じ尺・フレームレートの、別の動画を選んでください。")
        }
        let aspect = m.orientation >= 5 && other.orientation == 1 ? 1/other.aspect : other.aspect
        guard abs(aspect/max(0.001,m.aspect)-1) < 0.015 || abs(aspect/max(0.001,m.storedAspect)-1) < 0.015 else { throw StudioError("画面比または記録方向が異なります。") }
        if let a = await CameraSync.clock(m),let b = await CameraSync.clock(other),abs(a-b) > 0.5/max(1,m.fps) {
            throw StudioError("プロキシの開始タイムコードが違います。")
        }
        return other
    }
    public static func find(_ items: [MediaItem], preset:Preset = .standard, allowFallback: Bool = false, options:ProxyOptions = .init(), useAttached:Bool = true) async -> PreviewFiles {
        let fm = FileManager.default
        var results = PreviewFiles()
        let profiles = allowFallback ? [preset] + Preset.allCases.filter { $0 != preset }.sorted { abs($0.rawValue-preset.rawValue) < abs($1.rawValue-preset.rawValue) } : [preset]
        for m in items where m.kind == .video && results.paths[m.path] == nil {
            if Task.isCancelled { break }
            let missing = m.isMissing
            if useAttached,let path = m.attachedProxy, path.hasPrefix("/"), fm.isReadableFile(atPath:path),
               let other = try? await validateAttachment(URL(fileURLWithPath:path),for:m) {
                results.paths[m.path] = other.path
                if missing { results.offline.insert(m.path) }
                continue
            }
            for profile in profiles where profile.applies(m) {
                let maybe = missing ? remembered(m,profile,options) : file(m,preset:profile,options:options)
                guard let u = maybe, fm.isReadableFile(atPath:u.path),
                      let e = await AssetStore.shared.load(u.path), let track = e.video,
                      let size = try? await track.load(.naturalSize),
                      abs(max(size.width,size.height)-Double(profile.rawValue)) <= 1,
                      abs(m.duration-e.videoRange.duration.seconds) < 0.002 else { continue }
                if !missing {
                    guard let src = await AssetStore.shared.load(m.path), src.video != nil,
                          abs(src.videoRange.duration.seconds-e.videoRange.duration.seconds) < 0.002 else { continue }
                } else { results.offline.insert(m.path) }
                results.paths[m.path] = u.path
                break
            }
        }
        return results
    }

    /// 元と同じフレームの時刻・記録方向を維持する。回転は本番と同じ描画時に適用する。
    public static func create(_ m: MediaItem, preset:Preset = .standard, options:ProxyOptions = .init(), progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        try Task.checkCancellation()
        guard preset.applies(m), !m.isMissing, let src = await AssetStore.shared.load(m.path), let track = src.video else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let fm = FileManager.default, target = file(m,preset:preset,options:options), base = storage(options)
        if fm.fileExists(atPath:target.path), await find([m],preset:preset,options:options,useAttached:false).contains(m) {
            associate(target,m,preset,options); progress(1); return target
        }
        let natural = try await track.load(.naturalSize)
        let scale = min(1,Double(preset.rawValue)/max(natural.width,natural.height))
        func even(_ v:Double) -> Double { max(2,(v*scale/2).rounded()*2) }
        let size = CGSize(width:even(natural.width),height:even(natural.height))
        if options.directory != nil {
            guard (try? base.deletingLastPathComponent().resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true,
                  (try? base.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true else {
                throw StudioError("プロキシの保存先が見つかりません。")
            }
        }
        try fm.createDirectory(at:base,withIntermediateDirectories:true)
        let scratch = base.appendingPathComponent(".writing-\(UUID().uuidString).mov")
        let mux = base.appendingPathComponent(".audio-\(UUID().uuidString).mov")
        defer { try? fm.removeItem(at:scratch); try? fm.removeItem(at:mux) }
        let alpha = (try? await track.load(.mediaCharacteristics).contains(.containsAlphaChannel)) == true
        let sound = options.includeSound && !src.streams.isEmpty
        try await MediaWork.perform { flag in
            try encode(src,track,size,bitRate(m,preset:preset),scratch,flag,options,alpha) { progress($0*(sound ? 0.89 : 0.99)) }
        }
        try Task.checkCancellation()
        if sound { try await joinAudio(src,video:scratch,to:mux) }
        let finished = sound ? mux : scratch
        guard target == file(m,preset:preset,options:options), !m.isMissing else {
            throw ExportError.failed("作成中に元のファイルが変更されました。")
        }
        let check = AVURLAsset(url:finished,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
        guard let video = try await check.loadTracks(withMediaType:.video).first,
              abs(try await video.load(.timeRange).duration.seconds-src.videoRange.duration.seconds) < 0.002
        else { throw CocoaError(.fileWriteUnknown) }
        if sound {
            guard try await check.loadTracks(withMediaType:.audio).count == src.streams.count else { throw StudioError("すべての音声をプロキシに収録できませんでした。") }
        }
        try Task.checkCancellation()
        if fm.fileExists(atPath:target.path) {
            if await find([m],preset:preset,options:options,useAttached:false).contains(m) {
                associate(target,m,preset,options); progress(1); return target
            }
            guard options.directory == nil else { throw StudioError("保存先に同名の別ファイルがあります。別の保存先を選んでください。") }
            AssetStore.shared.forget(target.path)
            _ = try fm.replaceItemAt(target,withItemAt:finished)
        } else { try fm.moveItem(at:finished,to:target) }
        associate(target,m,preset,options)
        progress(1)
        return target
    }
    private static func joinAudio(_ src:AssetStore.Entry,video:URL,to target:URL) async throws {
        let composition = AVMutableComposition()
        let asset = AVURLAsset(url:video)
        guard let v = try await asset.loadTracks(withMediaType:.video).first,
              let lane = composition.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let range = try await v.load(.timeRange)
        try lane.insertTimeRange(range,of:v,at:.zero)
        for a in src.streams {
            try Task.checkCancellation()
            let span = CMTimeRangeGetIntersection(src.range(a),otherRange:src.videoRange)
            guard span.duration > .zero,let t = composition.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid) else {
                throw StudioError("映像区間に重ならない音声があります。音声付きの設定を外してください。")
            }
            try t.insertTimeRange(span,of:a,at:span.start-src.videoRange.start)
        }
        guard let session = AVAssetExportSession(asset:composition,presetName:AVAssetExportPresetPassthrough) else {
            throw StudioError("音声をプロキシに格納できません。")
        }
        try await session.export(to:target,as:.mov)
    }
    private static func encode(_ src: AssetStore.Entry, _ track: AVAssetTrack, _ size: CGSize,
                               _ bits: Double, _ scratch: URL, _ flag: MediaWork.Cancellation, _ options:ProxyOptions, _ alpha:Bool, _ progress: (Double) -> Void) throws {
        let codec: AVVideoCodecType = alpha ? .proRes4444 : options.format == .avc ? .h264 : options.format == .lt ? .proRes422LT : .proRes422Proxy
        let format = alpha || options.format != .avc ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let reader = try AVAssetReader(asset: src.asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            AVVideoColorPropertiesKey: FrameSink.color
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw CocoaError(.fileReadUnknown) }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let start = src.videoRange.start.seconds, duration = src.videoRange.duration.seconds
        let pool = try FrameSink.pool(size,format)
        let canvas = CGRect(origin: .zero, size: size)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
        let sink = try FrameSink(scratch, size: size, bitRate: bits, codec: codec, interval: 8)
        var notice: CIImage?
        if options.burnIn {
            var tag = ReviewStamp(); tag.text = "PROXY"; tag.timecode = false; tag.opacity = 0.9; tag.height = 0.06
            notice = ReviewRenderer(tag).draw(0,plan:RenderPlan(Project(name:"")),picture:CIImage(color:.clear).cropped(to:canvas),size:size)
        }
        var count = 0, last = -1
        do {
            while let sample = output.copyNextSampleBuffer() {
                try flag.check()
                guard let raw = sample.imageBuffer, sample.presentationTimeStamp.isNumeric else { throw CocoaError(.fileReadCorruptFile) }
                let t = max(0, sample.presentationTimeStamp.seconds-start)
                if t >= duration { continue }
                try autoreleasepool {
                    let b = try FrameSink.buffer(pool)
                    let image = CIImage(cvPixelBuffer: raw, options: [.colorSpace: NSNull()])
                    let scaled = image.transformed(by: CGAffineTransform(scaleX: size.width/image.extent.width, y: size.height/image.extent.height), highQualityDownsample: true)
                    for (k,v) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2), (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
                        CVBufferSetAttachment(b,k,v,.shouldPropagate)
                    }
                    let imageToWrite = notice?.composited(over:scaled) ?? scaled
                    context.render(imageToWrite.clampedToExtent(), to: b, bounds: canvas, colorSpace: nil)
                    try sink.append(b, at: count == 0 ? 0 : t)
                }
                count += 1
                let step = Int(200*t/duration)
                if last != step { last = step; progress(Double(step)/200) }
            }
            guard count > 0, reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
            try flag.check()
            try sink.finish(duration)
        } catch { sink.cancel(); throw error }
    }
}
