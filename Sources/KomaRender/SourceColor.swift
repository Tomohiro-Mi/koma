import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import KomaCore

enum SourceColor {
    /// Some MOVs have an unspecified nclc transfer but a valid ProRes picture
    /// header. Read only the first 25 bytes of one compressed frame, and only
    /// as a fallback. An explicit track transfer always takes precedence.
    static func missingTag(_ asset:AVURLAsset,track:AVAssetTrack?) async -> VideoSignal? {
        guard let track,let desc = try? await track.load(.formatDescriptions).first else { return nil }
        let codec = CMFormatDescriptionGetMediaSubType(desc)
        let proRes:[FourCharCode] = [kCMVideoCodecType_AppleProRes422,kCMVideoCodecType_AppleProRes422HQ,
            kCMVideoCodecType_AppleProRes422LT,kCMVideoCodecType_AppleProRes422Proxy,kCMVideoCodecType_AppleProRes4444,kCMVideoCodecType_AppleProRes4444XQ]
        guard proRes.contains(codec),CMFormatDescriptionGetExtension(desc,extensionKey:kCMFormatDescriptionExtension_TransferFunction) == nil else { return nil }
        return try? await MediaWork.perform { flag -> VideoSignal? in
            try flag.check()
            let reader = try AVAssetReader(asset:asset)
            let output = AVAssetReaderTrackOutput(track:track,outputSettings:nil)
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            guard reader.startReading() else { return nil }
            defer { reader.cancelReading() }
            // AVAssetReader may emit a format-change marker with zero samples.
            var first:CMBlockBuffer?
            while let next = output.copyNextSampleBuffer() {
                try flag.check()
                if next.numSamples > 0 { first = next.dataBuffer;break }
            }
            guard let block = first,block.dataLength >= 36 else { return nil }
            var bytes = [UInt8](repeating:0,count:25)
            guard CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:25,destination:&bytes) == kCMBlockBufferNoErr,
                  bytes[4...7].elementsEqual("icpf".utf8), Int(bytes[8])*256+Int(bytes[9]) >= 28 else { return nil }
            // SMPTE RDD 36 frame header. No wild guess when the bitstream is
            // untagged or has unexpected primaries.
            switch (bytes[22],bytes[23],bytes[24]) {
            case (9,18,9):return .hlg
            case (9,16,9):return .pq
            case (12,13,1):return .p3
            default:return nil
            }
        }
    }

    static func image(_ buffer:CVPixelBuffer,clip:Clip,master:MasterSignal,hint:VideoSignal?,managed:Bool,coded:Bool = false) -> CIImage {
        if coded { return CIImage(cvPixelBuffer:buffer,options:[.colorSpace:NSNull()]) }
        guard managed else { return CIImage(cvPixelBuffer:buffer) }
        let override = clip.gradeGraph?.enabled == true ? clip.gradeGraph?.source ?? .auto : .auto
        let space:VideoSignal?
        switch override {
        case .encoded:return CIImage(cvPixelBuffer:buffer,options:[.colorSpace:NSNull()])
        case .rec709:space = .rec709
        case .p3:space = .p3
        case .hlg:space = .hlg
        case .pq:space = .pq
        case .auto:space = hint
        }
        let image = space.map { CIImage(cvPixelBuffer:buffer,options:[.colorSpace:$0.space]) } ?? CIImage(cvPixelBuffer:buffer)
        guard !master.color.hdr else { return image }
        let transfer = space?.transfer ?? (CVBufferCopyAttachment(buffer,kCVImageBufferTransferFunctionKey,nil) as? String)
        if transfer == VideoSignal.hlg.transfer || transfer == VideoSignal.pq.transfer {
            let f = CIFilter.toneMapHeadroom()
            f.inputImage = image
            f.sourceHeadroom = image.contentHeadroom > 1 ? image.contentHeadroom : 1000/203
            f.targetHeadroom = 1
            return f.outputImage ?? image
        }
        return image
    }
}
