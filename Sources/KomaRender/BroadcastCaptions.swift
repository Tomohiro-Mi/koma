import AVFoundation
import Foundation
import KomaCore

/// CC1 pop-on. Time occupied by control pairs and row data is budgeted before the display frame.
/// Source Unicode is never silently replaced with the wrong glyph in the CEA-608 character table.
public struct BroadcastCaptions: Sendable, Equatable {
    public let count: Int
    public let drop: Bool
    let pairs: [Int:UInt16]
    public var firstFrame: Int { pairs.keys.min() ?? 0 }
    public var lastFrame: Int { pairs.keys.max() ?? 0 }
    private static func parity(_ b: UInt8) -> UInt8 { b.nonzeroBitCount%2 == 1 ? b : b | 0x80 }
    private static func pair(_ a:UInt8,_ b:UInt8) -> UInt16 { UInt16(parity(a)) << 8 | UInt16(parity(b)) }
    static let basic: [Character:UInt8] = {
        var table: [Character:UInt8] = ["'":0x27]
        let override: [UInt8:Character] = [0x27:"’",0x2a:"á",0x5c:"é",0x5e:"í",0x5f:"ó",0x60:"ú",0x7b:"ç",0x7c:"÷",0x7d:"Ñ",0x7e:"ñ",0x7f:"█"]
        for b in UInt8(0x20)...0x7f { table[override[b] ?? Character(Unicode.Scalar(b))] = b }
        return table
    }()
    public init(cues: [SubtitleCue], drop: Bool = false) throws {
        guard !cues.isEmpty && cues.count <= 100_000 else { throw StudioError("字幕を 1〜10 万件選んでください。") }
        var words: [Int:UInt16] = [:]
        let rate = drop ? 30_000.0/1001 : 30
        let ordered = cues.sorted { $0.start < $1.start }
        func send(_ a:UInt8,_ b:UInt8,at frame:Int) {
            let w = Self.pair(a,b)
            words[frame] = w; words[frame+1] = w
        }
        var available = 0,previous = -1
        for (i,cue) in ordered.enumerated() {
            let id = "字幕 \(i+1)"
            guard cue.start >= 0,cue.end > cue.start,cue.end < 86400 else { throw StudioError("\(id) の時刻が 1 日の範囲に入りません。") }
            let first = Int((cue.start*rate).rounded()),end = Int((cue.end*rate).rounded())
            guard first >= previous, end-first >= 2 else { throw StudioError("\(id) の重なりを解き、2 フレーム以上に伸ばしてください。") }
            if first > previous && previous >= 0 {
                guard first-previous >= 2 else { throw StudioError("\(id) の前の隙間を 2 フレーム以上にするか、隙間をなくしてください。") }
                send(0x14,0x2c,at:previous)
            }
            let lines = cue.text.split(whereSeparator:\.isNewline).map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
            guard (1...2).contains(lines.count),lines.allSatisfy({ $0.count <= 32 }) else {
                throw StudioError("\(id) は 1 行 32 文字、2 行以内にしてください。")
            }
            var payload: [UInt16] = []
            func command(_ a:UInt8,_ b:UInt8) {
                let code = Self.pair(a,b); payload += [code,code]
            }
            command(0x14,0x20); command(0x14,0x2e)
            for (j,line) in lines.enumerated() {
                command(0x14,j == lines.count-1 ? 0x60 : 0x40)
                let bytes = try line.map { c -> UInt8 in
                    guard let b = Self.basic[c] else { throw StudioError("\(id) の「\(c)」は CC1 の基本文字で表せません。多言語字幕は MP4 の字幕埋め込みか TTML を選んでください。") }
                    return b
                }
                for k in stride(from:0,to:bytes.count,by:2) {
                    payload.append(Self.pair(bytes[k],k+1 < bytes.count ? bytes[k+1] : 0))
                }
            }
            var t = first-1
            for w in payload.reversed() {
                while t >= available && words[t] != nil { t -= 1 }
                guard t >= available else { throw StudioError("\(id) の表示前にデータを送り切れません。前の字幕から \(payload.count+4) フレーム程度を空けるか、文を短くしてください。") }
                words[t] = w; t -= 1
            }
            send(0x14,0x2f,at:first)
            available = first+2; previous = end
        }
        send(0x14,0x2c,at:previous)
        pairs = words; count = cues.count; self.drop = drop
    }
    public func scc() -> Data {
        var lines = ["Scenarist_SCC V1.0"],start = -1,tail = -1
        var codes = [String]()
        func flush() {
            if start >= 0 { lines.append(Timecode.smpte(start,fps:30,drop:drop)+"\t"+codes.joined(separator:" ")) }
        }
        for t in pairs.keys.sorted() {
            // Some SCC demuxers timestamp a whole line at the first word. Give each
            // display / erase command its own timestamp, separate from the preload.
            let boundary = (pairs[t] == 0x942f || pairs[t] == 0x942c) && pairs[t-1] != pairs[t]
            if t > tail+1 || start < 0 || boundary || codes.count >= 80 { flush(); start = t; codes = [] }
            codes.append(String(format:"%04x",pairs[t]!))
            tail = t
        }
        flush()
        return Data((lines.joined(separator:"\r\n\r\n")+"\r\n\r\n").utf8)
    }
    public func writeMovie(_ p:Project,to destination:URL,profile:ProResFlavor = .hq,progress:@escaping @Sendable (Double)->Void = { _ in }) async throws {
        guard !drop,p.fps == 30,p.duration > 0,destination.pathExtension.lowercased() == "mov" else {
            throw StudioError("埋め込みは 30 fps の作品で、.mov の新しい出力先を指定してください。")
        }
        var video = DeliveryBundle(); video.includeCaptions = false
        let film = video.videoProject(p)
        guard film.duration == p.duration else { throw StudioError("映像や音声が字幕の終わりまで続くようにしてください。") }
        var settings = ExportSettings()
        settings.format = .prores; settings.proRes = profile; settings.shortSide = 0; settings.evensLoudness = false
        let stage = try DeliveryPath.prepare(destination,directory:false)
        defer { try? FileManager.default.removeItem(at:stage) }
        try await Exporter(captions:self).run(film,settings,to:stage,progress:progress)
        let track = try await AVURLAsset(url:stage).loadTracks(withMediaType:.closedCaption).first
        guard let track,let format = try await track.load(.formatDescriptions).first, CMFormatDescriptionGetMediaSubType(format) == kCMClosedCaptionFormatType_CEA608 else {
            throw StudioError("作成した字幕トラックを確認できません。")
        }
        try DeliveryPath.finish(stage,to:destination)
    }
}

