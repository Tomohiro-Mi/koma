import AVFoundation
import CoreImage
import Foundation
import ImageIO
import KomaCore
import UniformTypeIdentifiers

/// お試し用・検証用の素材を描いて保存する（実在の写真は使わない）
public enum SampleMedia {
    /// 12か月分の写真と短い動画を作る
    public static func make(in folder: URL, year: Int = 2026, photos: Int = 36, movies: Int = 6) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sizes = [CGSize(width: 1600, height: 1067), CGSize(width: 1067, height: 1600), CGSize(width: 1600, height: 1200), CGSize(width: 1600, height: 900)]
        for i in 0..<photos {
            let month = i * 12 / photos
            let day = 1 + (i * 11) % 27, size = sizes[i % 4]
            let zoom = 1.0 + 0.18 * Double(i % 3)
            let image = SampleScenes.image(month, size: size)
                .transformed(by: CGAffineTransform(translationX: size.width / 2, y: size.height / 2).scaledBy(x: i % 2 == 0 ? zoom : -zoom, y: zoom).translatedBy(x: -size.width / 2, y: -size.height / 2))
                .cropped(to: CGRect(origin: .zero, size: size))
            guard let cg = FrameRenderer.shared.cgImage(image, size: size) else { continue }
            let url = folder.appendingPathComponent(String(format: "IMG_%04d.jpg", 100 + i))
            let stamp = String(format: "%04d:%02d:%02d %02d:%02d:00", year, month + 1, day, 9 + i % 10, (i * 13) % 60)
            guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 0.88, kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: stamp]] as CFDictionary)
            CGImageDestinationFinalize(d)
        }
        for i in 0..<movies {
            let month = (i * 12 / max(1, movies) + 1) % 12
            let date = DateComponents(calendar: Calendar(identifier: .gregorian), year: year, month: month + 1, day: 15, hour: 14).date!
            try await movie(folder.appendingPathComponent(String(format: "MOV_%04d.mov", 500 + i)), size: i % 3 == 2 ? CGSize(width: 720, height: 1280) : CGSize(width: 1280, height: 720),
                            seconds: 5, fps: i % 2 == 0 ? 30 : 60, date: date, tone: 260 + Double(i) * 60) { t, size in
                let k = 1.15 + 0.1 * sin(t)
                return SampleScenes.image(month, size: size).transformed(by: CGAffineTransform(translationX: size.width / 2 + 40 * sin(t * 1.3), y: size.height / 2).scaledBy(x: k, y: k).translatedBy(x: -size.width / 2, y: -size.height / 2))
            }
        }
    }

    /// 絵と音を指定して動画を作る。音は一定の高さの正弦波（0 なら無音トラックなし）。
    public static func movie(_ url: URL, size: CGSize, seconds: Double, fps: FrameRate, date: Date? = nil, tone: Double = 440, orientation: CGAffineTransform = .identity,
                             toneLevel: (@Sendable (Double) -> Double)? = nil, draw: @escaping (Double, CGSize) -> CIImage) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        if let date {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
            let m = AVMutableMetadataItem(); m.identifier = .quickTimeMetadataCreationDate; m.dataType = kCMMetadataBaseDataType_UTF8 as String; m.value = f.string(from: date) as NSString
            writer.metadata = [m]
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
        ])
        video.transform = orientation
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        var audio: AVAssetWriterInput?
        if tone > 0 {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000])
            writer.add(a); audio = a
        }
        writer.startWriting(); writer.startSession(atSourceTime: .zero)
        let count = Int((seconds * Double(fps)).rounded())
        let chunk = 4800
        var sent = 0
        /// 映像と音は同じくらいの時刻まで交互に渡さないと、書き込み側が片方を待って止まる
        func feedAudio(upTo limit: Double) {
            while let a = audio, sent < Int(min(seconds, limit) * 48000), a.isReadyForMoreMediaData {
                let n = min(chunk, Int(seconds * 48000) - sent)
                a.append(toneBuffer(tone, from: sent, count: n, level: toneLevel)); sent += n
            }
            // 渡し終えたらすぐ閉じる。開いたままだと、続きの音を待って映像も受け取らなくなる
            if let a = audio, sent >= Int(seconds * 48000) { a.markAsFinished(); audio = nil }
        }
        for i in 0..<count {
            let t = Double(i) / Double(fps)
            feedAudio(upTo: t + 1)
            var waited = 0
            while !video.isReadyForMoreMediaData {
                feedAudio(upTo: t + 2); try await Task.sleep(for: .milliseconds(1)); waited += 1
                if writer.status == .failed || waited > 5000 { throw writer.error ?? NSError(domain: "Koma", code: 2, userInfo: [NSLocalizedDescriptionKey: "書き込みが進みません（\(i) コマ目、音 \(Double(sent) / 48000) 秒、音の受け入れ \(audio?.isReadyForMoreMediaData ?? false)）"]) }
            }
            guard let b = PixelBuffers.make(Int(size.width), Int(size.height)) else { continue }
            let target = CIRenderDestination(pixelBuffer: b); target.colorSpace = ColorSpaces.video
            for (k, v) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2), (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] { CVBufferSetAttachment(b, k, v, .shouldPropagate) }
            _ = try FrameRenderer.shared.context.startTask(toRender: draw(t, size).cropped(to: CGRect(origin: .zero, size: size)), to: target).waitUntilCompleted()
            adaptor.append(b, withPresentationTime: fps.time(i))
        }
        video.markAsFinished()
        while audio != nil { feedAudio(upTo: seconds); try await Task.sleep(for: .milliseconds(1)) }
        writer.endSession(atSourceTime: fps.time(count))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private static func toneBuffer(_ hz: Double, from: Int, count: Int, level: (@Sendable (Double) -> Double)?) -> CMSampleBuffer {
        var samples = [Float](repeating: 0, count: count * 2)
        for i in 0..<count {
            let t = Double(from+i)/48000
            let v = Float((level?(t) ?? 0.25) * sin(2 * .pi * hz * t))
            samples[i*2] = v; samples[i*2+1] = v
        }
        let bytes = samples.count * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes)
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: count, presentationTimeStamp: CMTime(value: CMTimeValue(from), timescale: 48000), packetDescriptions: nil, sampleBufferOut: &sample)
        return sample!
    }

    // MARK: コマ番号を埋め込んだ検証用の絵

    /// 画面上部の 12 個の白黒で番号を表す
    public static func coded(_ n: Int, size: CGSize) -> CIImage {
        var image = CIImage(color: CIColor(red: 0.2, green: 0.35, blue: 0.5, colorSpace: ColorSpaces.srgb)!).cropped(to: CGRect(origin: .zero, size: size))
        let w = size.width / 12
        for b in 0..<12 {
            let on = n >> b & 1 == 1
            image = CIImage(color: on ? .white : .black).cropped(to: CGRect(x: Double(b) * w, y: size.height * 0.5, width: w, height: size.height * 0.5)).composited(over: image)
        }
        return image
    }
    public static func decode(_ image: CGImage) -> Int {
        let w = 120, h = 20
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: ColorSpaces.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (0..<12).reduce(0) { $0 | (px[(5 * w + $1 * 10 + 5) * 4] > 127 ? 1 << $1 : 0) }
    }
}
