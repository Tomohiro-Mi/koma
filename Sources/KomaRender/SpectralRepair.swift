import AVFoundation
import Accelerate
import Foundation
import KomaCore

/// Time/frequency bounds are in seconds of the retimed clip and hertz, independent of display zoom.
public struct SpectralRepair:Equatable,Sendable {
    public enum Mode:String,CaseIterable,Sendable {
        case reduce = "選択を弱める",keep = "選択を残す",noise = "雑音を学習",hum = "低いブーン音",harmonics = "倍音も弱める"
    }
    public enum Channel:String,CaseIterable,Sendable { case stereo = "左右",left = "左",right = "右" }
    public var mode:Mode = .reduce
    public var channel:Channel = .stereo
    public var start = 0.0
    public var end = 1.0
    public var low = 0.0
    public var high = 24000.0
    public var amount = 24.0
    public var humHz = 50.0
    public var feather = 0.013
    public var printStart = 0.0
    public var printEnd = 0.35
    public var floor = 2.0
    public init() {}

    public static func frequency(_ fraction:Double,upper:Double) -> Double {
        60*expm1(log1p(upper/60)*fraction.clamped(to:0...1))
    }
    public static func ordinate(_ hz:Double,upper:Double) -> Double {
        (log1p(max(hz,0)/60)/log1p(max(upper,1)/60)).clamped(to:0...1)
    }

    private static let sr = 48000.0
    private static let n = 4096
    private static let hop = n/4
    private static let half = n/2

    /// The vDSP real transform packs Nyquist in Im[0]. Give DC and Nyquist their own gain bins.
    private final class Window {
        let setup:FFTSetup
        var taper = [Float](repeating:0,count:n)
        var work = [Float](repeating:0,count:n)
        var real = [Float](repeating:0,count:half)
        var imag = [Float](repeating:0,count:half)
        var power = [Float](repeating:0,count:half+1)
        init() throws {
            guard let plan = vDSP_create_fftsetup(12,FFTRadix(kFFTRadix2)) else { throw StudioError("周波数を解析できません。") }
            setup=plan
            vDSP_hann_window(&taper,vDSP_Length(n),Int32(vDSP_HANN_DENORM))
        }
        deinit { vDSP_destroy_fftsetup(setup) }
        func read(_ data:UnsafePointer<Float>) {
            vDSP_vmul(data,1,taper,1,&work,1,vDSP_Length(n))
            real.withUnsafeMutableBufferPointer { a in
                imag.withUnsafeMutableBufferPointer { b in
                    var pair = DSPSplitComplex(realp:a.baseAddress!,imagp:b.baseAddress!)
                    work.withUnsafeBytes { raw in
                        vDSP_ctoz(raw.bindMemory(to:DSPComplex.self).baseAddress!,2,&pair,1,vDSP_Length(half))
                    }
                    vDSP_fft_zrip(setup,&pair,1,12,FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&pair,1,&power,1,vDSP_Length(half))
                    power[0] = a[0]*a[0];power[half] = b[0]*b[0]
                }
            }
        }
        func accumulate(_ gain:[Float],into out:UnsafeMutablePointer<Float>) {
            let top = imag[0]*gain[half]
            vDSP_vmul(real,1,gain,1,&real,1,vDSP_Length(half))
            vDSP_vmul(imag,1,gain,1,&imag,1,vDSP_Length(half))
            imag[0] = top
            real.withUnsafeMutableBufferPointer { a in
                imag.withUnsafeMutableBufferPointer { b in
                    var pair = DSPSplitComplex(realp:a.baseAddress!,imagp:b.baseAddress!)
                    vDSP_fft_zrip(setup,&pair,1,12,FFTDirection(FFT_INVERSE))
                    work.withUnsafeMutableBytes { raw in
                        vDSP_ztoc(&pair,1,raw.bindMemory(to:DSPComplex.self).baseAddress!,2,vDSP_Length(half))
                    }
                }
            }
            vDSP_vmul(work,1,taper,1,&work,1,vDSP_Length(n))
            // 4 overlapping Hann windows, squared sum = 1.5, fft_zrip roundtrip = 2N.
            var factor = 1/Float(3*n)
            vDSP_vsma(work,1,&factor,out,1,out,1,vDSP_Length(n))
        }
    }
    private final class Reader {
        let file:AVAudioFile
        var length:Int { Int(file.length) }
        var format:AVAudioFormat { file.processingFormat }
        let pcm:AVAudioPCMBuffer
        init(_ url:URL) throws {
            let src = try AVAudioFile(forReading:url)
            guard src.processingFormat.sampleRate == sr,src.processingFormat.channelCount == 2,
                  src.length>0,src.length<(1<<31),
                  let b = AVAudioPCMBuffer(pcmFormat:src.processingFormat,frameCapacity:AVAudioFrameCount(32*hop+2*n)),
                  b.floatChannelData != nil else { throw StudioError("48 kHz、ステレオの音が必要です。") }
            file=src;pcm=b
        }
        func read(_ i:Int,_ count:Int) throws -> UnsafePointer<UnsafeMutablePointer<Float>> {
            let offset = max(0,-i), amount = max(0,min(length,i+count)-max(0,i))
            precondition(count <= pcm.frameCapacity && amount+offset<=count)
            if amount>0 {
                file.framePosition = Int64(max(0,i))
                try file.read(into:pcm,frameCount:AVAudioFrameCount(amount))
                guard pcm.frameLength == amount else { throw StudioError("音声の一部を読み取れません。") }
            }
            pcm.frameLength = AVAudioFrameCount(count)
            let p = pcm.floatChannelData!
            for ch in 0..<2 {
                if offset>0 {
                    memmove(p[ch]+offset,p[ch],4*amount);memset(p[ch],0,4*offset)
                }
                if amount+offset<count { memset(p[ch]+amount+offset,0,4*(count-amount-offset)) }
            }
            return p
        }
    }
    public static func display(_ file:URL,from:Double,to:Double,upper:Double = 24000,channel:Channel = .stereo,
                               width:Int = 1160,height:Int = 384) async throws -> CGImage {
        try await MediaWork.perform { flag in
            guard (16...2048).contains(width),(32...1024).contains(height),(60...24000).contains(upper),
                  (0...86400).contains(from),to>from,to<=86400 else { throw StudioError("表示する時間と周波数を確認してください。") }
            let reader = try Reader(file),window = try Window()
            let first = min(reader.length-1,Int(from*sr)),last = min(reader.length,max(first+1,Int(to*sr)))
            let edges = (0...height).map { Int((frequency(Double($0)/Double(height),upper:upper)*Double(n)/sr).rounded()) }
            var rgba = [UInt8](repeating:255,count:width*height*4)
            var values = window.power
            for x in 0..<width {
                try flag.check()
                let pos = first+((last-first)*(2*x+1))/(2*width)
                let input = try reader.read(pos-half,n)
                window.read(input[channel == .right ? 1 : 0])
                vDSP_vsmul(window.power,1,[Float(1)],&values,1,vDSP_Length(half+1))
                if channel == .stereo {
                    window.read(input[1]);vDSP_vmax(window.power,1,values,1,&values,1,vDSP_Length(half+1))
                }
                for y in 0..<height {
                    let lo = min(edges[y],half),hi = max(lo+1,min(edges[y+1],half+1))
                    var energy:Float = 0
                    for k in lo..<hi { energy=max(energy,values[k]) }
                    let db = 10*log10(max(1e-13,Double(energy)/Double(half*half)))
                    let a = max(0,min(1,(db+91)/88))
                    let i = ((height-1-y)*width+x)*4
                    rgba[i] = UInt8((14+240*pow(a,1.35)).clamped(to:0...255))
                    rgba[i+1] = UInt8((19+28*a+208*pow(a,3)).clamped(to:0...255))
                    rgba[i+2] = UInt8((31+135*sin(a*Double.pi)+44*a).clamped(to:0...255))
                }
            }
            guard let provider = CGDataProvider(data:Data(rgba) as CFData),
                  let result = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                        provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { throw StudioError("音の分布を描画できません。") }
            return result
        }
    }

