import Foundation
import Testing
@testable import KomaCore

struct LinkedTrimTests {
    private func reel() -> Project {
        var p = Project(name:"Monitors")
        let m = MediaItem(kind:.video,path:"/tmp/long.mov",name:"fixture",duration:9,width:640,height:360,fps:30,hasAudio:true)
        p.media = [m]
        func clip(_ t:Int,_ duration:Int,_ seconds:Double) -> Clip {
            var c = Clip(content:.media(m.id),start:t,duration:duration,name:String(t));c.sourceStart = seconds
            return c
        }
        for i in [0,2] { p.tracks[i].clips = [clip(0,60,1),clip(60,60,2),clip(120,60,3)] }
        p.tracks[1].clips = [clip(42,86,1)]
        p.tracks[3].clips = [clip(0,180,0)]
        p.tracks[3].clips[0].audio.role = .music
        p.markers = [Marker(frame:59,kind:.beat,name:"before"),Marker(frame:149,kind:.beat,name:"after")]
        return p
    }
    @Test func rollingTwoCutsAndSlide() throws {
        let p = reel()
        let a = p.tracks[0].clips,b = p.tracks[2].clips
        let ids:Set<UUID> = [a[1].id,a[2].id,b[1].id,b[2].id]
        let q = try TrimBatch(ids,method:.roll,frames:12).applying(to:p)
        for i in [0,2] {
            #expect(q.tracks[i].clips.map(\.start) == [0,72,132])
            #expect(q.tracks[i].clips.map(\.duration) == [72,60,48])
            #expect(q.tracks[i].clips.map(\.sourceStart) == [1,2.4,3.4])
        }
        #expect(q.markers == p.markers)
        #expect(q.tracks[1] == p.tracks[1] && q.tracks[3] == p.tracks[3])
        let slide = try TrimBatch([a[1].id,b[1].id],method:.slide,frames:-15).applying(to:p)
        #expect(slide.tracks[0].clips.map(\.start) == [0,45,105])
        #expect(slide.tracks[2].clips.map(\.sourceStart) == [1,2,2.5])
        let slip = try TrimBatch([a[1].id,b[1].id],method:.slip,frames:5).applying(to:p)
        #expect(slip.tracks[0].clips[1].sourceStart == 2+5.0/30)
        #expect(slip.tracks[0].clips[1].start == 60)
        let constrained = TrimBatch(ids,method:.roll,frames:75).clamped(to:p)
        #expect(constrained.amount == 59)
        #expect(constrained.project.tracks[0].clips[2].duration == 1)
    }
    @Test func synchronizedSpliceAndPinnedMusic() throws {
        var p = reel()
        let a = p.tracks[0].clips,b = p.tracks[2].clips
        p.tracks[3].sync = .fixed
        p.tracks[3].isLocked = true
        let ids:Set<UUID> = [a[1].id,b[1].id]
        let cut = try TrimBatch(ids,method:.rippleStart,frames:15).applying(to:p)
        #expect(cut.tracks[0].clips.map(\.start) == [0,60,105])
        #expect(cut.tracks[2].clips.map(\.sourceStart) == [1,2.5,3])
        #expect(cut.tracks[1].clips.map(\.start) == [42,60])
        #expect(cut.tracks[1].clips.map(\.duration) == [18,53])
        #expect(cut.tracks[3] == p.tracks[3])
        #expect(cut.markers.map(\.frame) == [59,134])
        let again = try TrimBatch(ids,method:.rippleStart,frames:-15).applying(to:cut)
        #expect(again.tracks[0] == p.tracks[0] && again.tracks[2] == p.tracks[2])
        #expect(again.tracks[1].clips.map(\.start) == [42,75])
        let paired = try TrimBatch([a[0].id,a[1].id,b[0].id,b[1].id],method:.rippleEnd,frames:-9).applying(to:p)
        #expect(paired.tracks[2].clips.map(\.duration) == [51,51,60])
        #expect(paired.tracks[1].clips.map(\.start) == [42,51,102])
        #expect(paired.markers.map(\.frame) == [131])
        p.tracks[1].isLocked = true
        #expect(throws:StudioError.self) { try TrimBatch(ids,method:.rippleStart,frames:4).applying(to:p) }
        let isolated = try TrimBatch(ids,method:.rippleStart,frames:4,sync:false).applying(to:p)
        #expect(isolated.tracks[1] == p.tracks[1])
        let selected = try TrimBatch([a[2].id],method:.head,frames:6).applying(to:p)
        #expect(!selected.isMagnetic)
        #expect(throws:StudioError.self) { try TrimBatch([a[1].id],method:.head,frames:-5).applying(to:p) }
    }
    @Test func storyOffsetAndLock() throws {
        var p = reel()
        let music = p.tracks[3].clips[0].id,b = p.tracks[1].clips[0].id
        try p.connect(b,at:67)
        try p.connect(music,at:65)
        var extra = p.tracks[0].clips[0]
        extra.id = UUID();extra.duration = 15
        p.insertInMain([extra],at:60)
        #expect(p.clip(b)?.start == 57)
        #expect(p.clip(music)?.start == 15)
        p.tracks[3].isLocked = true
        p.tracks[1].sync = .fixed
        extra.id = UUID()
        p.insertInMain([extra],at:60)
        #expect(p.clip(b)?.start == 57)
        #expect(p.clip(music)?.start == 15)
        let part = p.split(b,at:67)
        let id = try #require(part)
        #expect(p.clip(b)?.connectionOffset == 9)
        #expect(p.clip(id)?.connectionOffset == 15)
        let saved = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(saved.tracks == p.tracks)
        let locked = p.tracks[3]
        p.removeTime(0..<5,ripple:true)
        #expect(p.tracks[3] == locked)
    }
}
