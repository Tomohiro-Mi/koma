import AVFoundation
import Foundation
import KomaCore
import Vision

public enum ShotAnalysis {
    public enum Subject: String, Sendable, CaseIterable {
        case automatic = "顔・注目領域", face = "顔の中心", contrast = "色と明るさ"
    }
    /// A pair of adjacent downsampled colour maps plus a third frame to reject flashes.
    /// Does not load a whole movie or use keyframe-only seeks.
    private struct Signature {
        let time: Double
        let samples: [UInt8]
        let hist: [Int]
        private static let count = 32 * 18

        init?(_ buffer: CVPixelBuffer, time: Double) {
            let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
            guard w > 0, h > 0, CVPixelBufferLockBaseAddress(buffer,.readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
            guard let addr = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let bytes = addr.assumingMemoryBound(to:UInt8.self), stride = CVPixelBufferGetBytesPerRow(buffer)
            var hist = [Int](repeating:0,count:48), s = [UInt8]()
            s.reserveCapacity(Self.count * 3)
            for y in 0..<18 {
                let row = bytes.advanced(by: (2*y+1)*h/36 * stride)
                for x in 0..<32 {
                    let i = (2*x+1)*w/64 * 4
                    for channel in 0..<3 {
                        let v = row[i+channel]
                        hist[channel*16 + Int(v >> 4)] += 1
                        s.append(v)
                    }
                }
            }
            self.samples = s; self.hist = hist; self.time = time
        }
        func difference(_ b: Signature) -> Double {
            var d = 0, h = 0, change = 0
            for i in samples.indices {
                let delta = abs(Int(samples[i])-Int(b.samples[i]))
                d += delta
                if delta >= 24 { change += 1 }
            }
            for i in hist.indices { h += abs(hist[i]-b.hist[i]) }
            let n = Double(samples.count)
            let mad = Double(d)/(255*n)
            // Avoid reacting to barely visible shifts across a histogram bucket boundary.
            return min(1, mad*0.93 + (0.24 * Double(change)/n) + min(0.40 * Double(h)/(2*n), mad*2.2))
        }
    }

    public static func boundaries(_ m: MediaItem, clip: Clip, fps:FrameRate, sensitivity:Double = 0.5, minimum:Double = 0.25,
                                  progress:@escaping @Sendable (Double) -> Void = { _ in }) async throws -> [ShotBoundary] {
        guard m.kind == .video, !clip.isFrozen, fps > 0, sensitivity.isFinite, minimum.isFinite,
              let e = await AssetStore.shared.load(m.path), let track = e.video else { throw StudioError("元の動画を開けません。") }
        let start = max(0,clip.sourceStart), stop = min(m.duration,start+clip.sourceLength(fps:fps))
        guard start < stop else { throw StudioError("使用範囲に映像がありません。") }
        let threshold = 0.55 - 0.415*sensitivity.clamped(to:0...1)
        let gap = max(1,Int((minimum.clamped(to:0...600)*Double(fps)).rounded()))
        return try await MediaWork.perform { cancel -> [ShotBoundary] in
            let rd = try AVAssetReader(asset:e.asset)
            let out = AVAssetReaderTrackOutput(track:track,outputSettings:[
                kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA
            ])
            out.alwaysCopiesSampleData = false
            guard rd.canAdd(out) else { throw StudioError("映像をデコードできません。") }
            rd.add(out)
            let base = e.videoRange.start.seconds
            rd.timeRange = CMTimeRange(start:CMTime(seconds:start+base,preferredTimescale:60000),duration:CMTime(seconds:stop-start,preferredTimescale:60000))
            guard rd.startReading() else { throw rd.error ?? StudioError("解析を始められません。") }
            defer { rd.cancelReading() }
            var earlier:Signature?, prior:Signature?, now:Signature?, result = [ShotBoundary](), n = 0
            let visits = SourceVisits(clip,fps:fps)
            result = visits.jumps.filter { $0-clip.start >= gap && clip.end-$0 >= gap }.map { ShotBoundary($0,score:1) }
            while let sample = out.copyNextSampleBuffer() {
                try cancel.check()
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds - base
                guard t.isFinite, let next = Signature(buffer,time:t) else { continue }
                n += 1
                if n % 12 == 0 { progress(((t-start)/(stop-start)).clamped(to:0...1)) }
                if let a = prior, let b = now {
                    let ab = a.difference(b)
                    if ab >= threshold {
                        let ac = a.difference(next), bc = b.difference(next)
                        // A->flash->A and highly kinetic pans should not split both ways.
                        if ac >= ab*0.62, bc <= ab*0.84, (earlier?.difference(b) ?? ab) >= ab*0.5 {
                            for f in visits.crossings(b.time) where f-clip.start >= gap && clip.end-f >= gap {
                                result.append(ShotBoundary(f,score:ab))
                            }
                        }
                    }
                }
                earlier = prior; prior = now; now = next
            }
            if rd.status == .failed { throw rd.error ?? StudioError("解析中に読み込みが止まりました。") }
            guard n > 0 else { throw StudioError("指定された範囲を読み取れません。") }
            progress(1)
            var kept = [ShotBoundary]()
            for hit in result.sorted(by:{ $0.frame < $1.frame }) {
                if let last = kept.last,hit.frame-last.frame < max(1,gap) {
                    if hit.score > last.score { kept[kept.count-1] = hit }
                } else { kept.append(hit) }
            }
            return kept
        }
    }

