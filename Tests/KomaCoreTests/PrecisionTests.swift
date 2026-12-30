import Foundation
import Testing
@testable import KomaCore

struct PrecisionTests {
    private func sample() -> Project {
        var p = Project(name:"3 point")
        let m = MediaItem(kind:.video,path:"/tmp/a.mov",name:"A",duration:12,width:640,height:480,fps:30,hasAudio:true)
        var n = m; n.id = UUID(); n.path = "/tmp/b.mov"; n.name = "B"; n.useFrom = 4; n.useTo = 5
        p.media = [m,n]
        p.tracks[0].clips = (0...2).map { i in
            var c = Clip(content:.media(m.id),start:60*i,duration:60)
            c.sourceStart = Double(i+1)
            return c
        }
        return p
    }
    @Test func matchedSourcesAndTake() throws {
        var p = sample()
        let track = p.tracks[0], c = track.clips[1]
        let sub = try p.makeSubclip(p.media[1].id,name:"part")
        #expect(p.media(sub)?.path == p.media[1].path)
        try p.audition(c.id,media:sub)
        #expect(p.clip(c.id)?.sourceStart == 4)
        #expect(p.allUsedMedia.count == 2)
        try p.audition(c.id,media:p.media[0].id)
        #expect(p.clip(c.id)?.sourceStart == 2)
        #expect(p.clip(c.id)?.range == 60..<120)
        let id = try p.placeSource(sub,on:track.id,at:9,range:30..<75,mode:.fit)
        #expect(p.clip(id)?.range == 30..<75 && p.clip(id)?.speed == 2.0/3.0)
        #expect(p.duration == 180)
        #expect(p.tracks[0].clips[2].sourceStart == 2.5)
    }

    @Test func insertShiftsEveryUnlockedLayer() throws {
        var p = sample()
        p.tracks[1].clips = [GraphicSpec(.ring).clip(start:0,duration:150,fps:30)]
        p.markers = [.init(frame:25)]
        let dst = p.tracks[0].id, sub = p.media[1].id
        p.tracks[1].isLocked = true
        let before = p
        #expect(throws:StudioError.self) { try p.placeSource(sub,on:dst,at:25,range:nil,mode:.insert) }
        #expect(p == before)
        p.tracks[1].isLocked = false
        try p.placeSource(sub,on:dst,at:25,range:nil,mode:.insert)
        #expect(p.duration == 210)
        #expect(p.tracks[1].clips.map(\.range) == [0..<25,55..<180])
        #expect(p.markers[0].frame == 55)
        try p.placeSource(sub,on:dst,at:5,range:nil,mode:.overwrite)
        #expect(p.duration == 210)
        #expect(p.tracks[1].clips.count == 2)
    }
    @Test func realSlideAndSplitEdits() throws {
        var p = sample()
        let id = p.tracks[0].clips[1].id
        let d = try p.slide(id,by:12)
        #expect(d == 12 && p.duration == 180 && p.clip(id)?.sourceStart == 2)
        #expect(p.tracks[0].clips.map(\.range) == [0..<72,72..<132,132..<180])
        let shifted = try p.splitAudioEdit(id,delta:-6)
        #expect(shifted == -6)
        #expect(p.tracks.last?.clips.map(\.range) == [0..<66,66..<132])
        #expect(p.clip(id)?.range == 72..<132 && p.clip(id)?.audio.isMuted == true)
        #expect(abs((p.tracks.last?.clips.last?.sourceStart ?? 0) - 1.8) < 1e-8)
        #expect(throws:StudioError.self) { try p.splitAudioEdit(id,delta:5) }
    }
}
