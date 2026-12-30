import AVFoundation
import CoreImage
import Foundation
import KomaCore
import VideoToolbox

public enum VideoSignal:String,Codable,CaseIterable,Sendable {
    case standard, rec709, p3, hlg, pq
    public var label:String {
        switch self {
        case .standard:"標準 · Rec.709"
        case .rec709:"Rec.709 · 10 bit"
        case .p3:"P3 D65 · 10 bit"
        case .hlg:"HDR · BT.2100 HLG"
        case .pq:"HDR · BT.2100 PQ"
        }
    }
    public var hdr:Bool { self == .pq || self == .hlg }
    var primaries:String {
        if hdr { return AVVideoColorPrimaries_ITU_R_2020 }
        if self == .p3 { return AVVideoColorPrimaries_P3_D65 }
        return AVVideoColorPrimaries_ITU_R_709_2
    }
    var transfer:String {
        switch self {
        case .hlg:AVVideoTransferFunction_ITU_R_2100_HLG
        case .pq:AVVideoTransferFunction_SMPTE_ST_2084_PQ
        case .p3:AVVideoTransferFunction_IEC_sRGB
        default:AVVideoTransferFunction_ITU_R_709_2
        }
    }
    var matrix:String { hdr ? AVVideoYCbCrMatrix_ITU_R_2020 : AVVideoYCbCrMatrix_ITU_R_709_2 }
    var color:[String:String] {
        [AVVideoColorPrimariesKey:primaries,AVVideoTransferFunctionKey:transfer,AVVideoYCbCrMatrixKey:matrix]
    }
    var space:CGColorSpace {
        switch self {
        case .hlg:CGColorSpace(name:CGColorSpace.itur_2100_HLG)!
        case .pq:CGColorSpace(name:CGColorSpace.itur_2100_PQ)!
        case .p3:CGColorSpace(name:CGColorSpace.displayP3)!
        default:ColorSpaces.video
        }
    }
    func tag(_ pixel:CVPixelBuffer) {
        CVBufferSetAttachment(pixel,kCVImageBufferColorPrimariesKey,primaries as CFString,.shouldPropagate)
        CVBufferSetAttachment(pixel,kCVImageBufferTransferFunctionKey,transfer as CFString,.shouldPropagate)
        CVBufferSetAttachment(pixel,kCVImageBufferYCbCrMatrixKey,matrix as CFString,.shouldPropagate)
    }
}

public enum ProResFlavor:String,CaseIterable,Codable,Sendable {
    case proxy = "proxy",lt = "lt",standard = "422",hq = "hq",rgba = "4444",xq = "xq"
    public var label:String {
        switch self { case .proxy:"422 Proxy";case .lt:"422 LT";case .standard:"422";case .hq:"422 HQ";case .rgba:"4444";case .xq:"4444 XQ" }
    }
    public var supportsAlpha:Bool { self == .rgba || self == .xq }
    var compression:Double {
        switch self { case .proxy:0.29;case .lt:0.69;case .standard:1;case .hq:1.5;case .rgba:2.25;case .xq:3.38 }
    }
    var codec:AVVideoCodecType {
        switch self {
        case .proxy:.proRes422Proxy
        case .lt:.proRes422LT
        case .standard:.proRes422
        case .hq:.proRes422HQ
        case .rgba:.proRes4444
        case .xq:AVVideoCodecType(rawValue:"ap4x")
        }
    }
}
public struct MasterSignal:Sendable,Equatable,Codable {
    public var color:VideoSignal
    public var alpha:Bool
    public var fullPrecision:Bool
    public init(_ color:VideoSignal = .standard,alpha:Bool = false,fullPrecision:Bool = false) {
        self.color = color;self.alpha = alpha;self.fullPrecision = fullPrecision
    }
    var deep:Bool { color != .standard || fullPrecision }
    var pixel:OSType { deep ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA }
}

public extension ExportSettings {
    var master:MasterSignal {
        MasterSignal(signal,alpha:format == .alpha || transparent,fullPrecision:format == .prores && proRes != .standard)
    }
    var validity:String? {
        if signal != .standard && format != .prores && format != .hevc { return "10 bit や HDR の映像には HEVC か ProRes を選んでください。" }
        guard (0...16384).contains(shortSide),shortSide != 1, (0...1000).contains(fps),
              kilobits.map({ (64...600000).contains($0) }) ?? true,keySeconds.map({ (0.01...60).contains($0) }) ?? true else { return "解像度、フレームレート、ビットレートまたはキーフレーム間隔が範囲外です。" }
        if transparent && format != .alpha && (format != .prores || !proRes.supportsAlpha) { return "透明な背景には ProRes 4444 または 4444 XQ を選んでください。" }
        return nil
    }
}


