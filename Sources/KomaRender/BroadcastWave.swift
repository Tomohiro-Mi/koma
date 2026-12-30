import AVFoundation
import Foundation
import KomaCore

extension Data {
    mutating func little<T:FixedWidthInteger>(_ x:T) {
        var v = x.littleEndian
        Swift.withUnsafeBytes(of:&v) { append(contentsOf:$0) }
    }
    mutating func ascii(_ value:String,_ count:Int? = nil) {
        if let count {
            let clean = value.utf8.prefix(count).map { (32...126).contains($0) ? $0 : 32 }
            append(contentsOf:clean); append(Data(count:count-clean.count))
        } else { append(contentsOf:value.utf8) }
    }
    mutating func chunk(_ code:String,_ data:Data) {
        ascii(code); little(UInt32(data.count)); append(data)
        if !data.count.isMultiple(of:2) { append(0) }
    }
}

/// RIFF / RF64 BWF。WAVEFORMATEXTENSIBLE のマスク順。4GB 以上でも UInt32 に切り詰めない。
enum WaveHeader {
    static func make(names:[String],mask:UInt32,bits:Int,frames:Int,origin:Int,description:String,date:Date = Date(),spatial:[(String,Data)]? = nil) throws -> Data {
        guard (1...(spatial == nil ? 8 : 128)).contains(names.count), [16,24].contains(bits),frames > 0,frames < Int.max/64,origin >= 0 else { throw StudioError("WAV の形式を確認してください。") }
        let align = names.count*bits/8
        var fmt = Data(), bext = Data(), chunks = Data()
        fmt.little(UInt16(spatial == nil ? 0xfffe : 1)); fmt.little(UInt16(names.count)); fmt.little(UInt32(48000)); fmt.little(UInt32(48000*align))
        fmt.little(UInt16(align)); fmt.little(UInt16(bits))
        // 立体音響の WAV は、配置を axml に書くので普通の PCM として記録する
        if spatial == nil {
            fmt.little(UInt16(22)); fmt.little(UInt16(bits)); fmt.little(mask)
            fmt.append(contentsOf:[1,0,0,0,0,0,16,0,128,0,0,170,0,56,155,113])
        }
        chunks.chunk("fmt ",fmt)
        bext.ascii(description,256); bext.ascii("Koma",32); bext.ascii(UUID().uuidString.replacingOccurrences(of:"-",with:""),32)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX"); formatter.calendar = Calendar(identifier:.gregorian)
        formatter.dateFormat = "yyyy-MM-ddHH:mm:ss"
        bext.ascii(formatter.string(from:date),18)
        bext.little(UInt64(origin)); bext.little(UInt16(1)); bext.append(Data(count:254))
        bext.ascii("A=PCM,F=48000,W=\(bits),T=Koma\r\n")
        chunks.chunk("bext",bext)
        let tracks = names.enumerated().map { n,title in
            "<TRACK><CHANNEL_INDEX>\(n+1)</CHANNEL_INDEX><INTERLEAVE_INDEX>\(n+1)</INTERLEAVE_INDEX><NAME>\(title)</NAME></TRACK>"
        }.joined()
        let ixml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><BWFXML><IXML_VERSION>1.5</IXML_VERSION><TRACK_LIST><TRACK_COUNT>\(names.count)</TRACK_COUNT>\(tracks)</TRACK_LIST></BWFXML>"
        chunks.chunk("iXML",Data(ixml.utf8))
        for (code,data) in spatial ?? [] { chunks.chunk(code,data) }
        var file = Data()
        let size = UInt64(frames)*UInt64(align), size32 = UInt64(4+chunks.count+8)+size+(size&1)
        let large = size32 >= UInt64(UInt32.max)
        file.ascii(large ? "RF64" : "RIFF"); file.little(large ? UInt32.max : UInt32(size32)); file.ascii("WAVE")
        if large {
            var ds = Data()
            ds.little(size32+36); ds.little(size); ds.little(UInt64(frames)); ds.little(UInt32(0))
            file.chunk("ds64",ds)
        }
        file.append(chunks); file.ascii("data"); file.little(large ? UInt32.max : UInt32(size))
        return file
    }
}

final class MixCursor {
    let reader:AVAssetReader, output:AVAssetReaderAudioMixOutput
    let base:CMTime
    private var chunk = [Float](), pos = 0, ended = false
    var low1:Biquad,low2:Biquad
    let send:SpeakerSend
    init?(_ timeline:BuiltTimeline,range:CMTimeRange,send:SpeakerSend) throws {
        guard let (r,o) = try Exporter().audioReader(timeline,range) else { return nil }
        reader = r; output = o; base = range.start; self.send = send
        let w = 2 * Double.pi * 120/48000, alpha = sin(w)/sqrt(2), b = (1-cos(w))/2/(1+alpha)
        low1 = .init(b,2*b,b,-2*cos(w)/(1+alpha),(1-alpha)/(1+alpha))
        low2 = low1
    }
    deinit { if reader.status == .reading { reader.cancelReading() } }
    func read(_ at:Int,_ count:Int,into samples:inout [Float]) throws {
        for i in 0..<(2*count) { samples[i] = 0 }
        var cursor = at
        while cursor < at+count && !ended {
            if pos+chunk.count/2 <= cursor {
                guard let buffer = output.copyNextSampleBuffer() else {
                    if reader.status == .failed { throw reader.error ?? StudioError("各チャンネルの読み込みに失敗しました。") }
                    ended = true; break
                }
                let start = buffer.presentationTimeStamp
                pos = start.isNumeric ? AudioDelivery.samples(start-base) : pos+chunk.count/2
                guard let b = buffer.dataBuffer else { throw StudioError("音声データが読み取れません。") }
                try b.withUnsafeMutableBytes { raw in chunk = Array(raw.bindMemory(to:Float.self)) }
                continue
            }
            if pos > cursor { cursor = min(pos,at+count); continue }
            let head = (cursor-pos)*2
            let n = min(chunk.count-head,2*(at+count-cursor))
            guard n >= 2 else { throw StudioError("ステレオの対応が崩れています。") }
            for i in 0..<n { samples[(cursor-at)*2+i] = chunk[head+i] }
            cursor += n/2
        }
    }
}

