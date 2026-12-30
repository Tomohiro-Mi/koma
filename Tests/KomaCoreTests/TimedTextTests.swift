import Foundation
import Testing
@testable import KomaCore

struct TimedTextTests {
    @Test func timedText() throws {
        let input = [SubtitleCue(start:0,end:2.5,text:"月と雨 & ひかり\n二行目"),.init(start:3.5,end:8,text:"水面の光")]
        for f in CaptionFormat.allCases {
            let data = try f.write(input,language:"ja")
            let read = try f.read(data)
            #expect(read == input)
        }
        let vtt = "WEBVTT\n\nNOTE example\n00:00.0 --> 00:00.1\nskip\n\n00:01.000 --> 00:04.000 align:start\n<v 田中>言葉 &lt; A</v>"
        let v = try CaptionFormat.vtt.read(Data(vtt.utf8))
        #expect(v.count == 1 && v[0].speaker == "田中" && v[0].text == "言葉 < A")
        #expect(try CaptionFormat.vtt.read(CaptionFormat.vtt.write(v)) == v)
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttp="http://www.w3.org/ns/ttml#parameter" ttp:frameRate="25">
        <body begin="1s"><div begin="2s"><p begin="2500ms" dur="25f">木<span>立</span><br/>森</p></div></body></tt>
        """
        let cues = try CaptionFormat.ttml.read(Data(ttml.utf8))
        #expect(cues.first?.text == "木立\n森" && cues.first?.start == 5.5 && cues.first?.end == 6.5)
        #expect(throws: StudioError.self) { try CaptionFormat.srt.read(Data("00:00:00 --> 01:00:inf\nnose".utf8)) }
    }
    @Test func editsAndAlternates() throws {
        var p = Project(name:"言語")
        let input = [SubtitleCue(start:1,end:3,text:"山道の風"),.init(start:4,end:8,text:"夜の海")]
        p.addSubtitles(input,preset:"caption",language:"ja")
        let caption = try #require(p.captionTracks.first)
        let id = caption.clips[0].id
        try p.splitCaption(id,frame:60,character:2)
        #expect(p.captionClips(caption.id).map(\.name) == ["山道","の風","夜の海"])
        try p.joinCaption(id)
        #expect(p.captionClips(caption.id).count == 2)
        try p.editCaption(id:id,text:"山道の風",speaker:"宮崎",start:31,end:90)
        try p.styleCaptions(on:caption.id,preset:"captionPlate",language:"ja",shift:2)
        #expect(p.clip(id)?.start == 33 && p.clip(id)?.speaker == "宮崎")
        let stable = p
        #expect(throws:StudioError.self) { try p.editCaption(id:id,text:"a",speaker:"",start:44,end:149) }
        #expect(throws:StudioError.self) { try p.styleCaptions(on:caption.id,preset:"caption",language:"ja",shift:-99) }
        #expect(throws:StudioError.self) { try p.duplicateCaptions(on:caption.id,language:"en",translations:["1"]) }
        #expect(stable == p)
        let en = try p.duplicateCaptions(on:caption.id,language:"en",translations:["Wind","Sea"])
        #expect(p.subtitleCues().map(\.text) == ["Wind","Sea"])
        #expect(p.captions(on:caption.id,includeHidden:true).map(\.text) == input.map(\.text))
        #expect(p.captions(on:en).first?.speaker == "宮崎")
        try p.showCaptions(only:nil)
        #expect(p.subtitleCues().isEmpty)
        try p.showCaptions(only:caption.id)
        #expect(p.subtitleCues().map(\.text) == input.map(\.text))
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).tracks == p.tracks)
    }
    @Test func v2Backup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        var json = try #require(JSONSerialization.jsonObject(with:ProjectFile.encode(Project(name:"2.0"))) as? [String:Any])
        json["formatVersion"] = 2
        let data = try JSONSerialization.data(withJSONObject:json)
        let file = folder.appendingPathComponent("2.koma")
        try data.write(to:file)
        var p = try ProjectFile.load(file)
        #expect(p.formatVersion == 2)
        p.name = "3.0"
        try ProjectFile.save(p,to:file)
        #expect(try ProjectFile.load(file).formatVersion == 3)
        #expect(try Data(contentsOf:folder.appendingPathComponent("Koma 2 バックアップ/2.koma")) == data)
    }
}
