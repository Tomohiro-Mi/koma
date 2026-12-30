import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized, .timeLimit(.minutes(2))) struct MulticamFlexTests {
    @Test func gridOfTwentyFive() async throws {
        let m = try await TimelineTests.source("wall",seconds:1)
        let cams = (0..<25).map { i in
            var c = m; c.id = UUID(); c.name = "Camera \(i)"; return c
        }
        var g = try #require(Multicam(cams,fps:30))
        #expect(Multicam(cams+[m],fps:30) == nil)
        let grid = g.preview(), cells = grid.videoTracks.compactMap { $0.clips.first?.cell }
        #expect(g.columns == 5 && g.rows == 5 && Set(cells).count == 25)
        #expect(cells.last == UnitRect(0.8,0.8,0.2,0.2))
        let still = try await Exporter.still(grid, frame: 7)
        #expect(still.width == 1280 && still.height == 720)
        g.select(24,at:12)
        var p = TimelineTests.project(cams)
        let ids = g.place(in:&p,at:0)
        let c = try #require(p.clip(ids[1]))
        #expect(c.mediaID == cams[24].id && c.takes?.count == 24)
        try p.audition(c.id,media:cams[3].id)
        #expect(p.clip(c.id)?.sourceStart == 0.4)
        #expect(try await TimelineTests.codes(p,[0,11,12,20,29]) == [0,11,12,20,29])
    }
    @Test func mixedAndSwitched() async throws {
        let a = try await TimelineTests.source("wire", seconds:3,tone:680)
        var b = try await TimelineTests.source("boom", seconds:3,tone:930)
        b.useFrom = 0.25; b.useTo = 2.75
        var group = try #require(Multicam([a,b],fps:30))
        _ = group.align(to:.start)
        #expect(group.offsets == [0,-8])
        _ = group.align(to:.end)
        #expect(group.offsets == [0,8])
        _ = group.align(clock:[86399.8,0.2],wrap:true)
        #expect(group.offsets == [0,12])
        group.select(1,at:30)
        group.mix(1)
        let settings = TimelineTests.project([a,b]).settings
        let p = group.preview(output:settings)
        #expect(p.audioTracks.filter { !$0.clips.isEmpty }.count == 2)
        let mixed = try await Exporter.mixdown(p)
        for f in [680.0,930.0] { #expect(TimelineTests.level(mixed,f,0.1,0.9) > 0.11) }
        group.followPicture()
        let cut = group.preview(output:settings)
        let switched = try await Exporter.mixdown(cut)
        #expect(TimelineTests.level(switched,680,0.1,0.9) > 0.22)
        #expect(TimelineTests.level(switched,930,0.1,0.9) < 0.01)
        #expect(TimelineTests.level(switched,930,1.1,2.0) > 0.22)
        #expect(TimelineTests.level(switched,680,1.1,2.0) < 0.01)
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["KOMA_TIMECODE"] != nil))
    func embeddedTimecode() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["KOMA_TIMECODE"])
        for sec in [12,13] {
            let item = try #require(await MediaImporter.item(URL(fileURLWithPath:"\(root)/\(sec).mov")))
            let tc = try #require(await CameraSync.clock(item))
            #expect(abs(tc - (3780 + Double(sec) + 8.0/30)) < 1e-5)
        }
    }
}
