import Foundation
import AVFoundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct AudioArchiveTests {
    @Test(.enabled(if:ProcessInfo.processInfo.environment["KOMA_AAF_DIR"] != nil))
    func cutsAndStems() async throws {
        var p = try await MixerTests().session("AAF")
        p.markers = [Marker(frame:41,name:"声を確認"),Marker(frame:62,name:"次の場面")]
        let dir = TimelineTests.folder.appendingPathComponent("audio-\(UUID())")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        p.tracks[2].clips[0].sourceStart = 0.5
        for mode in AudioArchive.Mode.allCases {
            let dest = dir.appendingPathComponent(mode.rawValue+".aaf")
            let result = try await AudioArchive.write(p,to:dest,mode:mode,handles:0.25,range:15..<75,origin:108000)
            #expect(result.isEmpty)
            let bytes = try Data(contentsOf:dest)
            #expect(Array(bytes.prefix(8)) == [0xd0,0xcf,0x11,0xe0,0xa1,0xb1,0x1a,0xe1])
            let back = try await AudioArchive.read(dest,mediaFolder:dir.appendingPathComponent(mode.rawValue))
            let imported = back.project
            #expect(back.notes.isEmpty && imported.settings.timecodeOffset == 108000)
            #expect(imported.duration == 60 && imported.media.count == 2)
            #expect(imported.markers.map(\.name) == ["声を確認","次の場面"] && imported.markers.map(\.frame) == [26,47])
            #expect(imported.audioTracks.flatMap(\.clips).map(\.start).sorted() == (mode == .stems ? [0,0] : [0,15]))
            if mode == .source { #expect(imported.audioTracks.flatMap(\.clips).allSatisfy { abs($0.sourceStart-0.25) < 0.001 }) }
            let pcm = try await Exporter.mixdown(imported)
            let voice = TimelineTests.level(pcm,1200,0.8,1.3)
            let bgm = TimelineTests.level(pcm,400,0.8,1.3)
            print("Koma: AAF",mode.rawValue,bytes.count,"bytes",imported.media.count,"tracks",voice,bgm)
            #expect(abs(voice-0.25)<0.016)
            #expect(abs(bgm-(mode == .source ? 0.25 : 0.07)) < 0.02)
            await #expect(throws:(any Error).self) { _ = try await AudioArchive.write(p,to:dest) }
            #expect(try Data(contentsOf:dest) == bytes)
        }
    }
}

