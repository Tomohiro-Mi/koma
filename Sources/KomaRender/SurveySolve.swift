import Foundation
import KomaCore
import simd

/// Calibrated sparse reconstruction of a static scene, or rotation-only
/// registration for a tripod shot. Coordinates are recentered on the fitted
/// cloud before conversion to the stage's -Z-forward, +Y-up convention.
public enum SurveySolve {
    typealias S = SurveyMath
    typealias Pose = S.Pose
    typealias V = S.V
    typealias XY = S.XY
    typealias M = S.M
    typealias Sample = S.Sample
    public struct Options:Sendable {
        public var angle = 48.0
        public var tolerance = 2.0
        public var pivot = false
        public var detailed = false
        public var autoLens = false
        public var first:Int?
        public var last:Int?
        public init() {}
    }
    public struct Report:Sendable {
        public var camera:StageFixture
        public var survey:CameraSurvey
        public var angle:Double
        public var origin:Int
        public var paired:Int
        public var parallax:Double?
        public var missing:[Int] { survey.errors.indices.filter { survey.errors[$0] == nil } }
        public var worst:Int { survey.errors.indices.max { (survey.errors[$0] ?? -1) < (survey.errors[$1] ?? -1) } ?? 0 }
    }
    private static let weak = StudioError("奥行きを求めるための視差が不足しています。背景の特徴点、垂直画角、基準の 2 コマを確認してください。回転だけの映像は「三脚」を選んでください。")
    private static let lost = StudioError("カメラを追える区間が短すぎます。シーンの切れ目で分割するか、同じ位置が見える短い範囲で試してください。")
    private struct Pair {
        var i,j:Int
        var score:Double
    }
    private static func shots(_ rows:[[Sample]],_ o:Options) throws -> [Pair] {
        if let i = o.first,let j = o.last {
            guard i>=0,i<j,j<rows.count else { throw StudioError("基準コマの順番と範囲を確認してください。") }
            return [Pair(i:i,j:j,score:1)]
        }
        let n = rows.count,nRows = min(n,25)
        var seen = Set<Int>(),out = [Pair]()
        for pick in 0..<nRows {
            let i = pick*(n-1)/max(1,nRows-1)
            for distance in [n-1,n*2/3,n/3,n/6,n/12,80,48,25,12,6,3,1] {
                let j = min(n-1,i+distance)
                guard j>i,seen.insert(i*n+j).inserted else { continue }
                let ties = S.pairs(rows[i],rows[j])
                if ties.count < 8 { continue }
                let shift = ties.map { simd_distance($0.x,$0.y) }.sorted()
                let length = sqrt(shift[shift.count/2])
                let score = Double(ties.count)*min(0.7,length)*pow(Double(j-i),0.18)
                out.append(Pair(i:i,j:j,score:score))
            }
        }
        return out.sorted { $0.score > $1.score }
    }


