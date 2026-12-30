import Foundation
import CoreGraphics
import simd
import KomaCore

/// Follow transverse intensity maxima in both scan directions. Retain long,
/// smooth chains as *suggestions*. An ordinary curve is indistinguishable from
/// a distorted straight line without scene knowledge, so the user can remove
/// proposals before running the fit.
public enum LensEdges {
    private struct Peak {
        var axis:Int
        var y,strength:Double
        var positive:Bool
    }
    private struct Run {
        var points:[Peak]
        var last:Peak { points[points.count-1] }
        var slope = 0.0
        mutating func add(_ p:Peak) {
            let back = points[max(0,points.count-9)]
            let v = (p.y-back.y)/Double(p.axis-back.axis)
            slope = points.count<8 ? v:(0.65*slope+0.35*v)
            points.append(p)
        }
    }
    private struct Choice {
        let guide:LensProfile.Guide
        let score:Double
        let vertical:Bool
    }
    public static func detect(_ image:CGImage) throws -> [LensProfile.Guide] {
        let k = min(1,1240/Double(max(image.width,image.height)))
        let width = Int((Double(image.width)*k).rounded()),height = Int((Double(image.height)*k).rounded())
        guard min(width,height)>=64 else { throw StudioError("自動抽出には縦横 64 ピクセル以上の画像が必要です。") }
        var px = [UInt8](repeating:0,count:width*height)
        try px.withUnsafeMutableBytes { buf in
            guard let c = CGContext(data:buf.baseAddress,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
                                    space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else { throw StudioError("明暗の解析用画像を作れません。") }
            c.interpolationQuality = .high
            c.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        }
        var candidates = [Choice]()
        for vertical in [false,true] {
            let major = vertical ? height:width,minor = vertical ? width:height
            let span = max(50,major/4),limit = max(1,minor/12)
            let inc = vertical ? 1:width,step = vertical ? width:1
            func finish(_ run:Run) {
                let chain = run.points
                guard let first = chain.first,let last = chain.last,chain.count>span*2/3,last.axis-first.axis>=span else { return }
                let dx = Double(last.axis-first.axis),dy = last.y-first.y
                if abs(dy/dx)>1.21 { return }
                let hop = max(1,chain.count/25)
                var positions = [SIMD2<Double>](),contrast = 0.0,maxError = 0.0
                for i in stride(from:0,to:chain.count,by:hop) {
                    let lo = max(0,i-2),hi = min(chain.count-1,i+2)
                    var v = SIMD2<Double>.zero
                    for m in lo...hi { v += SIMD2(Double(chain[m].axis)+0.5,chain[m].y+0.5) }
                    v /= Double(hi-lo+1)
                    let x = v.x/Double(major),y = v.y/Double(minor)
                    positions.append(vertical ? SIMD2(y,x):SIMD2(x,y))
                    contrast += chain[i].strength
                    maxError = max(maxError,abs(v.y-first.y-dy*(v.x-Double(first.axis)-0.5)/dx))
                }
                guard positions.count>8,maxError<dx*0.1 else { return }
                var turn = 0.0
                for i in 1..<(positions.count-1) {
                    let a = positions[i]-positions[i-1],b = positions[i+1]-positions[i]
                    let v = vertical ? b.x/max(1e-7,b.y)-a.x/max(1e-7,a.y):b.y/max(1e-7,b.x)-a.y/max(1e-7,a.x)
                    turn = max(turn,abs(v)*Double(minor)/Double(major))
                }
                if turn>0.30 { return }
                let leverage = abs((first.y+last.y)*0.5/Double(minor)-0.5)
                let strength = min(1,contrast/Double(positions.count)/260)
                let score = dx/Double(major)*(0.2+strength)*(0.15+leverage)/(0.2+turn)
                candidates.append(Choice(guide:.init(positions),score:score,vertical:vertical))
            }
            var runs = [Run](),gradient = [Double](repeating:0,count:minor)
            for x in 2..<(major-2) {
                if x%30==0 { try Task.checkCancellation() }
                func level(_ r:Int)->Int { Int(px[r-step])+2*Int(px[r])+Int(px[r+step]) }
                for y in 1..<(minor-1) {
                    let i = x*step+y*inc
                    gradient[y] = Double(level(i+inc)-level(i-inc))
                }
                var peaks = [Peak]()
                for y in 2..<(minor-2) {
                    let a = abs(gradient[y-1]),b = abs(gradient[y]),c = abs(gradient[y+1])
                    if b>=90 && b>=a && b>c {
                        let sub = 0.5*(c-a)/max(0.001,2*b-a-c)
                        peaks.append(Peak(axis:x,y:Double(y)+sub,strength:b,positive:gradient[y]>0))
                    }
                }
                var taken = [Bool](repeating:false,count:peaks.count)
                var next = [Run]()
                for var chain in runs {
                    let last = chain.last,age = x-last.axis
                    let expected = last.y+Double(age)*chain.slope
                    var left = 0,right = peaks.count
                    while left<right {
                        let mid = left+(right-left)/2
                        if peaks[mid].y<expected-4 { left = mid+1 } else { right = mid }
                    }
                    var best:Int?,distance = 1.6+Double(age)*0.25
                    while left<peaks.count && peaks[left].y<expected+4 {
                        let q = peaks[left],d = abs(q.y-expected)
                        if !taken[left] && q.positive == last.positive && d<distance {
                            distance = d;best = left
                        }
                        left += 1
                    }
                    if let best { chain.add(peaks[best]);taken[best] = true;next.append(chain) }
                    else if age<min(8,max(2,chain.points.count/4)) { next.append(chain) }
                    else { finish(chain) }
                }
                for i in peaks.indices where !taken[i] && next.count<limit*3 { next.append(Run(points:[peaks[i]])) }
                runs = next
            }
            for chain in runs { finish(chain) }
        }
        var chosen = [Choice]()
        for k in candidates.sorted(by:{ $0.score>$1.score }) {
            let p = k.guide.points[k.guide.points.count/2]
            let duplicates = chosen.contains { q in
                guard q.vertical == k.vertical else { return false }
                return q.guide.points.contains { simd_distance_squared($0,p)<0.0009 }
            }
            if !duplicates { chosen.append(k) }
            if chosen.count>=14 { break }
        }
        return chosen.map(\.guide)
    }
}

