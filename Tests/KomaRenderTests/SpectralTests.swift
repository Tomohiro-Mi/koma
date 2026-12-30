import AVFoundation
import Foundation
import Testing
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct SpectralTests {
    private static func fixture(_ dir:URL) throws -> URL {
        let url=dir.appendingPathComponent("2s.wav")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let f = try AVAudioFile(forWriting:url,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:48000,
                  AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsBigEndianKey:false,AVNumberOfChannelsKey:2])
        let count = 96053
        let b = try #require(AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:AVAudioFrameCount(count)))
        b.frameLength = AVAudioFrameCount(count)
        let p = try #require(b.floatChannelData)
        for i in 0..<count {
            let r = Double(i)*2*Double.pi/48000
            p[0][i] = Float(0.18*sin(6000*r)+0.1*sin(50*r)+(i<22000 ? 0 : 0.38*sin(750*r)))
            p[1][i] = -p[0][i]
        }
        try f.write(from:b);f.close()
        return url
    }
    private static func read(_ url:URL,_ ch:Int=0) throws -> [Float] {
        let f=try AVAudioFile(forReading:url)
        let b=try #require(AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:AVAudioFrameCount(f.length)))
        try f.read(into:b)
        let arr=try #require(b.floatChannelData?[ch])
        return Array(UnsafeBufferPointer(start:arr,count:Int(b.frameLength)))
    }
    private static func present(_ a:[Float],_ f:Double,_ start:Int=36000) -> Double {
        var x=0.0,y=0.0
        for i in start..<(start+24000) {
            let angle=Double(i)*f*2*Double.pi/48000
            x += Double(a[i])*cos(angle);y += Double(a[i])*sin(angle)
        }
        return hypot(x,y)/12000
    }
    @Test func bandMaskAndAudition() async throws {
        let dir = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let a = try Self.fixture(dir),b = dir.appendingPathComponent("fixed.wav"), d = dir.appendingPathComponent("residue.wav")
        let map = try await SpectralRepair.display(a,from:0,to:2.01,width:256,height:120)
        #expect(map.width == 256 && map.height == 120)
        for value in [0.0,120,1000,2000,8000,24000] {
            #expect(abs(SpectralRepair.frequency(SpectralRepair.ordinate(value,upper:24000),upper:24000)-value)<0.001)
        }
        var settings = SpectralRepair()
        settings.start=0.5;settings.end=1.5;settings.low=5900;settings.high=6100;settings.amount=48;settings.channel = .left
        try await settings.apply(source:a,destination:b)
        try await settings.apply(source:a,destination:d,preview:0.27..<1.81,difference:true)
        let x=try Self.read(a),y=try Self.read(b),delta=try Self.read(d)
        #expect(x.count==y.count && delta.count==73920)
        #expect(x.prefix(24000)==y.prefix(24000) && x.suffix(24053)==y.suffix(24053))
        #expect(try Self.read(a,1)==Self.read(b,1))
        let res = delta.indices.map { abs(y[$0+12960]+delta[$0]-x[$0+12960]) }.max()!
        print("Koma: spectral 6 kHz attenuation",20*log10(Self.present(y,6000)/0.18),"dB, protected 750 Hz",Self.present(y,750),"residual error",res)
        #expect(res<0.000001 && abs(Self.present(y,750)-0.38)<0.0001)
        #expect(Self.present(y,6000)<0.001)
        await #expect(throws:(any Error).self) { try await settings.apply(source:a,destination:b) }
    }
    @Test func printKeepAndHum() async throws {
        let dir = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let a = try Self.fixture(dir)
        var settings = SpectralRepair()
        settings.end = 2.01;settings.amount=40
        for mode in [SpectralRepair.Mode.noise,.keep,.hum,.harmonics] {
            settings.mode = mode
            let out = dir.appendingPathComponent("\(mode.rawValue).wav")
            (settings.low,settings.high) = switch mode {
            case .keep:(700,800)
            case .harmonics:(2950,3050)
            default:(0,24000)
            }
            try await settings.apply(source:a,destination:out)
            let y = try Self.read(out)
            print("Koma: spectral mode",mode.rawValue,Self.present(y,50),Self.present(y,750),Self.present(y,6000))
            #expect(abs(Self.present(y,750)-0.38)<0.0001)
            if mode != .harmonics { #expect(Self.present(y,50)<0.01) }
            if mode != .hum { #expect(Self.present(y,6000)<0.003) }
        }
        settings.mode = .noise;settings.printEnd = 0.01
        let bad = dir.appendingPathComponent("bad.wav")
        await #expect(throws:(any Error).self) { try await settings.apply(source:a,destination:bad) }
        #expect(!FileManager.default.fileExists(atPath:bad.path))
    }
}