    private func learn(_ reader:Reader,_ window:Window,_ flag:MediaWork.Cancellation) throws -> [[Float]] {
        var profiles = [[Float]](repeating:[Float](repeating:0,count:Self.half+1),count:2)
        let first = Int(printStart*Self.sr),last = min(reader.length,Int(printEnd*Self.sr))
        guard last-first >= Self.n else { throw StudioError("雑音だけを 0.09 秒以上選び、「雑音を記憶」を押してください。") }
        let count = min(320,(last-first-Self.n)/Self.hop+1),bins = vDSP_Length(Self.half+1)
        for i in 0..<count {
            try flag.check()
            let data = try reader.read(first+(last-first-Self.n)*i/max(1,count-1),Self.n)
            for ch in 0..<2 {
                window.read(data[ch])
                var weight = Float(floor/Double(count))
                profiles[ch].withUnsafeMutableBufferPointer { ptr in
                    vDSP_vsma(window.power,1,&weight,ptr.baseAddress!,1,ptr.baseAddress!,1,bins)
                }
            }
        }
        return profiles
    }
    private func curve(_ attenuation:Float) -> [Float] {
        let hz = Self.sr/Double(Self.n)
        return (0...Self.half).map { i in
            let f = Double(i)*hz
            var mix = 0.0
            var a = low,b = high
            let count:Int
            switch mode {
            case .hum: a = humHz-10;b = humHz+10;count = 10
            case .harmonics: count = 16
            default: count = 1
            }
            for h in 1...count {
                let offset = (a+b)*0.5*Double(h-1)
                let distance = max(0,max(a+offset-f,f-b-offset))
                mix = max(mix,0.5+0.5*cos(.pi*min(1,distance/(2*hz))))
            }
            if mode == .keep { mix = 1-mix }
            return 1-Float(mix)*(1-attenuation)
        }
    }
    /// Preview ranges always use the same sample grid as the full render.
    public func apply(source:URL,destination:URL,preview:Range<Double>? = nil,difference:Bool = false,
                      progress:@escaping @Sendable(Double)->Void = { _ in }) async throws {
        guard (0...86400).contains(start),end>start,end<=86400,(0...24000).contains(low),low<high,high<=24000,
              (0...96).contains(amount),(40...80).contains(humHz),(0...1).contains(feather),
              (0...86400).contains(printStart),printEnd>=printStart,printEnd<=86400,(0.1...12).contains(floor),
              preview.map({ $0.lowerBound>=0 && $0.upperBound<=86400 && !$0.isEmpty }) ?? true else { throw StudioError("処理区間、周波数、強さを確認してください。") }
        let fm = FileManager.default
        guard destination.pathExtension.lowercased()=="wav",!fm.fileExists(atPath:destination.path) else { throw CocoaError(.fileWriteFileExists) }
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".koma-restore-\(UUID()).wav")
        defer { try? fm.removeItem(at:stage) }
        try await MediaWork.perform { flag in
            let reader = try Reader(source),window = try Window()
            let from = preview.map { Int(($0.lowerBound*Self.sr).rounded()) } ?? 0
            let to = min(reader.length,preview.map { Int(($0.upperBound*Self.sr).rounded()) } ?? reader.length)
            guard to>from,to-from<=(Int(UInt32.max)-4096)/8 else { throw StudioError("音声は 3 時間以内の範囲を選んでください。") }
            let result = try AVAudioFile(forWriting:stage,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:48000,
                  AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsBigEndianKey:false,AVNumberOfChannelsKey:2])
            defer { result.close() }
            let n = Self.n,hop = Self.hop,chunk = 32*hop
            guard let output = AVAudioPCMBuffer(pcmFormat:reader.format,frameCapacity:AVAudioFrameCount(chunk)),
                  let out = output.floatChannelData else { throw StudioError("音を修復するメモリを確保できません。") }
            let att = Float(pow(10,-amount/20))
            let profile = mode == .noise ? try learn(reader,window,flag) : nil
            let shape = curve(att)
            var gain = [Float](repeating:0,count:Self.half+1)
            let onset = max(0,Int((start*Self.sr).rounded())),release = min(reader.length,Int((end*Self.sr).rounded()))
            let soften = min(max(1,Int(feather*Self.sr)),max(1,(release-onset)/2))
            var previous = -1
            var overlap = [Float](repeating:0,count:chunk+2*n)
            for block in stride(from:from/hop*hop,to:to,by:chunk) {
                try flag.check()
                let size = min(chunk,to-block),skip = max(0,from-block)
                output.frameLength = AVAudioFrameCount(size-skip)
                let input = try reader.read(block-n,size+2*n)
                for ch in 0..<2 {
                    let original = input[ch]+n
                    let enabled = (ch == 0 ? channel != .right : channel != .left) && block+size>onset && block<release && amount>0
                    if !enabled {
                        if difference { memset(out[ch],0,(size-skip)*4) }
                        else { memcpy(out[ch],original+skip,(size-skip)*4) }
                        continue
                    }
                    try overlap.withUnsafeMutableBufferPointer { mix in
                        let acc = mix.baseAddress!
                        memset(acc,0,mix.count*MemoryLayout<Float>.stride)
                        for j in stride(from:hop,to:n+size,by:hop) {
                            try flag.check()
                            window.read(input[ch]+j)
                            if let profile {
                                for k in 0...Self.half {
                                    let ratio = min(1,profile[ch][k]/max(window.power[k],1e-19))
                                    gain[k] = 1-(1-shape[k])*(1-sqrt(1-ratio))
                                }
                                window.accumulate(gain,into:acc+j)
                            } else { window.accumulate(shape,into:acc+j) }
                        }
                        for i in skip..<size {
                            let idx = block+i
                            var blend:Float = idx>=onset && idx<release ? 1 : 0
                            if blend>0 && feather>0 {
                                let d = min(onset>0 ? idx-onset : soften,release<reader.length ? release-1-idx : soften)
                                if d<soften { blend = Float(0.5-0.5*cos(.pi*Double(d)/Double(soften))) }
                            }
                            let dry = original[i],delta = (dry-acc[n+i])*blend
                            let sample = difference ? delta : dry-delta
                            guard sample.isFinite else { throw StudioError("正しくない音声サンプルが含まれます。") }
                            out[ch][i-skip] = sample
                        }
                    }
                }
                try result.write(from:output)
                let step = (block+size-from)*200/(to-from)
                if step != previous { progress(Double(step)/200);previous=step }
            }
        }
        try Task.checkCancellation()
        try fm.moveItem(at:stage,to:destination)
    }
}