/// QuickTime 'clcp' track. A cdat atom contains one odd-parity byte pair per frame of CC1.
final class CaptionSamples {
    let input: AVAssetWriterInput
    private let format: CMFormatDescription
    private let words: [Int:UInt16]
    private let count: Int
    private var position = 0
    init(_ captions: BroadcastCaptions,frames:Int) throws {
        var description: CMFormatDescription?
        guard CMFormatDescriptionCreate(allocator:kCFAllocatorDefault,mediaType:kCMMediaType_ClosedCaption,
                                        mediaSubType:kCMClosedCaptionFormatType_CEA608,extensions:nil,formatDescriptionOut:&description) == noErr,
              let description else { throw StudioError("字幕フォーマットを作成できません。") }
        format = description; count = frames; words = captions.pairs
        input = AVAssetWriterInput(mediaType:.closedCaption,outputSettings:nil,sourceFormatHint:description)
        input.expectsMediaDataInRealTime = false
        input.languageCode = "eng"
    }
    func next() throws -> CMSampleBuffer? {
        guard position < count else { return nil }
        let word = words[position] ?? 0x8080
        let bytes: [UInt8] = [0,0,0,10,0x63,0x64,0x61,0x74,UInt8(word >> 8),UInt8(truncatingIfNeeded:word)]
        var data: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator:nil,memoryBlock:nil,blockLength:bytes.count,blockAllocator:kCFAllocatorDefault,
                                                 customBlockSource:nil,offsetToData:0,dataLength:bytes.count,flags:0,blockBufferOut:&data) == noErr,
              let data,bytes.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with:$0.baseAddress!,blockBuffer:data,offsetIntoDestination:0,dataLength:bytes.count) }) == noErr else {
            throw StudioError("字幕データを格納できません。")
        }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:30),presentationTimeStamp:CMTime(value:Int64(position),timescale:30),decodeTimeStamp:.invalid)
        var n = bytes.count
        guard CMSampleBufferCreateReady(allocator:nil,dataBuffer:data,formatDescription:format,sampleCount:1,sampleTimingEntryCount:1,sampleTimingArray:&timing,
                                        sampleSizeEntryCount:1,sampleSizeArray:&n,sampleBufferOut:&sample) == noErr,let sample else {
            throw StudioError("字幕の時刻を書き込めません。")
        }
        position += 1; return sample
    }
}
