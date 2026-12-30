import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct ShotToolsTests {
    private func source(_ shots: Bool) async throws -> MediaItem {
        let url = TimelineTests.folder.appendingPathComponent(UUID().uuidString+".mov")
        try FileManager.default.createDirectory(at:TimelineTests.folder,withIntermediateDirectories:true)
        try await SampleMedia.movie(url,size:CGSize(width:480,height:270),seconds:3,fps:30,tone:0) { t,size in
            let f = Int((t*30).rounded())
            let canvas = CGRect(origin:.zero,size:size)
            if shots {
                let colour: CIColor = f == 12 ? .white : (f < 31 ? .red : (f < 58 ? .blue : .green))
                return CIImage(color:colour).cropped(to:canvas)
            }
            let b = CIImage(color:.black).cropped(to:canvas)
            return CIImage(color:.white).cropped(to:CGRect(x:75+100*t,y:169,width:30,height:35)).composited(over:b)
        }
        return try #require(await MediaImporter.item(url))
    }
    @Test func detectsHardCutsNotFlash() async throws {
        let m = try await source(true)
        var p = TimelineTests.project([m])
        var c = Clip(content:.media(m.id),start:40,duration:90)
        p.tracks[0].clips = [c]
        let points = try await ShotAnalysis.boundaries(m,clip:c,fps:30)
        #expect(points.map(\.frame) == [71,98])
        let split = try p.applyShots(c.id,frames:points.map(\.frame),splitCuts:true)
        #expect(split.count == 3 && p.duration == 130)
        #expect(p.tracks[0].clips.map(\.duration) == [31,27,32])
        c.isReversed = true
        let rev = try await ShotAnalysis.boundaries(m,clip:c,fps:30)
        #expect(rev.map(\.frame) == [72,99])
        c.isReversed = false; c.speed = 2; c.duration = 45
        let fast = try await ShotAnalysis.boundaries(m,clip:c,fps:30)
        #expect(fast.map(\.frame) == [56,69])
    }
    @Test func followsMovingSubjectInPortrait() async throws {
        let m = try await source(false)
        var c = Clip(content:.media(m.id),start:0,duration:90)
        let trail = try await ShotAnalysis.follow(m,clip:c,fps:30,subject:.contrast,frequency:4)
        #expect(trail.points.count > 10)
        let p0 = try #require(trail.points.first), p1 = try #require(trail.points.last)
        #expect(abs(p0.x-0.1875) < 0.02 && abs(p1.x-0.81) < 0.02)
        #expect(abs(p0.y-0.31) < 0.03)
        c.reframe = trail
        var p = TimelineTests.project([m])
        p.settings.width = 144; p.settings.height = 256
        p.tracks[0].clips = [c]
        _ = p.split(c.id,at:45)
        for frame in [3,39,45,81] {
            let image = try await Exporter.still(p,frame:frame)
            let pos = try #require(ShotAnalysis.locate(image,at:0,subject:.contrast))
            #expect(abs(pos.x-0.50) < 0.045)
        }
    }
    @Test func createsSeparateLayout() throws {
        let m = MediaItem(kind:.video,path:"/sample",name:"",duration:3)
        var p = TimelineTests.project([m])
        let clips = (0...4).map { Clip(content:.media(m.id),start:$0*30,duration:30) }
        p.tracks[0].clips = clips
        let previous = p.activeSequence
        try p.buildLayout(clips.map(\.id),layout:.host,gap:0,name:"レイアウト",retainAudio:false)
        let combo = p.videoTracks.flatMap(\.clips)
        #expect(combo.count == 5 && combo.allSatisfy { $0.start == 0 })
        #expect(combo.dropFirst().allSatisfy { $0.audio.isMuted })
        #expect(combo[4].cell.y == 0.75 && combo[4].cell.h == 0.25)
        try p.switchSequence(previous.id)
        #expect(p.tracks[0].clips == clips)
    }
}
