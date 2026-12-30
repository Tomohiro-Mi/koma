import AVFoundation
import Foundation
import KomaCore

/// Convert the same stereo mix heard at export into an editable control, in
/// design time. The filter state and frame windows survive reader block edges.
public struct AmplitudeCurve:Equatable,Sendable {
    public enum Channel:String,CaseIterable,Sendable { case both = "左右",left = "左",right = "右" }
    public enum Band:String,CaseIterable,Sendable {
        case full = "全域",bass = "低音",mid = "中音",high = "高音",custom = "指定"
    }
    public enum Detector:String,CaseIterable,Sendable { case rms = "実効値",peak = "ピーク" }
    public enum Scale:String,CaseIterable,Sendable {
        case normalize = "最大を 1 に",linear = "振幅",db = "デシベル"
    }
    public var channel = Channel.both
    public var band = Band.full
    public var detector = Detector.rms
    public var scale = Scale.normalize
    public var floorDB = -60.0
    public var low = 100.0
    public var high = 2000.0
    public var attack = 0.0
    public var release = 0.08
    public var every = 1
    public init() {}
    public var limits:ClosedRange<Double> {
        switch band {
        case .full:return 0...24000
        case .bass:return 0...180
        case .mid:return 180...3500
        case .high:return 3500...24000
        case .custom:return min(low,high)...max(low,high)
        }
    }
    public func extract(_ project:Project,target:Clip,role:AudioRole? = nil,sound:UUID? = nil,
                        progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> ScalarCurve {
        let p = project.renderTimeline
        guard (0...5).contains(attack),(0...20).contains(release),(-120 ... -1).contains(floorDB),
              (1...1000).contains(every),band != .custom || (low >= 0 && low+1 < high && high <= 24000) else {
            throw StudioError("周波数の下限と上限、音に追従する時間を確認してください。")
        }
        let span = target.range.clamped(to:0..<p.duration)
        let time = try await AudioDelivery.prepare(p,span)
        return try await MediaWork.perform { flag in
            var detector = Follower(self,rate:p.fps,length:span.count)
            try AudioDelivery.stream(CompositionBuilder.build(p,stem:role,onlySound:sound),
                                     range:time,flag:flag,progress:progress) { block in detector.push(block) }
            let curve = detector.finish(start:target.designTime(Double(span.lowerBound-target.start),fps:p.fps))
            guard curve.keys.contains(where:{ $0.value > 0 }) else {
                throw StudioError("この範囲や音域には音がありません。抽出元、下限、ミュートを確認してください。")
            }
            return curve
        }
    }
}

private struct FilterPair {
    var lo:Biquad
    var hi:Biquad
    init(_ band:ClosedRange<Double>) {
        let bypass = Biquad(1,0,0,0,0)
        lo = band.lowerBound < 1 ? bypass:.highPass(band.lowerBound)
        hi = band.upperBound > 23999 ? bypass:.lowPass(band.upperBound)
    }
    mutating func apply(_ x:Float) -> Double { hi.run(lo.run(Double(x.isFinite ? x:0))) }
}
extension Biquad {
    static func lowPass(_ f:Double,_ q:Double = 0.707) -> Self {
        let w = 2*Double.pi*f/48000,n = 1+sin(w)/(2*q),c = cos(w)
        return Self((1-c)/(2*n),(1-c)/n,(1-c)/(2*n),-2*c/n,(2-n)/n)
    }
}

extension AmplitudeCurve {
    struct Follower {
        let settings:AmplitudeCurve
        let rate:FrameRate
        let count:Int
        let step:Int
        private var sample = 0,frame = 0,window = 0
        private var gate:Double,up:Double,down:Double
        private var l:FilterPair,r:FilterPair
        private var energy = 0.0,peak = 0.0,level = 0.0
        private var values = [Double]()
        init(_ p:AmplitudeCurve,rate:FrameRate,length:Int) {
            settings = p;self.rate = max(1,rate);count = length
            step = max(p.every,(length+119999)/120000,1)
            gate = pow(10,p.floorDB/20)
            func weight(_ seconds:Double)->Double { seconds <= 0 ? 0:exp(-1/(seconds*Double(rate))) }
            up = weight(p.attack);down = weight(p.release)
            l = FilterPair(p.limits);r = FilterPair(p.limits)
        }
        mutating func push(_ block:UnsafeBufferPointer<Float>) {
            var i = 0
            while i+1 < block.count && frame < count {
                let a = l.apply(block[i]),b = r.apply(block[i+1])
                switch settings.channel {
                case .both:energy += (a*a+b*b)*0.5;peak = max(peak,abs(a),abs(b))
                case .left:energy += a*a;peak = max(peak,abs(a))
                case .right:energy += b*b;peak = max(peak,abs(b))
                }
                i += 2;sample += 1;window += 1
                if sample >= ((frame+1)*48000+rate/2)/rate { seal() }
            }
        }
        private mutating func seal() {
            var value = settings.detector == .rms ? sqrt(energy/Double(max(1,window))):peak
            if value < gate { value = 0 }
            let weight = value > level ? up:down
            level += (value-level)*(1-weight)
            if frame % step == 0 { values.append(level) }
            else { values[values.count-1] = max(values[values.count-1],level) }
            frame += 1;window = 0;energy = 0;peak = 0
        }
        mutating func finish(start:Double) -> ScalarCurve {
            while frame < count { seal() }
            let ceiling = max(1e-10,values.max() ?? 0)
            let times = Double(step)/Double(rate)
            let keys = values.enumerated().map { i,v -> ScalarCurve.Point in
                let result:Double
                switch settings.scale {
                case .linear:result = v
                case .normalize:result = v/ceiling
                case .db:result = (20*log10(max(gate,v))-settings.floorDB)/(-settings.floorDB)
                }
                return .init(start+Double(i)*times,result.clamped(to:0...1))
            }
            return ScalarCurve(0,keys:keys)
        }
    }
}

