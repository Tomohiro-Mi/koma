import AVFoundation
import CoreImage
import Foundation
import ImageIO
import KomaCore

public struct ImageSeries:Sendable,Equatable,Codable {
    public enum Kind:String,Sendable,Codable,CaseIterable {
        case png = "png",png16 = "png16",tiff = "tiff",exr = "exr",jpeg = "jpg"
        public var suffix:String { self == .png16 ? "png" : rawValue }
        public var title:String {
            switch self {
            case .png:"PNG · 8 bit";case .png16:"PNG · 16 bit";case .tiff:"TIFF · 16 bit"
            case .exr:"OpenEXR · リニア";case .jpeg:"JPEG · 8 bit"
            }
        }
    }
    public var kind:Kind = .png16
    public var prefix = "Frame_"
    public var digits = 6
    public var first = 1
    public var alpha = true
    public var audio = false
    public var settings = ExportSettings()
    public init() { settings.shortSide=0 }

    public func filename(_ index:Int) -> String {
        prefix+String(format:"%0*d",digits.clamped(to:1...12),index)+"."+kind.suffix
    }
    private func store(_ image:CIImage,at url:URL,color:CGColorSpace) throws {
        let context=FrameRenderer.wide.context
        switch kind {
        case .png,.png16:
            try context.writePNGRepresentation(of:image,to:url,format:kind == .png16 ? .RGBA16 : .RGBA8,colorSpace:color)
        case .tiff:
            try context.writeTIFFRepresentation(of:image,to:url,format:.RGBA16,colorSpace:color)
        case .jpeg:
            try context.writeJPEGRepresentation(of:image,to:url,colorSpace:color,options:[CIImageRepresentationOption(rawValue:kCGImageDestinationLossyCompressionQuality as String):0.96])
        case .exr:
            try Self.linear.writeOpenEXRRepresentation(of:image,to:url,options:[:])
        }
    }
    static let linear = CIContext(options:[.workingColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!,
                                          .workingFormat:CIFormat.RGBAh,.cacheIntermediates:false,.name:"koma.linear"])
    public func write(_ project:Project,to folder:URL,progress:@escaping @Sendable(Double)->Void = { _ in }) async throws {
        guard DeliveryPath.safeName(prefix),(1...12).contains(digits),(0...999999999).contains(first) else {
            throw StudioError("画像の名前、桁数、開始番号を確認してください。")
        }
        guard settings.fps == 0 || settings.fps == project.fps else { throw StudioError("画像は作品と同じフレームレートで書き出します。") }
        let stage=try DeliveryPath.prepare(folder,directory:true)
        defer { try? FileManager.default.removeItem(at:stage) }
        let withAudio = audio && ExportInspection(project,settings).hasAudio
        let master=MasterSignal(settings.signal,alpha:alpha && kind != .jpeg,fullPrecision:true)
        let stream=try await FrameStream.prepare(project,settings,master:master,needAudio:withAudio)
        let share=withAudio ? 0.9 : 1.0
        try await MediaWork.perform { flag in
            let color=settings.signal == .standard ? ColorSpaces.srgb : master.color.space
            try stream.scan(flag,progress:{ progress(share*$0) }) { buf,f in
                let number=first+f-stream.range.lowerBound
                try store(buf,at:stage.appendingPathComponent(filename(number)),color:color)
            }
            if withAudio {
                guard AudioDelivery.samples(stream.timeRange.duration)<=(Int(UInt32.max)-4096)/8 else { throw StudioError("音声が WAV の上限を超えます。「WAV・サラウンド」から RF64 で保存してください。") }
                try AudioDelivery.write(CompositionBuilder.build(stream.p),stream.timeRange,stage.appendingPathComponent("Mix.wav"),flag) { progress(share+(1-share)*$0) }
            }
        }
        try DeliveryPath.finish(stage,to:folder);progress(1)
    }

