import Foundation
import Testing
@testable import KomaCore

struct LoggingTests {
    var item: MediaItem {
        var m = MediaItem(kind:.video,path:"/Volumes/Card/001.mov",name:"=A22",duration:4,width:1080,height:1920)
        m.bin = "A"; m.isFavorite = true
        var x = MediaLog()
        x.rating = 4; x.status = .pick; x.color = .purple; x.camera = "FX-1"
        x.keywords = "夜景,駅、横浜"; x.note = "「Rio」,\"a\"\n'scene"
        x.ranges = [LoggedRange("電車の到着",start:1,end:2)]
        m.log = x
        return m
    }
    @Test func csvExactAndAtomic() throws {
        var p = Project(name:"test"); p.media = [item]
        let before = p, encoded = try MediaTable.csv(p.media)
        let text = String(decoding:encoded,as:UTF8.self)
        #expect(text.contains("'=A22") && !text.contains("Volumes"))
        p.media[0].name = "test"; p.media[0].log?.color = .red
        #expect(try MediaTable.apply(encoded,to:&p)==1)
        #expect(p == before)
        let double = try MediaTable.csv([p.media[0],p.media[0]])
        #expect(throws: StudioError.self) { _ = try MediaTable.apply(double,to:&p) }
        #expect(p == before)
        let wrong = text.replacingOccurrences(of:"purple",with:"else")
        #expect(throws: StudioError.self) { _ = try MediaTable.apply(Data(wrong.utf8),to:&p) }
        #expect(p == before)
    }
    @Test func binsSubclipsAndLocks() throws {
        var p = Project(name:"test")
        let m = item
        var search = MediaQuery()
        search.name = "ロケ地"; search.minStars = 3; search.color = .purple; search.used = false
        search.vertical = true; search.hasRanges = true; search.query = "横浜 電車"
        try p.remember(search)
        #expect(search.accepts(m,used:p.allUsedMedia))
        let short = try m.subclip(m.log!.ranges[0])
        #expect(short.name == "電車の到着" && short.id != m.id && short.useRange == 1...2)
        p.media = [m,short]
        var c = Clip(content:.media(short.id),start:0,duration:30)
        c.takes = [SourceTake(media:m.id,start:0)]
        p.tracks[0].clips = [c]; p.tracks[0].isLocked = true
        #expect(!search.accepts(m,used:p.allUsedMedia))
        let before = p
        #expect(throws: StudioError.self) { try p.removeSources([m.id]) }
        #expect(throws: StudioError.self) { try p.removeSources([short.id]) }
        #expect(p == before)
        p.tracks[0].isLocked = false
        try p.removeSources([m.id])
        #expect(p.tracks[0].clips.first?.takes?.isEmpty == true)
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).media == p.media)
    }
}

extension LoggingTests {
    @Test func aleRoundTripAndWrongTape() throws {
        var p = Project(name:"Log")
        var m = item
        m.log?.reel = "R002"; m.log?.take = "04"; m.log?.note = "素材"
        p.media = [m]
        let rows = [AvidLog.Row(m,timecode:3600,fps:p.fps)]
        let text = String(decoding:try AvidLog.data(rows,fps:p.fps),as:UTF8.self)
        #expect(text.contains("01:00:00:00\t01:00:04:00"))
        #expect(try AvidLog.merge(Data(text.replacingOccurrences(of:"素材",with:"使用可").utf8),rows:rows,into:&p)==1)
        #expect(p.media[0].log?.note == "使用可")
        #expect(throws: StudioError.self) { _ = try AvidLog.merge(Data(text.replacingOccurrences(of:"R002",with:"R003").utf8),rows:rows,into:&p) }
        let duplicate = text.replacingOccurrences(of:m.id.uuidString,with:"")
        #expect(throws: StudioError.self) { _ = try AvidLog.merge(Data(duplicate.utf8),rows:rows+rows,into:&p) }
        #expect(p.media[0].log?.note == "使用可")
    }
}
