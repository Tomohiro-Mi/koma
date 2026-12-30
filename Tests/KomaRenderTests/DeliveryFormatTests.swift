import Foundation
import AVFoundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(6))) struct DeliveryFormatTests {
    static func project() async throws -> Project {
        let m=try await TimelineTests.source("deliver-frames",seconds:3)
        var p=TimelineTests.project([m])
        p.name="映像 = 合成 #1;検査";p.settings.timecodeOffset=108000
        p.tracks[0].clips=[Clip(content:.media(m.id),start:0,duration:60)]
        p.addSubtitles([.init(start:0.1,end:0.9,text:"最初の字幕"),.init(start:1,end:1.98,text:"終わり")],preset:"caption",language:"ja-JP")
        p.addSubtitles([.init(start:0,end:1.9,text:"Second channel")],preset:"caption",language:"en-US")
        let targets=p.captionTracks
        try p.showCaptions(only:try #require(targets.first?.id))
        p.markers=[Marker(frame:6,kind:.chapter,name:"章A"),Marker(frame:30,kind:.chapter,name:"章B")]
        return p
    }
    @Test func captionsMetadataAndRefusal() async throws {
        let p=try await Self.project()
        let span=6..<54
        let shown=CaptionSet.collect(p,range:span,hidden:false),all=CaptionSet.collect(p,range:span,hidden:true)
        #expect(shown.count==1 && all.count==2)
        #expect(Set(all.map(\.iso))==["jpn","eng"])
        #expect(all.allSatisfy { $0.cues.first?.start == 0 && abs(($0.cues.last?.end ?? 0)-1.6)<0.0001 })
        #expect(CaptionSet.chapters(p,range:span).contains("START=24\nEND=48\ntitle=章B"))
        var s=OutputRecipe()
        s.settings.range=span;s.settings.shortSide=0;s.sidecars=true;s.captions = .clean
        let dir=TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        try await s.write(p,to:dir)
        let captions=dir.appendingPathComponent("Subtitles")
        #expect(try FileManager.default.contentsOfDirectory(atPath:captions.path).count==4)
        await #expect(throws:(any Error).self) { try await s.write(p,to:dir) }
        var bad=s;bad.format = .dnxhr;bad.captions = .embed
        #expect(throws:(any Error).self) { try bad.check(p) }
        #expect(try JSONDecoder().decode(OutputRecipe.self,from:JSONEncoder().encode(s))==s)
    }
    @Test func checkQualityAndMarkers() async throws {
        let original=try await Self.project()
        var p=TimelineTests.project(original.media)
        var g=GraphicSpec(.ellipse);g.fill = .white;g.gradient=false;g.width=0.6;g.height=0.6
        p.tracks[0].clips=[Clip(content:.graphic(g),start:15,duration:58)]
        p.tracks[2].clips=[Clip(content:.media(original.media[0].id),start:18,duration:30)]
        var options=QualityAudit.Options();options.silenceSeconds=0.4;options.freezeSeconds=1
        let r=try await QualityAudit.run(p,options:options)
        let rows=r.findings
        print("Koma: quality",r.pictureFrames,r.soundSamples,rows.map { "\($0.kind.rawValue) \($0.first)-\($0.last)" })
        #expect(r.pictureFrames==73 && r.soundSamples==116800)
        #expect(r.lufs != nil && r.truePeak != nil)
        #expect(rows.contains { $0.kind == .black && $0.first==0 && $0.last==15 })
        #expect(rows.contains { $0.kind == .staticFrame && $0.first == 15 && $0.last == 73 })
        #expect(rows.filter { $0.kind == .silence }.count == 2)
        #expect(r.mark(&p)==rows.count)
        #expect(r.mark(&p)==0)
        let clone=try JSONDecoder().decode(QualityAudit.self,from:r.json)
        #expect(clone.findings==r.findings && String(decoding:clone.csv,as:UTF8.self).contains("00:00:00:15"))
        var s=OutputRecipe();s.qc=true;s.settings.shortSide=180;s.settings.range=6..<54
        let dir=TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        try await s.write(original,to:dir)
        let qc=try JSONDecoder().decode(QualityAudit.self,from:Data(contentsOf:dir.appendingPathComponent("QC-timeline.json")))
        #expect(qc.pictureFrames==48 && qc.soundSamples==76800)
        let check=try JSONDecoder().decode(DeliveryReadback.self,from:Data(contentsOf:dir.appendingPathComponent("QC-output.json")))
        #expect(check.frames == 48 && check.truePeak != nil && check.lufs != nil)
    }
    @Test func files() async throws {
        guard let path=ProcessInfo.processInfo.environment["KOMA_DELIVERY_TESTS"] else { return }
        let dir=URL(fileURLWithPath:path,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let p=try await Self.project()
        try ProjectFile.save(p,to:dir.appendingPathComponent("fixture.koma"))
        let kinds=ProcessInfo.processInfo.environment["KOMA_DELIVERY_KINDS"]?.split(separator:",").map(String.init)
        for kind in OutputRecipe.Format.allCases where kinds?.contains(kind.rawValue) ?? true {
            var s=OutputRecipe()
            s.settings.range=6..<54;s.settings.shortSide=0;s.settings.quality = .light
            s.format=kind
            s.qc=ProcessInfo.processInfo.environment["KOMA_TEST_READBACK"] == "1"
            s.captions=kind.hasText ? .embed : .clean
            s.includeHiddenCaptions=true;s.metadata=kind.hasText || kind.isMXF
            if kind == .xdcam { s.settings.shortSide=1080 }
            if [.xdcam,.dnxhrmov,.av1].contains(kind) { s.ntsc=true }
            if kind == .images { s.settings.range=27..<29;s.series.audio=true }
            if kind == .hls { s.settings.shortSide=540 }
            if kind == .prores { s.settings.proRes = .hq }
            let base=kind.rawValue+(s.directory ? "" : "."+kind.suffix)
            let url=dir.appendingPathComponent(base)
            do {
                try await s.write(p,to:url)
                #expect(FileManager.default.fileExists(atPath:url.path))
                print("Koma: delivered",base)
            } catch {
                Issue.record("出力 \(kind.rawValue) \(error.localizedDescription)")
            }
        }
    }
}
