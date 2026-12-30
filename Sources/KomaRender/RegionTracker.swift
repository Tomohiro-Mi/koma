import AVFoundation
import Foundation
import KomaCore
import Vision

public enum RegionTracker {
    public enum Method:String, CaseIterable, Sendable {
        case subject = "物体と大きさ", patch = "模様と位置"
    }
    /// Track visible pixels at timeline time (including rotation, crop, reframing
    /// and speed) rather than reinterpreting the rectangle in raw camera coordinates.
    public static func track(_ project:Project, clipID:UUID, regionID:UUID, from:Int, through:Int? = nil,
                             method:Method = .subject, progress:@escaping @Sendable (Double)->Void = {_ in}) async throws -> MotionTrail {
        var p = project
        guard let c = p.clip(clipID),let target = c.rig.regions.first(where:{ $0.id == regionID }), c.range.contains(from) else {
            throw StudioError("追跡を始める位置とマスクを指定してください。")
        }
        let last = min(c.end-1,max(c.start,through ?? (c.end-1))), fps = p.fps
        guard from != last, abs(last-from) < 600000 else { throw StudioError("追跡する範囲は 2〜600,000 コマにしてください。") }
        let t0 = c.designTime(Double(from-c.start),fps:fps)
        let box = target.path.value(at:t0).bounds
        guard box.w >= 0.012,box.h >= 0.012,box.x >= -0.001,box.y >= -0.001,box.x+box.w <= 1.001,box.y+box.h <= 1.001 else {
            throw StudioError("追跡する範囲を画面の内側に収め、少し大きくしてください。")
        }
        // Hide only the region being measured and later effects. For adjustment layers
        // the tracks underneath are the actual input to the measurement.
        guard let l = p.locate(c.id) else { throw StudioError("対象を選び直してください。") }
        if let k = p.tracks[l.track].clips[l.clip].composite?.regions.firstIndex(where:{ $0.id == regionID }) {
            p.tracks[l.track].clips[l.clip].composite?.regions.removeSubrange(k...)
        }
        for i in p.tracks.indices {
            if i > l.track && p.tracks[i].kind == .video { p.tracks[i].isHidden = true }
            p.tracks[i].isMuted = true
        }
        p = p.renderTimeline
        let scale = min(1,640/max(p.settings.size.width,p.settings.size.height))
        var settings = ExportSettings()
        settings.range = min(from,last)..<(max(from,last)+1)
        settings.shortSide = max(2,Int((min(p.settings.size.width,p.settings.size.height)*scale).rounded()))
        let stream = try await FrameStream.prepare(p,settings)
        return try await MediaWork.perform { flag in
            let handler = VNSequenceRequestHandler()
            var latest = box, prior = box
            var request:VNTrackObjectRequest?
            var template:Pattern?
            var samples = [TrackPoint]()
            try stream.ordered(flag,reverse:last < from) { pixels,f in
                var confidence = 1.0
                let first = samples.isEmpty
                if first { template = Pattern(pixels,box) }
                var found:UnitRect?
                if method == .subject {
                    autoreleasepool {
                        let rect = CGRect(x:latest.x,y:1-latest.y-latest.h,width:latest.w,height:latest.h)
                        if request == nil {
                            request = VNTrackObjectRequest(detectedObjectObservation:VNDetectedObjectObservation(boundingBox:rect))
                            request?.trackingLevel = .accurate
                        }
                        guard let req = request else { return }
                        req.isLastFrame = f == last
                        try? handler.perform([req],on:pixels)
                        if let hit = req.results?.first as? VNDetectedObjectObservation, hit.confidence > 0.38 {
                            let r = hit.boundingBox
                            if r.width >= 0.01 && r.height >= 0.01 && (0...1).contains(r.midX) && (0...1).contains(r.midY) {
                                found = UnitRect(r.minX,1-r.maxY,r.width,r.height)
                                confidence = Double(hit.confidence)
                                req.inputObservation = hit
                            }
                        }
                        if found == nil { request = nil }
                    }
                }
                if !first {
                    if let found {
                        prior = latest; latest = found
                    } else if let match = template?.match(pixels,latest,prior) {
                        confidence = match.1
                        prior = latest
                        if confidence >= 0.25 { latest = match.0 }
                    } else { confidence = 0; prior = latest }
                }
                let t = c.designTime(Double(f-c.start),fps:fps)
                samples.append(TrackPoint(t,rect:latest,confidence:confidence.clamped(to:0...1)))
                if samples.count % 4 == 0 { progress(Double(abs(f-from)+1)/Double(abs(last-from)+1)) }
            }
            guard samples.count > 1 else { throw StudioError("追跡できるフレームが足りません。") }
            progress(1)
            return MotionTrail(samples)
        }
    }

