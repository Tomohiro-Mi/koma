import Foundation
import Testing
@testable import KomaCore

struct TimeMapTests {
    static func project() -> Project {
        let m = MediaItem(kind:.video,path:"/test/curve.mov",name:"test",duration:5,width:640,height:360,fps:30,hasAudio:true)
        var p = Project(name:"Test",settings:ProjectSettings(width:640,height:360,fps:30))
        p.createdAt = Date(timeIntervalSince1970:1_700_000_000)
        p.media = [m]
        p.tracks[0].clips = [Clip(content:.media(m.id),start:0,duration:120)]
        return p
    }
    @Test func preserveEverySplit() throws {
        let presets = SpeedCurve.allCases.map { TimeMap(curve:$0,length:4) }
        let maps = presets + (try TimeMap.Preset.allCases.map { try TimeMap($0.keys(4)) })
        var maxError = 0.0
        for original in maps {
            for reverse in [false,true] {
                var c = Self.project().tracks[0].clips[0]
                c.timeMap = original;c.isReversed = reverse
                for i in [1,14,34,59,60,61,102,119] {
                    var p = Self.project();p.tracks[0].clips = [c]
                    let id = p.split(c.id,at:i)
                    let newID = try #require(id)
                    let a = try #require(p.clip(c.id)),b = try #require(p.clip(newID))
                    for f in 0..<120 {
                        let time = (f < i ? a:b).sourceTime(atLocal:Double(f < i ? f:f-i),fps:30)
                        let before = c.sourceTime(atLocal:Double(f),fps:30)
                        maxError = max(maxError,abs(before-time))
                    }
                }
            }
        }
        #expect(maxError < 1e-12)
    }
    @Test func visitEveryAudiblePart() throws {
        var p = Self.project()
        let id = p.tracks[0].clips[0].id
        let knots:[TimeMap.Knot] = [.init(0,0.5),.init(0.25,1.5),.init(0.5,0.5),.init(0.75,0.5),.init(1,2.5)]
        let beats = BeatMap(bpm:120,beats:[0.5,1,1.5,2,2.5])
        p.media[0].beatMap = beats
        try p.setTimeMap(id,knots:knots,frames:120)
        var c = try #require(p.clip(id))
        #expect(c.audibleTime && c.usesReverseAudio)
        let v = SourceVisits(c,fps:30)
        #expect(v.crossings(1) == [15,46,98])
        let positions = v.beats(beats)
        #expect(positions.map(\.index) == [0,1,2,1,0,1,2,3])
        #expect(positions.map { Int(($0.frame*2).rounded()) } == [0,30,60,90,180,195,210,225])
        p.setBeatMarkers(from:id,every:2)
        #expect(p.beatFrames == [0,30,90,105])
        c.timeMap?.reverseSound = false
        let speech = Dialogue.recognize([SubtitleCue(start:0.9,end:1.1,text:"発話")],clip:c,fps:30)
        #expect(speech.map(\.range) == [12..<18,96..<99])
        #expect(SourceVisits(c,fps:30).beats(beats).map(\.index) == [0,1,0,1,2,3])
        c.audio.patch.offset = 3200
        #expect(SourceVisits(c,fps:30).dialogue([SubtitleCue(start:0.9,end:1.1,text:"声")]).map(\.range) == [14..<20,98..<101])
        #expect(try ProjectFile.decode(ProjectFile.encode(p)) == p)
    }
    @Test func trimJumpAndRestore() throws {
        var p = Self.project()
        let id = p.tracks[0].clips[0].id
        let knots:[TimeMap.Knot] = [.init(0,1,.bezier),.init(0.25,2,.hold),.init(0.5,0.2,.bezier),.init(1,1.5)]
        try p.setTimeMap(id,knots:knots,frames:120)
        let c = try #require(p.clip(id))
        let v = SourceVisits(c,fps:30)
        #expect(v.jumps == [60])
        #expect(c.usesReverseAudio == false)
        let a = try #require(c.timeMap)
        let w = a.cropped(from:0.124,to:0.883)
        let edited = try TimeMap(w.editableKeys(inserting:0.675))
        let error = (0..<1000).map { i -> Double in
            let u = Double(i)/1000
            return abs(edited.offset(u)-w.offset(u))
        }.max() ?? 1
        #expect(error < 1e-6)
        p.trim(id,edge:.trailing,to:43)
        #expect(p.clip(id)?.duration == 43)
        p.trim(id,edge:.trailing,to:200)
        #expect(p.clip(id)?.duration == 120)
        #expect(p.clip(id)?.timeMap == a)
        let invalid = [TimeMap.Knot(0,1),.init(0,1),.init(1,2)]
        #expect(throws:StudioError.self) { _ = try TimeMap(invalid) }
        #expect(throws:StudioError.self) { try p.setTimeMap(id,knots:[.init(0,-1),.init(1,7)],frames:90) }
    }
}
