import Foundation
import Testing
@testable import KomaCore

struct SourceReelTests {
    private func make() -> Project {
        var p = Project(name:"reel")
        var m = MediaItem(kind:.video,path:"/tmp/a.mov",name:"First",duration:3,fps:30,hasAudio:true)
        m.log = MediaLog();m.log?.ranges = [.init("alt",start:1,end:2),.init("early",start:0.25,end:0.75)]
        m.useFrom = 1;m.useTo = 2;m.isFavorite = true
        var still = MediaItem(kind:.photo,path:"/tmp/a.png",name:"Still")
        still.log = MediaLog();still.log?.status = .pick
        let sound = MediaItem(kind:.audio,path:"/tmp/a.wav",name:"Voice",duration:2,hasAudio:true)
        let v = MediaItem(kind:.video,path:"/tmp/b.mov",name:"Last",duration:3,fps:60,hasAudio:true)
        p.media = [m,still,sound,v]
        return p
    }
    @Test func scopesAndHalfOpenRanges() throws {
        var p = make()
        let tape = try SourceReel(p.media,fps:p.fps)
        #expect(tape.duration == 330)
        #expect(tape.index(at:-1) == nil && tape.index(at:89) == 0 && tape.index(at:90) == 1)
        #expect(tape.index(at:329) == 3 && tape.index(at:330) == nil)
        #expect(tape.selects(-99 ..< -4).isEmpty && tape.selects(329..<400)[0].frames == 1)
        let cut = tape.selects(70..<255)
        #expect(cut.map(\.frames) == [20,90,60,15])
        #expect(cut.map(\.start) == [0,20,110,170])
        #expect(cut[0].first == 70.0/30)
        let full = tape.timeline(p)
        #expect(full.tracks[2].clips[0].range == 180..<240 && full.duration == 330)
        #expect(try SourceReel(p.media,fps:30,scope:.picks).duration == 90)
        #expect(try SourceReel(p.media,fps:30,scope:.favorites).duration == 30)
        #expect(try SourceReel(p.media,fps:30,scope:.inOut).duration == 30)
        let logs = try SourceReel(p.media,fps:30,scope:.logged)
        #expect(logs.slices.map(\.name) == ["early","alt"])
        try p.logSelects(cut,name:"反応")
        #expect(p.media[0].log?.ranges.last?.start == cut[0].first)
        #expect(p.media[1].log?.ranges.isEmpty == true && p.media[2].log?.ranges.last?.name == "反応 2")
        #expect(p.media[3].log?.ranges.last?.end == 0.5)
        _ = try ProjectFile.decode(ProjectFile.encode(p))
    }
    @Test func targetPatchAndHoles() throws {
        var p = make()
        let r = try SourceReel(p.media,fps:p.fps,photoSeconds:1)
        let bed = MediaItem(kind:.audio,path:"/tmp/bed.wav",name:"bed",duration:20,hasAudio:true)
        p.media.append(bed)
        p.tracks[2].clips = [Clip(content:.media(bed.id),start:0,duration:400,name:"bed")]
        let patch = SourcePatch(video:p.tracks[0].id,audio:p.tracks[2].id,stream:3)
        let result = try patch.edit(r.selects(60..<210),at:30,in:p,mode:.overwrite)
        let q = result.project,v = q.tracks[0].clips,s = q.tracks[2].clips
        #expect(result.range == 30..<180 && result.ids.count == 6)
        #expect(v.map(\.start) == [30,60,150] && !q.isMagnetic)
        #expect(s.map(\.start) == [0,30,60,90,150,180])
        #expect(s.map(\.name) == ["bed","First","bed","Voice","Last","bed"])
        #expect(s[2].duration == 30 && s[2].sourceStart == 2 && s[5].sourceStart == 6)
        #expect(s[1].groupID != nil && s[1].groupID == v[0].groupID && v[0].groupID != v[2].groupID)
        #expect(v.allSatisfy { $0.audio.isMuted })
        #expect(s[1].audio.patch.stream == 3 && !s[1].audio.isMuted)
        #expect(Set(s.map(\.id)).count == s.count)
        _ = try ProjectFile.decode(ProjectFile.encode(q))
        let fit = try patch.edit(r.selects(60..<210),at:5,in:p,mode:.fit,fit:0..<75)
        #expect(fit.range == 0..<75 && fit.project.tracks[0].clips[2].speed == 2)
        #expect(fit.project.tracks[2].clips.first?.start == 0)
        #expect(throws:StudioError.self) { _ = try patch.edit(r.slices,at:0,in:p,mode:.fit,fit:0..<3) }
        #expect(throws:StudioError.self) { _ = try patch.edit(r.slices,at:0,in:p,mode:.fit,fit:Int.min..<Int.max) }
    }
    @Test func syncInsertAndLocks() throws {
        var p = make()
        let r = try SourceReel(p.media,fps:30)
        for i in [0,1,3] { p.tracks[i].clips = [Clip(content:.media(p.media[0].id),start:0,duration:60)] }
        p.markers = [Marker(frame:29),Marker(frame:30)]
        p.tracks[3].isLocked = true
        let source = r.selects(45..<120)
        var patch = SourcePatch(video:p.tracks[0].id)
        #expect(throws:StudioError.self) { _ = try patch.edit(source,at:30,in:p,mode:.insert) }
        #expect(throws:StudioError.self) { _ = try patch.edit(r.slices,at:30,in:p,mode:.overwrite) }
        p.tracks[3].sync = .fixed
        let q = try patch.edit(source,at:30,in:p,mode:.insert).project
        #expect(q.markers.map(\.frame) == [29,105])
        #expect(q.tracks[0].clips.map(\.start) == [0,30,75,105])
        #expect(q.tracks[1].clips.map(\.start) == [0,105])
        #expect(q.tracks[3] == p.tracks[3] && !q.tracks[0].clips[1].audio.isMuted)
        patch.sound = false;patch.sync = false
        let b = try patch.edit(source,at:30,in:p,mode:.insert).project
        #expect(b.tracks[1] == p.tracks[1] && b.tracks[0].clips[1].audio.isMuted)
        patch = SourcePatch(video:nil,audio:p.tracks[2].id,sync:false)
        let s = try patch.edit(r.selects(200..<260),at:0,in:p,mode:.insert).project
        #expect(s.markers == p.markers && s.tracks[0] == p.tracks[0])
        #expect(s.tracks[2].clips.map(\.duration) == [40,20])
    }
}