    private static func lens(_ raw:[[Sample]],pairs:[Pair],focal:Double,height:Double,tolerance:Double,
                             check:() throws -> Void) throws -> Double {
        var matrices = [M]()
        for p in pairs.prefix(12) {
            try check()
            let ties = S.pairs(raw[p.i],raw[p.j])
            if let (m,used) = S.robustEssential(ties,tolerance:tolerance,draws:180),used.count>max(15,ties.count/2) {
                matrices.append(m)
            }
        }
        func measure(_ angle:Double) -> Double {
            let k = height/(2*tan(angle*Double.pi/360)*focal)
            let d = M(diagonal:V(k,k,1))
            let residual = matrices.compactMap { a -> Double? in
                guard let sv = S.svd(d*a*d)?.s,sv.x>0 else { return nil }
                return 1-sv.y/sv.x
            }.sorted()
            return residual.isEmpty ? 1:residual[residual.count/2]
        }
        var samples = stride(from:12.0,through:125.0,by:1).map { ($0,measure($0)) }
        var best = samples.min(by:{ $0.1<$1.1 })!
        let contrast = min(measure(best.0-8),measure(best.0+8))-best.1
        guard best.0>12,best.0<125,best.1<0.05,contrast>0.0007 else {
            throw StudioError("画角を一意に推定できません。垂直画角を指定してください。")
        }
        samples = (-10...10).map { i in
            let a = best.0+Double(i)*0.1;return (a,measure(a))
        }
        best = samples.min(by:{ $0.1<$1.1 })!
        return best.0
    }
    public static func reconstruct(_ tracks:FeatureTracks,settings o:Options,
                                   check:() throws -> Void = { try Task.checkCancellation() },
                                   progress:(Double)->Void = { _ in }) throws -> Report {
        try tracks.validate()
        guard (5...150).contains(o.angle),(0.05...40).contains(o.tolerance) else {
            throw StudioError("垂直画角を 5〜150 度、許容誤差を 0.05〜40 px で指定してください。")
        }
        let w = Double(tracks.width),h = Double(tracks.height),mid = XY(w*0.5,h*0.5)
        var angle = o.angle
        var focal = h*0.5/tan(angle*Double.pi/360)
        func normalized(_ f:Double)->[[Sample]] {
            tracks.frames.map { r in r.map { Sample(id:$0.id,point:($0.position-mid)/f) } }
        }
        var rows = normalized(focal)
        let n = rows.count
        try check()
        if o.pivot {
            return try tripod(tracks,rows:rows,angle:angle,focal:focal,tolerance:o.tolerance/focal,check:check,progress:progress)
        }
        let pairs = try shots(rows,o)
        if pairs.isEmpty { throw weak }
        if o.autoLens {
            angle = try lens(rows,pairs:pairs,focal:focal,height:h,tolerance:o.tolerance/focal,check:check)
            focal = h*0.5/tan(angle*Double.pi/360)
            rows = normalized(focal)
        }
        let tolerance = o.tolerance/focal
        var best:S.Seed?,score = 0.0
        var root = 0,end = n-1
        for (i,p) in pairs.prefix(o.detailed ? 18:9).enumerated() {
            try check()
            let ties = S.pairs(rows[p.i],rows[p.j])
            guard let trial = S.seed(ties,tolerance:tolerance,draws:o.detailed ? 700:300) else { continue }
            let parallax = trial.angle*180/Double.pi
            guard parallax > 0.4 else { continue }
            let quality = Double(trial.points.count)*min(3,parallax)/(1+trial.error/tolerance)
            if quality>score {
                root = p.i;end = p.j;score = quality;best = trial
            }
            progress(min(0.10,0.01*Double(i+1)))
        }
        guard let best else { throw weak }
        progress(0.11)
        var world = best.points,poses = [Pose?](repeating:nil,count:n)
        poses[root] = Pose();poses[end] = best.pose
        var tracksByID = [Int:[S.View]]()
        for i in rows.indices { for s in rows[i] {
            tracksByID[s.id,default:[]].append(S.View(frame:i,point:s.point))
        } }
        var first = [Int:S.View](),last = [Int:S.View]()
        func seedPoints(_ i:Int) {
            guard let current = poses[i] else { return }
            for s in rows[i] where world[s.id] == nil {
                let now = S.View(frame:i,point:s.point)
                defer {
                    if i < (first[s.id]?.frame ?? n) { first[s.id] = now }
                    if i > (last[s.id]?.frame ?? -1) { last[s.id] = now }
                }
                let picks = [first[s.id],last[s.id]].compactMap { $0 }
                for obs in picks {
                    guard let other = poses[obs.frame],obs.frame != i,
                          let v = S.intersect(other,obs.point,current,s.point,minAngle:0.011),
                          let u = other.project(v),let w = current.project(v),
                          simd_distance(u,obs.point)<2.2*tolerance && simd_distance(w,s.point)<2.2*tolerance else { continue }
                    world[s.id] = v;break
                }
            }
        }
        seedPoints(root);seedPoints(end)
        var processed = 0
        func grow(_ indices:[Int],from start:Int,between:Bool) throws {
            var a = start,b:Int?
            for i in indices {
                try check()
                processed += 1
                defer { if processed%4 == 0 { progress(0.12+0.42*Double(processed)/Double(n)) } }
                guard let recent = poses[a] else { continue }
                let relative = Double(i-root)/Double(end-root)
                let blend = Pose().interpolated(best.pose,relative)
                var guess = recent
                if let b,let former = poses[b],abs(i-a)<=4*abs(a-b) {
                    guess = former.interpolated(recent,Double(i-b)/Double(a-b))
                } else if between { guess = blend }
                var pose = S.localize(guess,world:world,row:rows[i],tolerance:tolerance,iterations:14,wide:true)
                if pose == nil && between {
                    pose = S.localize(blend,world:world,row:rows[i],tolerance:tolerance,iterations:21,wide:true)
                }
                if let pose {
                    poses[i] = pose;seedPoints(i)
                    b = a;a = i
                }
            }
        }
        try grow(Array((root+1)..<end),from:root,between:true)
        if end>root+1 {
            try grow(Array((root+1)..<end).reversed().filter { poses[$0] == nil },from:end,between:true)
        }
        try grow(Array((end+1)..<n),from:end,between:false)
        try grow(Array((0..<root).reversed()),from:root,between:false)
        guard poses.compactMap({ $0 }).count >= max(2,n*3/5) else { throw lost }
        try S.refine(tracksByID,raw:rows,poses:&poses,world:&world,tolerance:tolerance,root:root,
                     iterations:o.detailed ? 14:5,check:check,progress:{ progress(0.54+0.41*$0) })
        try check()
        let report = try finish(tracks,poses:poses,points:world,rows:rows,focal:focal,tolerance:tolerance,angle:angle,
                                root:root,pair:end,parallax:best.angle*180/Double.pi)
        progress(1);return report
    }


