import AVFoundation
import Foundation
import KomaCore

/// 5.1 の音を、映写の速さに合わせて 48 kHz のちょうどの長さにそろえる。
enum SoundConform {
    /// rate は「この速さで録られたものとして読む」標本化周波数。23.976 の作品を 24 コマで映すなら 48048。
    static func write(_ source:URL?,rate:Double,frames total:Int,channels:Int = 6,to url:URL,flag:MediaWork.Cancellation) throws {
        let names = channels == 6 ? ["L","R","C","LFE","Ls","Rs"] : (1...channels).map { "Ch\($0)" }
        let header = try WaveHeader.make(names:names,mask:channels == 6 ? 0x3f : 0,bits:24,frames:total,origin:0,description:"Koma")
        try header.write(to:url,options:.withoutOverwriting)
        let out = try FileHandle(forWritingTo:url)
        defer { try? out.close() }
        _ = try out.seekToEnd()
        var written = 0
        if let source {
            let file = try AVAudioFile(forReading:source,commonFormat:.pcmFormatFloat32,interleaved:true)
            let layout = file.processingFormat.channelLayout
            guard Int(file.processingFormat.channelCount) == channels else { throw StudioError("音声のチャンネル数が一致しません。") }
            let make:(Double) -> AVAudioFormat? = { hz in
                if let layout { return AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:hz,interleaved:true,channelLayout:layout) }
                return AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:hz,channels:AVAudioChannelCount(channels),interleaved:true)
            }
            guard let from = make(rate),let to = make(48000),let converter = AVAudioConverter(from:from,to:to) else { throw StudioError("音声の速さを変換できません。") }
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
            converter.primeMethod = .normal
            guard let result = AVAudioPCMBuffer(pcmFormat:to,frameCapacity:16384) else { throw StudioError("音声のメモリを確保できません。") }
            var failure:Error?,ended = false
            while written < total {
                try flag.check()
                result.frameLength = 0
                var issue:NSError?
                let status = converter.convert(to:result,error:&issue) { wanted,state in
                    if ended { state.pointee = .endOfStream;return nil }
                    let n = min(wanted,16384)
                    guard let block = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:n) else { state.pointee = .noDataNow;return nil }
                    do { if file.framePosition < file.length { try file.read(into:block,frameCount:n) } } catch { failure = error }
                    guard failure == nil,block.frameLength > 0,
                          let relabeled = AVAudioPCMBuffer(pcmFormat:from,frameCapacity:block.frameLength) else { ended = true;state.pointee = .endOfStream;return nil }
                    relabeled.frameLength = block.frameLength
                    memcpy(relabeled.floatChannelData![0],block.floatChannelData![0],Int(block.frameLength)*channels*4)
                    state.pointee = .haveData
                    return relabeled
                }
                if let failure { throw failure }
                if status == .error { throw issue ?? StudioError("音声の速さを変換できません。") }
                let n = min(Int(result.frameLength),total-written)
                if n > 0 { try out.write(contentsOf:pack(result.floatChannelData![0],n*channels));written += n }
                if status == .endOfStream || result.frameLength == 0 { break }
            }
        }
        let silence = Data(count:48000*channels*3)
        while written < total {
            try flag.check()
            let n = min(48000,total-written)
            try out.write(contentsOf:silence.prefix(n*channels*3));written += n
        }
    }
    private static func pack(_ s:UnsafePointer<Float>,_ count:Int) -> Data {
        var data = Data(count:count*3)
        data.withUnsafeMutableBytes { raw in
            let b = raw.bindMemory(to:UInt8.self)
            for i in 0..<count {
                let q = Int((Double(s[i])*8388608).rounded().clamped(to:-8388608...8388607))
                b[3*i] = UInt8(truncatingIfNeeded:q);b[3*i+1] = UInt8(truncatingIfNeeded:q>>8);b[3*i+2] = UInt8(truncatingIfNeeded:q>>16)
            }
        }
        return data
    }
}
