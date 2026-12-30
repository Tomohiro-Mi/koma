import CoreImage
import Foundation
import KomaCore
import Vision
import simd

public enum PortraitAnalyzer {
    public struct Options:Sendable {
        public var mode = Portrait.Mode.gaze
        public var interval = 1
        public var gap = 0.18
        public var longSide = 1280
        public var range:Range<Int>?
        public var landmarks = true
        public init() {}
    }
    public struct Report:Sendable {
        public let rig:Portrait
        public let measured:Int
        public let noFaces:[Int]
        public let skippedGaze:[Int]
    }
    public static func analyze(_ project:Project,clip:UUID,options o:Options,
                               progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> Report {
        guard let c = project.clip(clip),let l = project.locate(clip),!project.tracks[l.track].isHidden,
              project.tracks[l.track].kind == .video,c.isEnabled else {
            throw StudioError("表示中の映像クリップを選択してください。")
        }
        let span = (o.range ?? c.range).clamped(to:c.range)
        guard (1...24).contains(o.interval),(0...1).contains(o.gap),(320...4096).contains(o.longSide),
              !span.isEmpty,span.count/o.interval < 320000 else {
            throw StudioError("検出の間隔か処理範囲を調整してください。")
        }
        var p = project
        p.update(clip) { $0.rig.portrait = nil }
        var settings = ExportSettings();settings.range = span
        let scale = min(1,Double(o.longSide)/max(p.settings.size.width,p.settings.size.height))
        settings.shortSide = max(2,Int((min(p.settings.size.width,p.settings.size.height)*scale).rounded()))
        var prepared = try await FrameStream.prepare(p,settings)
        prepared.isolate = clip
        let stream = prepared,rate = project.fps
        return try await MediaWork.perform { flag in
            var missing = [Int](),skipped = [Int](),count = 0
            let gap = max(1.001*Double(o.interval)/Double(max(1,rate)),o.gap)
            var builder = Tracker(gap:gap,mode:o.mode)
            try stream.scan(flag,progress:progress) { image,frame in
                guard (frame-span.lowerBound)%o.interval == 0 || frame == span.upperBound-1 else { return }
                try flag.check()
                let t = c.designTime(Double(frame-c.start),fps:rate)
                let observations = try detect(image,seconds:t,landmarks:o.landmarks || o.mode == .gaze || o.mode == .bar)
                if observations.isEmpty { missing.append(frame) }
                else if observations.contains(where:{ !$0.correctable }) { skipped.append(frame) }
                try builder.add(observations,at:t)
                count += 1
            }
            let rig = try builder.finish()
            guard !rig.tracks.isEmpty else { throw StudioError("顔が見つかりませんでした。より大きな解析サイズか手動の範囲を試してください。") }
            return Report(rig:rig,measured:count,noFaces:missing,skippedGaze:skipped)
        }
    }

    static func detect(_ image:CIImage,seconds:Double,landmarks:Bool) throws -> [Portrait.Detection] {
        let req:VNRequest = landmarks ? VNDetectFaceLandmarksRequest():VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(ciImage:image,orientation:.up,options:[:])
        try handler.perform([req])
        let raw = req.results as? [VNFaceObservation] ?? []
        return raw.sorted { $0.boundingBox.minX < $1.boundingBox.minX }.compactMap { obs in
            measurement(obs,seconds:seconds,size:image.extent.size)
        }
    }

    private typealias Point = SIMD2<Double>
    private static func measurement(_ f:VNFaceObservation,seconds:Double,size:CGSize) -> Portrait.Detection? {
        let w = size.width,h = size.height,bb = f.boundingBox
        guard bb.width*w >= 4,bb.height*h >= 4,f.confidence > 0.12,bb.intersects(CGRect(x:0,y:0,width:1,height:1)) else { return nil }
        let face = UnitRect(bb.minX,1-bb.maxY,bb.width,bb.height)
        var result = Portrait.Detection(seconds:seconds,rect:face)
        guard let features = f.landmarks else { return result }
        func points(_ region:VNFaceLandmarkRegion2D?) -> [Point] {
            (region?.normalizedPoints ?? []).map { p in
                Point((bb.minX+Double(p.x)*bb.width)*w,(1-bb.minY-Double(p.y)*bb.height)*h)
            }
        }
        let l = points(features.leftEye),r = points(features.rightEye)
        guard l.count >= 5,r.count >= 5 else { return result }
        let axis = r.reduce(.zero,+)/Double(r.count) - l.reduce(.zero,+)/Double(l.count)
        guard simd_length(axis) >= 15 else { return result }
        let u = simd_normalize(axis)*(axis.x < 0 ? -1.0:1),v = Point(-u.y,u.x)
        func eye(_ points:[Point],pupil:Point?) -> Portrait.Eye? {
            guard let p = pupil else { return nil }
            let a = points.map { simd_dot($0,u) },b = points.map { simd_dot($0,v) }
            let x = a.min()!,y = b.min()!,width = a.max()!-x,height = b.max()!-y
            guard width >= 5,height >= 0 else { return nil }
            let center = u*(x+0.5*width)+v*(y+0.5*height)
            let du = simd_dot(p-center,u)/width,dv = simd_dot(p-center,v)/width
            guard max(abs(du),abs(dv))<0.6,height/width < 1 else { return nil }
            return Portrait.Eye(x:center.x/w,y:center.y/h,dx:u.x*width/w,dy:u.y*width/h,opening:height/width,u:du,v:dv)
        }
        result.left = eye(l,pupil:points(features.leftPupil).first)
        result.right = eye(r,pupil:points(features.rightPupil).first)
        guard let a = result.left,let b = result.right else { return result }
        let width = min(hypot(a.dx*w,a.dy*h),hypot(b.dx*w,b.dy*h))
        let yaw = abs(f.yaw?.doubleValue ?? 0),pitch = abs(f.pitch?.doubleValue ?? 0)
        let angle = min((0.76-yaw)/0.38,(0.61-pitch)/0.32)
        let bilateral = 1-max(0,abs(a.u-b.u)-0.1)*4
        result.quality = min(1,(width-6)/12,angle,bilateral,Double(f.confidence)).clamped(to:0...1)
        return result
    }


    struct Tracker {
        let gap:Double
        let mode:Portrait.Mode
        private var list = [Portrait.Track]()
        private var active = [Int]()
        private var number = 0
        init(gap:Double,mode:Portrait.Mode) { self.gap = min(2,gap);self.mode = mode }
        mutating func add(_ candidates:[Portrait.Detection],at t:Double) throws {
            struct Match { let row:Int,input:Int,score:Double }
            number += candidates.count
            guard number <= 320000,candidates.count <= 64 else { throw StudioError("検出数が多すぎます。短い区間に分けてください。") }
            var costs = [Match]()
            let old = active.filter { i in list[i].detections.last.map { t-$0.seconds <= gap+1e-6 } ?? false }
            for i in old {
                let d = list[i].detections
                guard let last = d.last else { continue }
                var x = last.rect.x+last.rect.w*0.5,y = last.rect.y+last.rect.h*0.5
                if d.count > 1 {
                    let earlier = d[d.count-2]
                    let f = min(2,(t-last.seconds)/max(0.0001,last.seconds-earlier.seconds))
                    x += (x-earlier.rect.x-earlier.rect.w*0.5)*f*0.65
                    y += (y-earlier.rect.y-earlier.rect.h*0.5)*f*0.65
                }
                for (j,next) in candidates.enumerated() {
                    let a = next.rect,b = last.rect
                    let distance = hypot((x-a.x-a.w*0.5)/max(a.w,b.w),(y-a.y-a.h*0.5)/max(a.h,b.h))
                    let delta = abs(log(a.w/b.w))+abs(log(a.h/b.h))
                    if distance < 0.9 && delta < 0.91 {
                        costs.append(Match(row:i,input:j,score:distance+delta*0.37))
                    }
                }
            }
            active = old
            var used = Set<Int>(),match = Set<Int>()
            for c in costs.sorted(by:{ $0.score < $1.score }) where !used.contains(c.row) && !match.contains(c.input) {
                list[c.row].detections.append(candidates[c.input])
                used.insert(c.row);match.insert(c.input)
            }
            for (j,d) in candidates.enumerated() where !match.contains(j) {
                guard list.count < 512 else { throw StudioError("顔の追跡は 1 区間 512 件までです。映像を分割してください。") }
                var item = Portrait.Track("顔 \(list.count+1)",[d])
                item.mode = mode;item.maxGap = gap
                if mode == .light { item.margin = 0.06;item.edge = 0.48 }
                active.append(list.count);list.append(item)
            }
        }
        func finish() throws -> Portrait {
            var rig = Portrait();rig.tracks = list
            for i in list.indices {
                let points = list[i].detections
                guard points.count >= 3 else { continue }
                var out = points
                for j in 1..<(points.count-1) where points[j].correctable {
                    let a = points[j-1],b = points[j],c = points[j+1]
                    guard a.correctable && c.correctable,c.seconds-a.seconds < 0.24 else { continue }
                    func smooth(_ a:Portrait.Eye?,_ b:Portrait.Eye?,_ c:Portrait.Eye?) -> Portrait.Eye? {
                        guard let x = a,var y = b,let z = c else { return b }
                        y.u = 0.25*x.u+0.5*y.u+0.25*z.u
                        y.v = 0.25*x.v+0.5*y.v+0.25*z.v
                        return y
                    }
                    out[j].left = smooth(a.left,b.left,c.left)
                    out[j].right = smooth(a.right,b.right,c.right)
                }
                rig.tracks[i].detections = out
            }
            try rig.validate();return rig
        }
    }
}