public struct WaveReport:Sendable {
    public let clipped:Int
    public let peak:Double?
    public let frames:Int
    public let names:[String]
}

public extension AudioDelivery {
    /// 各役割を同じサンプル窓で取り出して積算する。曲全体や一時ステムをメモリに展開しない。
    @discardableResult static func wave(_ project:Project,to url:URL,layout:WaveLayout = .stereo,bits:Int = 24,
                                       range:Range<Int>? = nil,origin:Int? = nil,trim:Double = 0,replace:Bool = false,
                                       progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> WaveReport {
        let fm = FileManager.default
        guard url.pathExtension.lowercased() == "wav",(-90...18).contains(trim) else { throw StudioError("WAV と出力レベルを確認してください。") }
        let dest = url.standardizedFileURL.resolvingSymlinksInPath()
        let p = project.renderTimeline
        guard !p.media.contains(where:{ $0.url.standardizedFileURL.resolvingSymlinksInPath() == dest }) else { throw StudioError("元の音声は上書きできません。") }
        guard replace || !fm.fileExists(atPath:url.path) else { throw CocoaError(.fileWriteFileExists) }
        let r = try await prepare(p,range)
        let frames = samples(r.duration),roles = p.soundingRoles
        let tc = origin ?? ((p.settings.timecodeOffset ?? 0) + Int((r.start.seconds*Double(p.fps)).rounded()))
        guard (0...Int(Int32.max)).contains(tc) else { throw StudioError("開始 TC を確認してください。") }
        let names = layout.names(roles)
        let header = try WaveHeader.make(names:names,mask:layout.mask,bits:bits,frames:frames,
                                         origin:MixPoint.sample(frame:tc,fps:p.fps),description:"Koma "+names.joined(separator:" "))
        let temp = url.deletingLastPathComponent().appendingPathComponent(".koma-\(UUID()).wav")
        defer { try? fm.removeItem(at:temp) }
        let report = try await MediaWork.perform { flag -> WaveReport in
            let inputs:[MixCursor?]
            if layout == .stereo {
                inputs = [try MixCursor(CompositionBuilder.build(p),range:r,send:.init())]
            } else {
                inputs = try roles.map { try MixCursor(CompositionBuilder.build(p,stem:$0),range:r,send:p.mix.send($0)) }
            }
            try header.write(to:temp,options:.withoutOverwriting)
            let output = try FileHandle(forWritingTo:temp)
            defer { try? output.close() }
            _ = try output.seekToEnd()
            let channels = names.count, scale = pow(10.0,trim/20), block = 4096, width = bits/8
            var high = 0.0, over = 0, progressStep = -1
            var samples = [Float](repeating:0,count:block*2), mixed = [Double](repeating:0,count:block*channels)
            var bytes = Data(count:block*channels*width)
            let factor = Double(1 << (bits-1))
            for frame in stride(from:0,to:frames,by:block) {
                try flag.check()
                let n = min(block,frames-frame)
                for i in 0..<(n*channels) { mixed[i] = 0 }
                for (index,optional) in inputs.enumerated() {
                    guard let input = optional else { continue }
                    try input.read(frame,n,into:&samples)
                    let s = input.send
                    for i in 0..<n {
                        let k = i*channels, l = Double(samples[2*i]), rr = Double(samples[2*i+1])
                        if layout == .stems || layout == .stereo {
                            mixed[k+2*index] = l; mixed[k+2*index+1] = rr
                        } else {
                            let center = (l+rr)*0.5
                            mixed[k] += l*s.front; mixed[k+1] += rr*s.front; mixed[k+2] += center*s.center
                            if s.lfe > 0 { mixed[k+3] += s.lfe*input.low2.run(input.low1.run(center)) }
                            mixed[k+4] += l*s.rear; mixed[k+5] += rr*s.rear
                            if layout == .seven { mixed[k+6] += l*s.side; mixed[k+7] += rr*s.side }
                        }
                    }
                }
                bytes.withUnsafeMutableBytes { raw in
                    let buf = raw.bindMemory(to:UInt8.self)
                    for i in 0..<(n*channels) {
                        let v = mixed[i].isFinite ? mixed[i]*scale : 0
                        high = max(high,abs(v)); if abs(v) > 1 { over += 1 }
                        let q = Int((v*factor).rounded().clamped(to:-factor...(factor-1)))
                        buf[width*i] = UInt8(truncatingIfNeeded:q)
                        buf[width*i+1] = UInt8(truncatingIfNeeded:q >> 8)
                        if width == 3 { buf[width*i+2] = UInt8(truncatingIfNeeded:q >> 16) }
                    }
                }
                try output.write(contentsOf:bytes.prefix(n*channels*width))
                let step = (frame+n)*200/frames
                if step != progressStep { progressStep = step; progress(Double(step)/200) }
            }
            try output.synchronize()
            return WaveReport(clipped:over,peak:high > 0 ? 20*log10(high) : nil,frames:frames,names:names)
        }
        try Task.checkCancellation()
        if replace && fm.fileExists(atPath:url.path) { _ = try fm.replaceItemAt(url,withItemAt:temp) }
        else { try fm.moveItem(at:temp,to:url) }
        return report
    }
}
