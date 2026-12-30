import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct LevelTests {
    @Test func intersample() {
        var tp = TruePeakMeter(), whole = TruePeakMeter()
        var samples = [Float]()
        for i in 0..<9600 {
            let fade = min(1,Double(min(i,9599-i))/180)
            samples.append(0)
            samples.append(Float(fade*sin(0.25 * .pi + Double(i) * .pi / 2)))
        }
        for i in stride(from:0,to:samples.count,by:34) {
            samples[i..<min(samples.count,i+34)].withUnsafeBufferPointer { tp.add($0) }
        }
        samples.withUnsafeBufferPointer { whole.add($0) }
        let a = tp.finish() ?? -90, b = whole.finish() ?? -90
        print("Koma: intersample sample -3.0103 dBFS, TP",a,b)
        #expect(abs(a-b)<0.0001 && abs(a)<0.45)
        let target = LoudnessTarget(lufs:-14,ceiling:-2)
        #expect(abs(Double(target.gain(measured:-24,truePeak:0)) - pow(10,-0.1)) < 0.0001)
        #expect(abs(Double(target.gain(measured:-20,truePeak:-12)) - pow(10,0.3)) < 0.0001)
    }
    @Test func loudnessRange() throws {
        var meter = LoudnessMeter()
        let s:[Float] = (0..<4800).flatMap { i -> [Float] in
            let v = Float(0.1*sin(Double(i) * .pi / 24)); return [v,v]
        }
        let quieter = s.map { $0 / sqrt(10) }
        for buf in [s,quieter] {
            for _ in 0..<200 { buf.withUnsafeBufferPointer { meter.add($0) } }
        }
        let lra = try #require(meter.rangeLU), short = try #require(meter.maxShortTerm)
        print("Koma: LRA",lra,"max short",short,"integrated",meter.integrated)
        #expect(abs(lra-10) < 0.2 && abs(short+20) < 0.2)
    }
    @Test func touchAndHold() throws {
        var s = ChannelStrip()
        s.insert(.init(sample:0,decibels:-12,hold:true))
        s.insert(.init(sample:60000,pan:1))
        var pass = FaderPass(s)
        for sample in stride(from:10000,through:30000,by:100) { pass.add(.init(sample:sample,pan:-0.6)) }
        s.keys = pass.result()
        #expect(s.valid && s.keys.count < 9)
        #expect(s.reading(at:24000).pan == -0.6)
        #expect(s.reading(at:38000).decibels == -12)
        #expect(s.reading(at:60000).pan == 1)
    }
}

