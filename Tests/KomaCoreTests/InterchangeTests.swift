import Foundation
import Testing
@testable import KomaCore

struct InterchangeTests {
    static func project() -> Project {
        var p = Project(name:"日 & moon <空> ' \"", settings:ProjectSettings(width:1280,height:720,fps:30))
        let a = MediaItem(kind:.video,path:"/tmp/clip #01 & は.mov",name:"カット A",duration:9,width:1920,height:1080,fps:30,hasAudio:true)
        let b = MediaItem(kind:.video,path:"/tmp/B 2.mp4",name:"みどり",duration:10,width:1920,height:1080,fps:60,hasAudio:true)
        let c = MediaItem(kind:.audio,path:"/tmp/音.wav",name:"声",duration:4,hasAudio:true)
        p.media = [a,b,c]
        var item = Clip(content:.media(a.id),start:15,duration:60,name:"早朝 <空> & \"")
        item.sourceStart = 2
        var other = Clip(content:.media(b.id),start:82,duration:78,name:"B"); other.sourceStart = 1.5; other.audio.isMuted = true
        p.tracks[0].clips = [item,other]
        var angle = Clip(content:.media(b.id),start:30,duration:70,name:"同時")
        angle.audio.isMuted = true
        p.tracks[1].clips = [angle]
        var voice = Clip(content:.media(c.id),start:0,duration:85,name:"声"); voice.audio.role = .voice
        p.tracks[2].clips = [voice]
        p.markers = [.init(frame:0,kind:.chapter,name:"第1章"),.init(frame:24,kind:.beat,name:"拍"),.init(frame:80,name:"区切り"),.init(frame:95,name:"メモ「, 」")]
        return p
    }

    @Test func frameLabels() {
        for fps in [24,25,30,50,60] as [FrameRate] {
            for f in [0,1,29,1797,1798,1799,1800,1801,3599,3600,17982,107892,2134512] {
                for drop in [true,false] {
                    let s = Timecode.smpte(f,fps:fps,drop:drop)
                    #expect(Timecode.parse(s,fps:fps,drop:drop) == f)
                }
            }
        }
        #expect(Timecode.smpte(1800,fps:30,drop:true) == "00:01:00;02")
        #expect(Timecode.smpte(107892,fps:30,drop:true) == "01:00:00;00")
        #expect(Timecode.parse("00:01:00;01",fps:30) == nil)
        #expect(Timecode.parse("00:01:61:01",fps:60) == nil)
        #expect(Timecode.parse("120",fps:24) == 120)
    }

    @Test func roundtrip() throws {
        let p = Self.project()
        for f in EditDocument.Format.allCases {
            var before = EditDocument(p,format:f)
            before.origin = 108_000
            let out = try before.encoded(f)
            let read = try EditDocument.read(out,format:f,folder:URL(fileURLWithPath:"/tmp"),fps:25)
            #expect(read.title == before.title)
            #expect(read.fps == 30)
            #expect(read.origin == before.origin)
            #expect(read.events.count == (f == .edl ? 2 : 4))
            let expected = before.events.sorted { $0.start < $1.start }
            for (l,r) in zip(expected,read.events) {
                #expect(l.label == r.label)
                #expect(l.path == r.path)
                #expect(abs(l.source-r.source) < 0.000001)
                #expect(l.lane == r.lane)
                #expect(l.start == r.start && l.end == r.end)
                if f != .edl { #expect(l.audio == r.audio) }
            }
            let q = try read.project()
            #expect(q.duration == 160 && !q.isMagnetic)
            #expect(try ProjectFile.decode(ProjectFile.encode(q)).tracks == q.tracks)
            if f != .edl {
                #expect(q.markers.map(\.frame) == p.markers.map(\.frame))
                #expect(q.markers.map(\.kind) == p.markers.map(\.kind))
            }
        }
    }

    @Test func independentXML() throws {
        let data = Data("""
        <fcpxml version="1.10"><resources>
        <format id="r1" frameDuration="1/25s" width="720" height="576"/>
        <asset id="r2" name="A" start="3600s" duration="50s" format="r1" hasVideo="1">
        <media-rep kind="original-media" src="file:///tmp/clip%20a.mov"/></asset>
        </resources><project name="Example"><sequence format="r1"><spine>
        <asset-clip ref="r2" start="3604s" duration="3s"><marker start="3605s" value="ABC"/></asset-clip>
        <gap duration="2s"/><asset-clip ref="r2" start="3612s" duration="5s"/>
        </spine></sequence></project></fcpxml>
        """.utf8)
        let d = try EditDocument.read(data,format:.fcpxml,folder:URL(fileURLWithPath:"/tmp"))
        #expect(d.events.map(\.source) == [4,12])
        #expect(d.events.map(\.start) == [0,125])
        #expect(d.markers.first?.frame == 25 && d.duration == 250)
        #expect(d.events.first?.path == "/tmp/clip a.mov")
    }
    @Test func malformedAndOffline() throws {
        let folder = URL(fileURLWithPath:"/tmp/a",isDirectory:true)
        #expect(throws:StudioError.self) { try EditDocument.resolve("https://example.invalid/a.mov", folder) }
        #expect(throws:StudioError.self) { try EditDocument.read(Data("<!DOCTYPE foo [<!ENTITY a 'a'>]><foo/>".utf8),format:.fcpxml,folder:folder) }
        #expect(throws:StudioError.self) { try EditDocument.read(Data("001 a V C 00:00:00:70 00:00:01:00 00:00:00:00 00:00:01:00".utf8),format:.edl,folder:folder) }
        let cmx = "TITLE: Film\r\nFCM: NON-DROP FRAME\r\n001 AA1 V C 00:00:14:00 00:00:15:00 01:00:00:00 01:00:01:00\r\n* FROM CLIP NAME: test #01.mov\r\n"
        let read = try EditDocument.read(Data(cmx.utf8),format:.edl,folder:folder,fps:25)
        #expect(read.events.first?.path == "/tmp/a/test #01.mov")
        #expect(read.events.first?.start == 0 && read.events.first?.duration == 25)
        #expect(read.events.first?.source == 14)
        let p = try read.project()
        #expect(p.media.first?.duration == 15)
    }
    @Test func markerCSV() throws {
        let p = Self.project()
        let m = try MarkerList.parse(MarkerList.text(p),fps:30)
        #expect(m.map(\.name) == p.markers.map(\.name))
        #expect(m.map(\.frame) == p.markers.map(\.frame))
        #expect(try MarkerList.parse("0:00 Start\n1:30 next",fps:30).last?.frame == 2700)
    }
}