    public enum Missing:String,CaseIterable,Sendable {
        case error = "中止して確認",hold = "直前の絵を保持",skip = "詰める",clear = "透明にする"
    }
    public struct Files:Sendable {
        public let prefix:String
        public let frames:[Int:URL]
        public let first:Int
        public let last:Int
        public let size:CGSize
        public var count:Int { last-first+1 }
        public var missing:Int { count-frames.count }
        public func ordered(_ strategy:Missing) throws -> [URL?] {
            var result=[URL?](),previous:URL?
            for n in first...last {
                if let url=frames[n] { result.append(url);previous=url }
                else {
                    switch strategy {
                    case .error:throw StudioError("\(n) 番が見つかりません。欠番の扱いを選んでください。")
                    case .skip:continue
                    case .hold:result.append(previous)
                    case .clear:result.append(nil)
                    }
                }
            }
            return result
        }
    }
    private static func parse(_ url:URL) -> (String,String,Int)? {
        let name=url.deletingPathExtension().lastPathComponent
        let digits=String(name.reversed().prefix { $0.isASCII && $0.isNumber }.reversed())
        guard !digits.isEmpty,digits.count<=12,let index=Int(digits) else { return nil }
        return (String(name.dropLast(digits.count)),digits,index)
    }
    private static func picture(_ url:URL) throws -> CIImage {
        guard let img=CIImage(contentsOf:url,options:[.applyOrientationProperty:true,.cacheImmediately:true]),
              img.extent.width>=1,img.extent.height>=1,img.extent.width<=16384,img.extent.height<=16384,
              img.extent.width*img.extent.height<=80_000_000 else { throw StudioError("「\(url.lastPathComponent)」を画像として読み込めません。") }
        return img.transformed(by:.init(translationX:-img.extent.minX,y:-img.extent.minY))
    }
    /// Only take the same prefix, extension and decimal padding in this folder. Never cross symlinks.
    public static func inspect(_ start:URL) async throws -> Files {
        try await MediaWork.perform { flag in
            guard start.isFileURL,let (prefix,digits,first)=parse(start) else { throw StudioError("末尾が画像番号のファイルを選んでください。例  Shot_0001.png") }
            let folder=start.deletingLastPathComponent()
            let ext=start.pathExtension.lowercased()
            let fields:Set<URLResourceKey>=[.isRegularFileKey,.isSymbolicLinkKey]
            let paths=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(fields),options:[.skipsHiddenFiles])
            var frames=[Int:URL]()
            var last=first
            let pad = digits.count>1 && digits.first == "0" ? digits.count : 1
            for url in paths {
                try flag.check()
                guard url.pathExtension.lowercased()==ext,let (name,id,f)=parse(url),prefix==name,
                      f>=first,id==String(format:"%0*lld",pad,Int64(f)) else { continue }
                let info=try url.resourceValues(forKeys:fields)
                guard info.isRegularFile == true,info.isSymbolicLink != true else { continue }
                guard f-first<500000 else { throw StudioError("連番の範囲は一度に 50 万枚までです。番号やファイル名を確認してください。") }
                guard frames.updateValue(url,forKey:f)==nil else { throw StudioError("\(f) 番が重複しています。") }
                last=max(last,f)
            }
            guard let firstFile=frames[first] else { throw StudioError("選んだ開始画像を読み取れません。") }
            // Directory enumeration may return another URL representation of
            // the same file (including /private/var and decomposed filenames).
            let selected = try start.resourceValues(forKeys:fields)
            guard selected.isRegularFile == true,selected.isSymbolicLink != true,
                  firstFile.resolvingSymlinksInPath().path == start.resolvingSymlinksInPath().path else {
                throw StudioError("開始画像と番号が一致しません。実際の画像ファイルを選んでください。")
            }
            frames[first] = start
            let image=try picture(firstFile)
            return Files(prefix:prefix,frames:frames,first:first,last:last,size:image.extent.size)
        }
    }

    public static func convert(_ files:Files,fps:FrameRate,missing:Missing,signal:VideoSignal = .rec709,develop:RawDevelop? = nil,to movie:URL,
                               progress:@escaping @Sendable (Double)->Void = { _ in }) async throws {
        guard (1...240).contains(fps),movie.pathExtension.lowercased()=="mov" else { throw StudioError("1〜240 fps の MOV を選んでください。") }
        let list=try files.ordered(missing)
        let stage=try DeliveryPath.prepare(movie,directory:false)
        defer { try? FileManager.default.removeItem(at:stage) }
        try await MediaWork.perform { flag in
            let size=CGSize(width:2*ceil(files.size.width/2),height:2*ceil(files.size.height/2))
            let writer=try AVAssetWriter(outputURL:stage,fileType:.mov)
            defer { if writer.status == .writing { writer.cancelWriting() } }
            let settings:[String:Any]=[AVVideoCodecKey:AVVideoCodecType.proRes4444,AVVideoWidthKey:Int(size.width),
                                      AVVideoHeightKey:Int(size.height),AVVideoColorPropertiesKey:signal.color]
            guard writer.canApply(outputSettings:settings,forMediaType:.video) else { throw StudioError("この解像度では ProRes 4444 を作成できません。") }
            let input=AVAssetWriterInput(mediaType:.video,outputSettings:settings)
            input.mediaTimeScale=CMTimeScale(fps.isNTSC ? fps.timescale : fps.base*100)
            let attributes:[String:Any]=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_64RGBAHalf,
                                           kCVPixelBufferWidthKey as String:Int(size.width),kCVPixelBufferHeightKey as String:Int(size.height),
                                           kCVPixelBufferMetalCompatibilityKey as String:true,kCVPixelBufferIOSurfacePropertiesKey as String:[:]]
            let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:attributes)
            guard writer.canAdd(input) else { throw StudioError("ProRes 4444 の書き出しができません。") }
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? StudioError("動画を作成できません。") }
            writer.startSession(atSourceTime:.zero)
            guard let pool=adaptor.pixelBufferPool else { throw StudioError("フレームのメモリを確保できません。") }
            let canvas=CIImage(color:.clear).cropped(to:CGRect(origin:.zero,size:size))
            var marker = -1
            for (i,file) in list.enumerated() {
                try flag.check()
                try autoreleasepool {
                    let deadline=DispatchTime.now().uptimeNanoseconds+90_000_000_000
                    while !input.isReadyForMoreMediaData {
                        try flag.check()
                        guard writer.status == .writing,DispatchTime.now().uptimeNanoseconds<deadline else { throw writer.error ?? StudioError("ProRes の書き込みが止まりました。") }
                        Thread.sleep(forTimeInterval:0.002)
                    }
                    var ref:CVPixelBuffer?
                    guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&ref)==kCVReturnSuccess,let dst=ref else { throw StudioError("画像用のメモリが足りません。") }
                    var image=canvas
                    if let file {
                        let source=try develop?.image(file) ?? picture(file)
                        guard source.extent.size==files.size else { throw StudioError("「\(file.lastPathComponent)」の縦横サイズが先頭の画像と違います。") }
                        image=source.transformed(by:.init(translationX:0,y:size.height-files.size.height)).composited(over:canvas)
                    }
                    let target=CIRenderDestination(pixelBuffer:dst)
                    target.colorSpace=signal.space;target.alphaMode = .premultiplied
                    signal.tag(dst)
                    if develop?.scene == true {
                        target.colorSpace=RawDevelop.working
                        _=try RawDevelop.context.startTask(toRender:image,to:target).waitUntilCompleted()
                        try RawDevelop.encode(dst)
                    } else {
                        _=try FrameRenderer.wide.context.startTask(toRender:image,to:target).waitUntilCompleted()
                    }
                    guard adaptor.append(dst,withPresentationTime:fps.time(i)) else {
                        throw writer.error ?? StudioError("\(i+1) 枚目の動画変換に失敗しました。")
                    }
                }
                let next=(i+1)*500/list.count
                if next != marker { marker=next;progress(Double(marker)/501) }
            }
            input.markAsFinished()
            writer.endSession(atSourceTime:fps.time(list.count))
            let done=DispatchSemaphore(value:0)
            writer.finishWriting { done.signal() }
            guard done.wait(timeout:.now()+100) == .success,writer.status == .completed else {
                throw writer.error ?? StudioError("動画を最後まで保存できません。")
            }
        }
        try DeliveryPath.finish(stage,to:movie);progress(1)
    }
}
