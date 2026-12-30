import Foundation
import KomaCore
import CoreImage

public enum SurveyScanner {
    public struct Options:Sendable {
        public var detail = false
        public var below = false
        public var excluding:UnitRect?
        public var range:Range<Int>?
        public init() {}
    }
    /// Scan the isolated source, or the rows underneath a 3D overlay.
    /// Coordinates returned to the solver are always original output pixels.
    public static func capture(_ project:Project,clip:UUID,settings:Options,
                               progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> FeatureTracks {
        guard let loc = project.locate(clip),let c = project.clip(clip),project.tracks[loc.track].kind == .video else {
            throw StudioError("追跡する映像か、背景の上に置いた 3D シーンを選択してください。")
        }
        let r = (settings.range ?? c.range).clamped(to:c.range)
        guard (2...12000).contains(r.count) else { throw StudioError("解析範囲は 2〜12,000 フレームにしてください。") }
        var p = project
        for k in p.tracks.indices {
            p.tracks[k].isMuted = true
            if settings.below && k>=loc.track { p.tracks[k].isHidden = true }
        }
        let pixels = settings.detail ? 1280.0:720.0
        var s = ExportSettings();s.range = r
        let original = project.settings.size
        let scale = min(1,pixels/max(original.width,original.height))
        s.shortSide = max(2,Int((scale*min(original.width,original.height)).rounded()))
        var prepared = try await FrameStream.prepare(p,s)
        if !settings.below { prepared.isolate = clip }
        let stream = prepared
        guard min(stream.size.width,stream.size.height)>=48 else { throw StudioError("カメラ追跡には縦横とも 48 px 以上が必要です。") }
        return try await MediaWork.perform { flag in
            let w = Int(stream.size.width),h = Int(stream.size.height)
            let count = settings.detail ? 160:104
            let tracker = MotionTracker.Features(width:w,height:h,limit:min(count,1_500_000/r.count))
            let sx = original.width/Double(w),sy = original.height/Double(h)
            var result = [[FeatureTracks.Dot]]()
            result.reserveCapacity(r.count)
            try stream.scan(flag,progress:progress) { image,_ in
                let luminance = PlateMotion(image,size:stream.size,limit:max(w,h))
                let gray = luminance.y.map { UInt8(clamping:$0) }
                let dots = tracker.advance(gray,excluding:settings.excluding,detail:settings.detail)
                result.append(dots.map { .init($0.id,$0.x*sx,$0.y*sy) })
            }
            let out = FeatureTracks(result,width:Int(original.width),height:Int(original.height),fps:project.fps)
            try out.validate()
            guard result.contains(where:{ $0.count >= 4 }) else {
                throw StudioError("追跡できる角や模様が見つかりませんでした。映像または選択範囲を確認してください。")
            }
            return out
        }
    }
    public static func solve(_ tracks:FeatureTracks,settings:SurveySolve.Options,
                             progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> SurveySolve.Report {
        try await MediaWork.perform { flag in
            try SurveySolve.reconstruct(tracks,settings:settings,check:{ try flag.check() },progress:progress)
        }
    }
}

