import AVFoundation
import CoreImage
import KomaCore
import simd

extension PlateMotion {
    private var scale:SIMD2<Double> { SIMD2(Double(width),Double(height)) }
    /// Shi-Tomasi-like corner selection with a spatial grid to avoid clustering
    /// all correspondences along a single edge. Bitmap coordinates are top-down.
    func corners(in outline:Contour) -> [SIMD2<Double>] {
        let b = outline.bounds, w = Double(width),h = Double(height)
        let path = outline.path(size:CGSize(width:w,height:h))
        let boxW = b.w*w/9, boxH = b.h*h/7
        let step = max(1,Int(min(boxW,boxH)/9))
        var points = [SIMD2<Double>]()
        for j in 0..<7 { for i in 0..<9 {
            let ox = b.x*w+Double(i)*boxW,oy = b.y*h+Double(j)*boxH
            var best = 900.0,bx = -1,by = -1
            for v in stride(from:max(6,Int(oy)),to:min(height-6,Int(oy+boxH)),by:step) {
                for u in stride(from:max(6,Int(ox)),to:min(width-6,Int(ox+boxW)),by:step) {
                    var a = 0,d = 0,c = 0
                    for yy in -1...1 { for xx in -1...1 {
                        let k = (v+yy)*width+u+xx
                        let dx = Int(y[k+1])-Int(y[k-1]),dy = Int(y[k+width])-Int(y[k-width])
                        a += dx*dx;d += dy*dy;c += dx*dy
                    } }
                    let score = Double(a*d-c*c)/Double(max(1,a+d))
                    if score > best && path.contains(CGPoint(x:u,y:v)) { best = score;bx = u;by = v }
                }
            }
            if bx >= 0 {
                let candidate = SIMD2(Double(bx)+0.5,Double(by)+0.5)
                if !points.contains(where:{simd_length($0*scale-candidate) < 7}) { points.append(candidate/scale) }
            }
        } }
        return points
    }
    func matches(to other:PlateMotion,points:[SIMD2<Double>],prediction:simd_double3x3) -> [PlanarSolve.Pair] {
        guard width == other.width,height == other.height else { return [] }
        var pairs = [PlanarSolve.Pair]()
        for point in points {
            let px = point*scale
            guard let predicted = PlanarSolve.project(prediction,point) else { continue }
            let expected = predicted*scale, ox = Int(px.x),oy = Int(px.y)
            guard ox >= 5 && ox+5 < width && oy >= 5 && oy+5 < height else { continue }
            func error(_ u:Int,_ v:Int) -> Double {
                if u < 5 || u+5 >= width || v < 5 || v+5 >= height { return 1e9 }
                var bias = 0,energy = 0
                for j in -2...2 {
                    let a = (oy+j*2)*width+ox,z = (v+j*2)*width+u
                    for i in -2...2 {
                        let e = Int(y[a+i*2])-Int(other.y[z+i*2])
                        energy += e*e;bias += e
                    }
                }
                let mean = Double(bias)/25
                let dx = expected.x-(Double(u)+0.5),dy = expected.y-(Double(v)+0.5)
                return Double(energy)/25-0.89*mean*mean+0.08*(dx*dx+dy*dy)
            }
            var bx = Int(expected.x),by = Int(expected.y),score = error(bx,by)
            for step in [2,1] {
                let x = bx, v = by,n = step == 2 ? 7 : 2
                for j in -n...n { for i in -n...n where i != 0 || j != 0 {
                    let q = x+i*step,r = v+j*step
                    let value = error(q,r)
                    if value < score { bx = q;by = r;score = value }
                } }
            }
            if score >= 1450 { continue }
            func sub(_ lo:Double,_ hi:Double) -> Double {
                let v = lo+hi-2*score
                return score > 7 && v > 1 && max(hi,lo) < 1e8 ? ((lo-hi)*0.5/v).clamped(to:-0.5...0.5) : 0
            }
            let target = SIMD2(Double(bx)+0.5+sub(error(bx-1,by),error(bx+1,by)),
                               Double(by)+0.5+sub(error(bx,by-1),error(bx,by+1)))
            pairs.append(.init(a:point,b:target/scale))
        }
        return pairs
    }
}