    private static func tripod(_ tracks:FeatureTracks,rows:[[Sample]],angle:Double,focal:Double,tolerance:Double,
                               check:() throws -> Void,progress:(Double)->Void) throws -> Report {
        guard let anchor = rows.firstIndex(where:{ $0.count>=4 }) else { throw lost }
        var poses = [Pose?](repeating:nil,count:rows.count),world = [Int:V]()
        var prev = anchor
        for i in anchor..<rows.count {
            try check()
            let fit:Pose
            if i == anchor { fit = Pose() }
            else {
                let tie = S.pairs(rows[prev],rows[i])
                guard let delta = S.pivot(tie,tolerance:tolerance),let last = poses[prev] else { continue }
                let estimated = Pose(r:delta.r*last.r,t:.zero)
                fit = S.localize(estimated,world:world,row:rows[i],tolerance:tolerance,iterations:7,wide:false,pivot:true) ?? estimated
            }
            poses[i] = fit;prev = i
            for item in rows[i] where world[item.id] == nil {
                world[item.id] = fit.ray(item.point)*4.5
            }
            progress(0.96*Double(i+1)/Double(rows.count))
        }
        let result = try finish(tracks,poses:poses,points:world,rows:rows,focal:focal,tolerance:tolerance,angle:angle,
                                root:anchor,pair:prev,parallax:nil)
        progress(1);return result
    }
    private struct Accumulator {
        var total = 0.0,start = 0,last = 0,count = 0
        mutating func append(_ i:Int,_ e:Double) {
            if count == 0 { start = i }
            last = i;count += 1;total += e
        }
    }
    private static func finish(_ tracks:FeatureTracks,poses:[Pose?],points:[Int:V],rows:[[Sample]],focal:Double,
                               tolerance:Double,angle:Double,root:Int,pair:Int,parallax:Double?) throws -> Report {
        var stats = [Int:Accumulator](),errors = [Double?](repeating:nil,count:poses.count)
        var total = 0.0,count = 0
        let pivot = parallax == nil
        for i in rows.indices {
            guard let pose = poses[i] else { continue }
            var inliers = [(Int,Double)](),sum = 0.0
            for item in rows[i] {
                guard let point = points[item.id],let pix = pose.project(point) else { continue }
                let distance = simd_distance(pix,item.point)
                guard distance < 3*tolerance else { continue }
                let e = pow(distance*focal,2)
                inliers.append((item.id,e));sum += e
            }
            guard inliers.count >= (pivot ? 4:6) else { continue }
            for (id,e) in inliers { stats[id,default:Accumulator()].append(i,e) }
            errors[i] = sqrt(sum/Double(inliers.count))
            total += sum;count += inliers.count
        }
        guard errors.compactMap({ $0 }).count >= max(2,rows.count*3/5),count>0 else { throw lost }
        let depth = stats.compactMap { (id,stat) in stat.count>=2 ? points[id]?.z:nil }.filter { $0>0 }.sorted()
        guard !depth.isEmpty else { throw weak }
        let scale = pivot ? 1.0:4.5/max(0.0001,depth[depth.count/2])
        let convention = M(diagonal:V(1,-1,-1))
        func position(_ x:V) -> V { convention*(x*scale)+V(0,0,4.5) }
        var model = [CameraSurvey.Marker]()
        for id in stats.keys.sorted() {
            guard let pt = points[id],let s = stats[id],s.count>=2,simd_length(pt)*scale<10000 else { continue }
            model.append(.init(id:id,point:position(pt),first:s.start,last:s.last,samples:s.count,rms:sqrt(s.total/Double(s.count))))
        }
        guard model.count >= (pivot ? 4:6) else { throw weak }
        let data = CameraSurvey(tracks,points:model,errors:errors,pivot:pivot,count:count,rms:sqrt(total/Double(count)))
        var camera = StageFixture(.perspective,name:pivot ? "三脚のカメラ":"3D 追跡カメラ")
        camera.smooth = false;camera.survey = data
        for (i,p) in poses.enumerated() {
            guard let p,errors[i] != nil else { continue }
            let rot = simd_quatd(convention*p.r.transpose*convention)
            var f = StageFixture.Pose()
            f.set(SIMD3<Float>(position(p.center)),rotation:simd_quatf(vector:SIMD4<Float>(rot.vector)))
            f.seconds = Double(i)/Double(tracks.fps);f.angle = angle
            f.focus = max(0.05,simd_length(position(p.center)))
            if let last = camera.keys.last { f.unwrap(after:last) }
            camera.keys.append(f)
        }
        camera.pose = camera.keys[0]
        try data.validate()
        return Report(camera:camera,survey:data,angle:angle,origin:root,paired:pair,parallax:parallax)
    }
}

