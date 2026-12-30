import AVFoundation
import Foundation
import Testing
@testable import KomaRender
@testable import KomaCore

@Suite(.serialized,.timeLimit(.minutes(3))) struct BroadcastCaptionTests {
    var cues: [SubtitleCue] {
        [.init(start:1,end:1.9,text:"Camera A\nTake 2"),.init(start:2.4,end:3.4,text:"Hello Paris")]
    }
    @Test func capacityAndParity() throws {
        let cc = try BroadcastCaptions(cues:cues)
        #expect(cc.pairs[30] == 0x942f && cc.pairs[57] == 0x942c && cc.pairs[72] == 0x942f)
        for word in cc.pairs.values {
            #expect((word & 0xff).nonzeroBitCount%2 == 1 && (word >> 8).nonzeroBitCount%2 == 1)
        }
        #expect(throws:StudioError.self) { _ = try BroadcastCaptions(cues:[.init(start:1,end:3,text:"日本語")]) }
        #expect(throws:StudioError.self) { _ = try BroadcastCaptions(cues:[.init(start:0,end:1,text:"Too early")]) }
        #expect(throws:StudioError.self) { _ = try BroadcastCaptions(cues:[.init(start:1,end:3,text:String(repeating:"W",count:33))]) }
        #expect(throws:StudioError.self) { _ = try BroadcastCaptions(cues:cues + [.init(start:2,end:2.8,text:"Intersect")]) }
        let immediate = try BroadcastCaptions(cues:[.init(start:1,end:2,text:"First"),.init(start:2,end:3,text:"Next")])
        #expect(immediate.pairs[60] == 0x942f && immediate.pairs[90] == 0x942c)
    }
    @Test func embedAndDecode() async throws {
        let root = ProcessInfo.processInfo.environment["KOMA_CC"].map { URL(fileURLWithPath:$0) } ?? TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { if ProcessInfo.processInfo.environment["KOMA_CC"] == nil { try? FileManager.default.removeItem(at:root) } }
        let m = try await TimelineTests.source("captions-broadcast",seconds:4)
        var p = TimelineTests.project([m])
        p.tracks[0].clips = [Clip(content:.media(m.id),start:0,duration:120)]
        p.addSubtitles(cues,preset:"caption",language:"en")
        let cc = try BroadcastCaptions(cues:cues)
        let file = root.appendingPathComponent("CC.scc")
        try cc.scc().write(to:file)
        let output = root.appendingPathComponent("CC.mov")
        try await cc.writeMovie(p,to:output,profile:.lt)
        let asset = AVURLAsset(url:output)
        let lane = try #require(try await asset.loadTracks(withMediaType:.closedCaption).first)
        #expect(try await lane.load(.timeRange).duration.seconds == 4)
        #expect(try await asset.loadTracks(withMediaType:.audio).count == 1)
        print("Koma: native CEA-608 MOV",lane.trackID)
        guard InputMedia.available else { return }
        for url in [file,output] {
            let media = try await InputMedia.inspect(url)
            let stream = try #require(media.captions.first)
            let decoded = try await media.extract(stream)
            print("Koma: captions",url.pathExtension,stream.format,decoded.map { [$0.text,String($0.start),String($0.end)] })
            try #require(decoded.count == 2)
            #expect(decoded.map(\.text) == cues.map(\.text))
            for (inCue,outCue) in zip(cues,decoded) {
                #expect(abs(inCue.start-outCue.start) < 0.1)
                #expect(abs(inCue.end-outCue.end) < 0.1)
            }
        }
    }
}