public enum PlanarTracker {
    public struct Result:Sendable {
        public let warp:AnimatedContour
        public let weak:[Int]
        public let count:Int
        public let residual:Double
    }
    /// Track the picture underneath an insert, so its own artwork can never
    /// obscure the features being measured. The resulting four-corner keys are
    /// ordinary editable Koma data, independent of a particular machine.
    public static func pin(_ project:Project,insert:UUID,outline:AnimatedContour,from:Int,through:Int,
                           progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> Result {
        guard let loc = project.locate(insert),let c = project.clip(insert),c.range.contains(from),c.range.contains(through),
              from != through,abs(through-from) <= 98000,project.tracks[loc.track].kind == .video,loc.track > 0 else {
            throw StudioError("はめ込む映像を背景より上のトラックに置き、追跡する範囲を指定してください。")
        }
        let start = c.designTime(Double(from-c.start),fps:project.fps)
        let path = outline.value(at:start), b = path.bounds
        guard path.points.count == 4, b.w > 0.04,b.h > 0.04 else { throw StudioError("対象の面を囲むように四隅を広げてください。") }
        var p = project
        for i in p.tracks.indices {
            p.tracks[i].isMuted = true
            if i >= loc.track { p.tracks[i].isHidden = true }
        }
        var settings = ExportSettings()
        settings.range = min(from,through)..<(max(from,through)+1)
        let scale = min(1,640/max(p.settings.size.width,p.settings.size.height))
        settings.shortSide = max(2,Int((min(p.settings.size.width,p.settings.size.height)*scale).rounded()))
        let stream = try await FrameStream.prepare(p,settings)
        return try await MediaWork.perform { flag in
            let n = abs(through-from)+1
            let size = SIMD2(Double(stream.size.width),Double(stream.size.height))
            var observations = [(Double,Contour)](),weak = [Int]()
            var last:PlateMotion?, first:PlateMotion?, startFeatures = [SIMD2<Double>]()
            var lastFrame = path
            var prediction = matrix_identity_double3x3, accumulated = prediction
            var stalled = 0, fitted = 0, totalError = 0.0
            try stream.ordered(flag,reverse:through < from) { buf,i in
                let t = c.designTime(Double(i-c.start),fps:project.fps)
                let current = PlateMotion(CIImage(cvPixelBuffer:buf,options:[.colorSpace:ColorSpaces.srgb]),size:stream.size,limit:680)
                if let previous = last {
                    let points = previous.corners(in:lastFrame)
                    let pairs = previous.matches(to:current,points:points,prediction:prediction)
                    var next:Contour?
                    if let measured = PlanarSolve.solve(pairs,size:size) {
                        var matrix = measured.transform*accumulated
                        // Anchor back to the first frame whenever the original
                        // descriptors still agree, to bound drift on slow pans.
                        if let first,observations.count%6 == 0 || i == through {
                            let original = first.matches(to:current,points:startFeatures,prediction:matrix)
                            if let anchor = PlanarSolve.solve(original,size:size),anchor.inliers >= max(8,startFeatures.count/3) {
                                matrix = anchor.transform
                            }
                        }
                        var shape = path
                        shape.points = path.points.compactMap { pt in
                            guard let v = PlanarSolve.project(matrix,SIMD2(pt.x,pt.y)) else { return nil }
                            return CurveKnot(v.x,v.y)
                        }
                        let ratio = shape.bounds.w*shape.bounds.h/(lastFrame.bounds.w*lastFrame.bounds.h)
                        let maxDelta = zip(shape.points,lastFrame.points).map { hypot($0.x-$1.x,$0.y-$1.y) }.max() ?? 10
                        if shape.points.count == 4,ratio >= 0.45,ratio <= 2.2,maxDelta < 0.24 {
                            next = shape; prediction = measured.transform; accumulated = matrix
                            fitted += 1; totalError += measured.error
                            if measured.inliers < 10 || measured.error > 1.2 { weak.append(i) }
                        }
                    }
                    if let next { last = current;lastFrame = next;stalled = 0 }
                    else { weak.append(i);stalled += 1;prediction = matrix_identity_double3x3 }
                    if stalled >= 5 { throw StudioError("\(Timecode.smpte(i,fps:project.fps)) 付近で面を見失いました。範囲を短くするか、模様の多い面でやり直してください。") }
                } else {
                    startFeatures = current.corners(in:path)
                    guard startFeatures.count >= 6 else { throw StudioError("追跡に必要な模様が不足しています。背景を表示し、文字や模様を囲んでください。") }
                    first = current;last = current
                }
                observations.append((t,lastFrame))
                if observations.count%3 == 0 { progress(Double(observations.count)/Double(n)) }
            }
            guard fitted > 0,let end = observations.last?.0 else { throw StudioError("追跡に十分なコマがありません。") }
            let times = min(start,end)...max(start,end)
            var warp = outline;warp.track = nil
            warp.keys.removeAll { times.contains($0.seconds) }
            warp.keys.append(contentsOf:observations.map { ContourKey(seconds:$0.0,contour:$0.1) })
            warp.keys.sort { $0.seconds < $1.seconds }
            guard warp.keys.count <= 100000 else { throw StudioError("四隅のキーが 10 万件を超えました。区間を分けてください。") }
            progress(1)
            return Result(warp:warp,weak:weak.sorted(),count:observations.count,residual:totalError/Double(fitted))
        }
    }
}