    /// Use exact source frames for analysis. Thumbnail caches may contain nearby I-frames.
    public static func follow(_ m:MediaItem, clip:Clip, fps:FrameRate, subject:Subject, frequency:Int = 3,
                              progress:@escaping @Sendable (Double) -> Void = { _ in }) async throws -> MotionTrail {
        guard m.kind == .video, !clip.isFrozen, fps > 0,
              let e = await AssetStore.shared.load(m.path) else { throw StudioError("被写体を追う動画を選んでください。") }
        let start = max(0,clip.sourceStart), end = min(m.duration,start+clip.sourceLength(fps:fps))
        guard end > start else { throw StudioError("使用範囲に映像がありません。") }
        let gen = AVAssetImageGenerator(asset:e.asset)
        gen.appliesPreferredTrackTransform = true; gen.maximumSize = CGSize(width:512,height:512)
        gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
        gen.dynamicRangePolicy = .forceSDR
        let n = min(120000,max(1,Int(ceil((end-start)*Double(frequency.clamped(to:1...30))))))
        var points = [TrackPoint]()
        for i in 0...n {
            try Task.checkCancellation()
            let t = max(start,min(end - max(1e-4, e.frameDuration*0.5), start + (end-start)*Double(i)/Double(n)))
            let query = CMTime(seconds:t+e.videoRange.start.seconds,preferredTimescale:60000)
            if let image = try? await gen.image(at:query).image,
               let pt = try await MediaWork.perform({ _ in locate(image,at:t,subject:subject) }) {
                points.append(pt)
            }
            progress(Double(i+1)/Double(n+1))
        }
        guard !points.isEmpty else { throw StudioError("被写体が見つかりませんでした。方法を変えるか、追跡する範囲を指定してください。") }
        return MotionTrail(points)
    }

    static func locate(_ image: CGImage, at t:Double, subject:Subject) -> TrackPoint? {
        if subject != .contrast {
            let handler = VNImageRequestHandler(cgImage:image)
            let faces = VNDetectFaceRectanglesRequest()
            try? handler.perform([faces])
            let items = (faces.results ?? []).filter { $0.confidence > 0.55 }
            if !items.isEmpty {
                var weights = 0.0, x = 0.0, y = 0.0
                for f in items {
                    let box = f.boundingBox, w = box.width*box.height
                    weights += w; x += box.midX*w; y += (1-box.midY)*w
                }
                if weights > 0 { return TrackPoint(t,x:x/weights,y:y/weights) }
            }
            if subject == .face { return nil }
            let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
            try? handler.perform([saliency])
            if let b = saliency.results?.first?.salientObjects?.max(by:{ $0.confidence < $1.confidence }) {
                return TrackPoint(t,x:b.boundingBox.midX,y:1-b.boundingBox.midY,confidence:0.8)
            }
        }
        // Colour distance from median border colour. Useful for demos on a plain backdrop.
        let w = 64, h = 36
        var px = [UInt8](repeating:0,count:w*h*4)
        guard let c = CGContext(data:&px,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:ColorSpaces.srgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        var border = [Int]()
        for y in 0..<h { for x in 0..<w where x == 0 || y == 0 || x == w-1 || y == h-1 { border.append((y*w+x)*4) } }
        let base = (0..<3).map { k in Int(border.map { px[$0+k] }.sorted()[border.count/2]) }
        var sum = 0.0, sx = 0.0, sy = 0.0
        for y in 0..<h {
            for x in 0..<w {
                let i = (y*w+x)*4
                var d = 0
                for k in 0..<3 { d += abs(Int(px[i+k])-base[k]) }
                let weight = pow(max(0,Double(d)-90)/675,2)
                sum += weight; sx += weight*(Double(x)+0.5); sy += weight*(Double(y)+0.5)
            }
        }
        return sum > 0.01 ? TrackPoint(t,x:sx/sum/Double(w),y:sy/sum/Double(h),confidence:0.55) : nil
    }
}
