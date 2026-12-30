import AVFoundation
import CoreImage
import Foundation
import KomaCore
import MediaToolbox
import VideoToolbox

/// CinemaDNG の現像の設定
public struct RawDevelop:Sendable,Equatable {
    /// 露出の補正（段）
    public var exposure = 0.0
    /// 色温度。nil なら撮影時の値。
    public var temperature:Double?
    public var tint = 0.0
    public var denoise = false
    /// ACEScct の符号値で残す。false なら Rec.709 に仕上げる。
    public var scene = true
    public init() {}

    static let working = CGColorSpace(name:CGColorSpace.acescgLinear)!
    static let context = CIContext(options:[.workingColorSpace:working,.workingFormat:CIFormat.RGBAh,.cacheIntermediates:false,.name:"koma.raw"])
    /// half の全 65536 値に対する ACEScct の値
    static let curve:[UInt16] = (0...65535).map { i in
        let x = Double(Float(Float16(bitPattern:UInt16(i))))
        guard x.isFinite else { return Float16(x > 0 ? 1.468 : 0.0729).bitPattern }
        return Float16(encode(x)).bitPattern
    }
    /// S-2016-001（ACEScct）
    static func encode(_ x:Double) -> Double { x <= 0.0078125 ? 10.5402377416545*x+0.0729055341958355 : (log2(x)+9.72)/17.52 }

    func image(_ url:URL) throws -> CIImage {
        guard let f = CIRAWFilter(imageURL:url) else { throw StudioError("「\(url.lastPathComponent)」は現像できない RAW です。") }
        f.exposure = Float(exposure)
        if let temperature { f.neutralTemperature = Float(temperature);f.neutralTint = Float(tint) }
        if !denoise {
            if f.isLuminanceNoiseReductionSupported { f.luminanceNoiseReductionAmount = 0 }
            if f.isColorNoiseReductionSupported { f.colorNoiseReductionAmount = 0 }
        }
        if scene {
            // 見た目を作る処理をすべて切り、光の量に比例した値だけを取り出す
            f.boostAmount = 0;f.boostShadowAmount = 0;f.shadowBias = 0;f.isGamutMappingEnabled = false
            if f.isContrastSupported { f.contrastAmount = 0 }
            if f.isLocalToneMapSupported { f.localToneMapAmount = 0 }
            if f.isSharpnessSupported { f.sharpnessAmount = 0 }
            if f.isDetailSupported { f.detailAmount = 0 }
            f.extendedDynamicRangeAmount = 2
        }
        guard let img = f.outputImage,img.extent.width >= 1,img.extent.height >= 1,img.extent.width <= 16384,img.extent.height <= 16384 else {
            throw StudioError("「\(url.lastPathComponent)」を現像できません。")
        }
        return img.transformed(by:.init(translationX:-img.extent.minX,y:-img.extent.minY))
    }
    /// ACEScg の光の値を ACEScct の符号値に置き換える。画素ごとに独立なので行で分けて並行に行う。
    static func encode(_ buffer:CVPixelBuffer) throws {
        guard CVPixelBufferLockBaseAddress(buffer,[]) == kCVReturnSuccess,let base = CVPixelBufferGetBaseAddress(buffer) else { throw StudioError("画像用のメモリを開けません。") }
        defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
        let w = CVPixelBufferGetWidth(buffer),h = CVPixelBufferGetHeight(buffer),stride = CVPixelBufferGetBytesPerRow(buffer),one = Float16(1).bitPattern
        nonisolated(unsafe) let start = base
        curve.withUnsafeBufferPointer { t in
            nonisolated(unsafe) let table = t
            DispatchQueue.concurrentPerform(iterations:h) { y in
                let row = (start+y*stride).assumingMemoryBound(to:UInt16.self)
                for x in 0..<w { let p = row+4*x;p[0] = table[Int(p[0])];p[1] = table[Int(p[1])];p[2] = table[Int(p[2])];p[3] = one }
            }
        }
    }
}

