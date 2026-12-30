import Accelerate
import Foundation
import KomaCore

/// ITU-R BS.1770-5 Annex 2、48 kHz ステレオ用の 4 相 FIR。
/// 端数のある短いバッファでも、相をまたぐ 11 標本を次回に持ち越す。
public struct TruePeakMeter {
    private static let filters:[[Float]] = {
        let taps:[Float] = [
            14,-239,-155,-68, 90,240,271,122, -161,-424,-477,-218, 272,730,832,390,
            -487,-1364,-1641,-838, 1125,3810,6388,7964, 7964,6388,3810,1125,
            -838,-1641,-1364,-487, 390,832,730,272, -218,-477,-424,-161,
            122,271,240,90, -68,-155,-239,14
        ]
        return (0..<4).map { phase in (0..<12).map { taps[$0*4+phase]/8192 } }
    }()
    private static let capacity = 4096
    private var input = [Float](repeating:0,count:capacity+16)
    private var output = [Float](repeating:0,count:capacity)
    private var delay = [Float](repeating:0,count:22)
    public private(set) var peak:Float = 0
    public init() {}
    public mutating func add(_ samples:UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress else { return }
        var i = 0
        while i+1 < samples.count {
            let n = min((samples.count-i)/2,Self.capacity)
            for c in 0..<2 {
                for j in 0..<11 { input[j] = delay[c*11+j] }
                for j in 0..<n { input[11+j] = base[i+2*j+c] }
                for j in 0..<11 { delay[c*11+j] = input[n+j] }
                var high: Float = 0
                vDSP_maxmgv(base+i+c,2,&high,vDSP_Length(n))
                peak = max(peak,high)
                for filter in Self.filters {
                    vDSP_conv(input,1,filter,1,&output,1,vDSP_Length(n),12)
                    vDSP_maxmgv(output,1,&high,vDSP_Length(n))
                    peak = max(peak,high)
                }
            }
            i += 2*n
        }
    }
    public mutating func finish() -> Double? {
        [Float](repeating:0,count:22).withUnsafeBufferPointer { add($0) }
        return peak > 0 ? 20*log10(Double(peak)) : nil
    }
}

public struct LoudnessTarget: Equatable, Codable, Sendable {
    public var lufs: Double
    public var ceiling: Double
    public init(lufs: Double = -14,ceiling:Double = -1) { self.lufs = lufs; self.ceiling = ceiling }
    public func gain(measured:Double,truePeak:Double?) -> Float {
        let delta = measured < -60 ? 0 : (lufs.clamped(to:-36 ... -8) - measured).clamped(to:-36...24)
        let safe = min(delta,ceiling.clamped(to:-12...0) - (truePeak ?? -90))
        return Float(pow(10,safe/20))
    }
}