    /// Deterministic fallback for flat graphics, markers and subjects that Vision
    /// cannot track. The surrounding border carries information even on a solid card.
    private struct Pattern {
        let w:Int,h:Int
        var template:[(Int,Int,Int,Int,Int)] = []
        init?(_ pixels:CVPixelBuffer,_ rect:UnitRect) {
            w = CVPixelBufferGetWidth(pixels); h = CVPixelBufferGetHeight(pixels)
            guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(pixels,.readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(pixels,.readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to:UInt8.self) else { return nil }
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            let x0 = Int(((rect.x+0.5*rect.w)*Double(w)).rounded()), y0 = Int(((rect.y+0.5*rect.h)*Double(h)).rounded())
            for j in -6...6 { for i in -6...6 {
                let x = Int((Double(i)*rect.w*Double(w)/10).rounded()),y = Int((Double(j)*rect.h*Double(h)/10).rounded())
                guard (0..<w).contains(x0+x),(0..<h).contains(y0+y) else { continue }
                let n = (y0+y)*stride+4*(x0+x)
                template.append((x,y,Int(base[n]),Int(base[n+1]),Int(base[n+2])))
            } }
            guard !template.isEmpty else { return nil }
        }
        func match(_ pixels:CVPixelBuffer,_ last:UnitRect,_ before:UnitRect) -> (UnitRect,Double)? {
            guard CVPixelBufferGetWidth(pixels) == w, CVPixelBufferGetHeight(pixels) == h,
                  CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(pixels,.readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(pixels,.readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to:UInt8.self) else { return nil }
            let strideBytes = CVPixelBufferGetBytesPerRow(pixels)
            let x0 = Int(((last.x+0.5*last.w)*Double(w)).rounded())
            let y0 = Int(((last.y+0.5*last.h)*Double(h)).rounded())
            let vx = Int(((last.x-before.x)*Double(w)).rounded()).clamped(to:-32...32)
            let vy = Int(((last.y-before.y)*Double(h)).rounded()).clamped(to:-32...32)
            let d = Int((min(last.w*Double(w),last.h*Double(h))*0.36).rounded()).clamped(to:9...32)
            var best = Int.max, bx = x0, by = y0, pure = 0
            func evaluate(_ x:Int,_ y:Int) {
                guard x >= 0,y >= 0,x < w,y < h else { return }
                var error = 0
                for (dx,dy,b,g,r) in template {
                    let a = x+dx,c = y+dy
                    if a < 0 || a >= w || c < 0 || c >= h { error += 300 }
                    else {
                        let i = c*strideBytes+4*a
                        error += abs(b-Int(base[i])) + abs(g-Int(base[i+1])) + abs(r-Int(base[i+2]))
                    }
                    if error >= best { return }
                }
                let score = error+(abs(x-x0-vx)+abs(y-y0-vy))*8
                if score < best { best = score; bx = x; by = y; pure = error }
            }
            evaluate(x0+vx,y0+vy)
            for y in stride(from:-d,through:d,by:3) { for x in stride(from:-d,through:d,by:3) { evaluate(x0+vx+x,y0+vy+y) } }
            let a = bx, b = by
            for y in (b-2)...(b+2) { for x in (a-2)...(a+2) { evaluate(x,y) } }
            let x = (Double(bx)/Double(w)-last.w/2).clamped(to:0...max(0,1-last.w))
            let y = (Double(by)/Double(h)-last.h/2).clamped(to:0...max(0,1-last.h))
            return (UnitRect(x,y,last.w,last.h),max(0,1-Double(pure)/(Double(template.count)*300)))
        }
    }
}