public enum CameraRaw {
    /// カメラの形式と、そのとき使うもの
    public enum Kind:Sendable,Equatable {
        case dng,red,arri,system
        public static func of(_ url:URL) -> Kind {
            switch url.pathExtension.lowercased() { case "dng":.dng;case "r3d":.red;case "ari","arx":.arri;case "mxf":.arri;default:.system }
        }
    }
    /// 追加した「メディア機能拡張」の形式とデコーダーを、Koma の再生・書き出しでも使えるようにする
    public static func registerExtensions() {
        VTRegisterProfessionalVideoWorkflowVideoDecoders()
        MTRegisterProfessionalVideoWorkflowFormatReaders()
    }
    /// 利用者がメーカーから入手して置いた変換ツール
    public static func tool(_ kind:Kind,folder:String = "") -> URL? {
        let own = folder.isEmpty ? [] : [folder]
        switch kind {
        case .red:return LocalProgram.find("REDline",override:"KOMA_RAW_DIR",locations:own+["/Applications/REDCINE-X Professional/REDCINE-X PRO.app/Contents/MacOS","/Applications/REDCINE-X PRO.app/Contents/MacOS"])
        case .arri:return LocalProgram.find("art-cmd",override:"KOMA_RAW_DIR",locations:own+["/Applications/art-cmd/bin"])
        default:return nil
        }
    }
    /// CinemaDNG に記録されたコマ数（FrameRate タグ 51044）
    static func rate(_ url:URL) -> FrameRate? {
        guard let h = try? FileHandle(forReadingFrom:url),let d = try? h.read(upToCount:1<<20) else { return nil }
        try? h.close()
        guard d.count > 16 else { return nil }
        let b = [UInt8](d),little = b[0] == 0x49
        func n(_ at:Int,_ size:Int) -> Int? {
            guard at >= 0,at+size <= b.count else { return nil }
            let part = b[at..<at+size];return (little ? Array(part.reversed()) : Array(part)).reduce(0) { $0<<8|Int($1) }
        }
        guard n(2,2) == 42,let ifd = n(4,4),let count = n(ifd,2) else { return nil }
        for i in 0..<min(count,512) where n(ifd+2+12*i,2) == 51044 {
            guard let at = n(ifd+10+12*i,4),let a = n(at,4),let c = n(at+4,4),c > 0 else { return nil }
            return FrameRate(nearest:Double(a)/Double(c))
        }
        return nil
    }
    public struct Sequence:Sendable { public let files:ImageSeries.Files;public let fps:FrameRate? }
    public static func inspect(_ start:URL) async throws -> Sequence {
        let found = try await ImageSeries.inspect(start)
        let size = try await MediaWork.perform { _ in try RawDevelop().image(start).extent.size }
        return .init(files:.init(prefix:found.prefix,frames:found.frames,first:found.first,last:found.last,size:size),fps:rate(start))
    }
    /// 現像した 1 枚。画面の確認用に表示の色で返す。
    public static func preview(_ url:URL,_ develop:RawDevelop,pixels:Int = 900) async throws -> CGImage {
        try await MediaWork.perform { _ in
            var look = develop;look.scene = false
            let i = try look.image(url),k = min(1,Double(pixels)/max(i.extent.width,i.extent.height))
            let small = i.transformed(by:.init(scaleX:k,y:k))
            guard let out = FrameRenderer.shared.context.createCGImage(small,from:small.extent.integral) else { throw StudioError("現像した絵を表示できません。") }
            return out
        }
    }

    /// REDline / art-cmd の引数。いずれも各社の公開マニュアルに載っている指定だけを使う。
    static func redArguments(_ input:URL,_ folder:URL) -> [String] {
        // 201 = ProRes、4 = 4444、34 = Log3G10、25 = REDWideGamutRGB
        ["--i",input.path,"--outDir",folder.path,"--o","clip","--format","201","--PRcodec","4","--gammaCurve","34","--colorSpace","25"]
    }
    static func arriArguments(_ input:URL,_ output:URL?) -> [String] {
        ["process","--input",input.path,"--video-codec","prores4444"]+(output.map { ["--output",$0.path] } ?? ["--ls-target-colorspaces"])
    }
    /// メーカーのツールで Log の ProRes 4444 に変換する。戻り値は撮影時の色空間の名前。
    public static func convert(_ input:URL,kind:Kind,folder:String = "",to movie:URL,progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> String {
        guard let program = tool(kind,folder:folder) else {
            throw StudioError(kind == .red ? "REDline が見つかりません。RED の REDCINE-X PRO を入れるか、フォルダを指定してください。" : "art-cmd が見つかりません。ARRI Reference Tool CMD を入れるか、フォルダを指定してください。")
        }
        guard movie.pathExtension.lowercased() == "mov" else { throw StudioError("保存先は MOV にしてください。") }
        // ARRI の 1 コマ 1 ファイルの形式は、フォルダを渡す
        let source = ["ari","arx"].contains(input.pathExtension.lowercased()) ? input.deletingLastPathComponent() : input
        let stage = try DeliveryPath.prepare(movie,directory:false)
        let work = movie.deletingLastPathComponent().appendingPathComponent(".koma-raw-\(UUID().uuidString)",isDirectory:true)
        defer { try? FileManager.default.removeItem(at:stage);try? FileManager.default.removeItem(at:work) }
        try FileManager.default.createDirectory(at:work,withIntermediateDirectories:false)
        let space = try await MediaWork.perform { flag -> String in
            if kind == .red {
                try LocalProgram.run(program,args:redArguments(source,work),in:work,flag:flag,timeout:24*3600)
                guard let made = try FileManager.default.contentsOfDirectory(at:work,includingPropertiesForKeys:nil).first(where:{ $0.pathExtension.lowercased() == "mov" }) else { throw StudioError("REDline が動画を作りませんでした。") }
                try FileManager.default.moveItem(at:made,to:stage)
                return "Log3G10 REDWideGamutRGB"
            }
            let list = try LocalProgram.run(program,args:arriArguments(source,nil),in:work,flag:flag)
            // 先頭が、その素材をそのまま変換したときの色空間
            let old = (list.range(of:"AWG3")?.lowerBound).map { a in list.range(of:"AWG4").map { a < $0.lowerBound } ?? true } ?? false
            guard old || list.contains("AWG4") else { throw StudioError("ARRI の素材として読み取れません。") }
            let mxf = work.appendingPathComponent("clip.mxf")
            try LocalProgram.run(program,args:arriArguments(source,mxf),in:work,flag:flag,timeout:24*3600)
            guard let ffmpeg = LocalProgram.find("ffmpeg",override:"KOMA_FFMPEG_DIR") else { throw StudioError("MXF を MOV に移すため、FFmpeg が必要です。") }
            // 画は作り直さず、入れ物だけを替える
            try LocalProgram.run(ffmpeg,args:["-nostdin","-v","error","-y","-i",mxf.path,"-map","0:v:0","-map","0:a?","-c","copy","-f","mov",stage.path],in:work,flag:flag,timeout:6*3600)
            return old ? "ARRI LogC3 (EI800)" : "ARRI LogC4"
        }
        try DeliveryPath.finish(stage,to:movie);progress(1)
        return space
    }
}
