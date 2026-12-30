import Foundation
import Testing
@testable import KomaCore

@Suite struct ProductionTests {
    static let play = """
    Title: 夜の海

    ○ 居間（夜）
    　窓の外は雨。
    太郎「きょうは、もう帰らないと思っていた」
    花子（笑って）「まさか。傘を忘れただけよ」

    ○12A 海辺・早朝
    花子：波の音、聞こえる？
    """
    @Test func japaneseScript() {
        let s = Screenplay.parse(Self.play)
        #expect(s.title == "夜の海")
        #expect(s.scenes.map(\.number) == ["1","12A"],"\(s.scenes.map(\.number))")
        #expect(s.scenes[0].heading == "居間（夜）" && s.scenes[1].heading == "海辺・早朝")
        #expect(s.scenes[0].dialogue.map(\.speaker) == ["太郎","花子"])
        #expect(s.scenes[0].dialogue[1].text == "まさか。傘を忘れただけよ")
        #expect(s.scenes[1].dialogue.first?.text == "波の音、聞こえる？")
        #expect(s.scenes[0].lines.first?.kind == .action)
    }
    @Test func fountainAndFinalDraft() throws {
        let f = Screenplay.parse("""
        INT. HOUSE - NIGHT #4B#

        Rain on the window.

        TARO (V.O.)
        (quietly)
        I thought you had gone.

        @McHana
        I only forgot my umbrella.

        EXT. BEACH - DAWN
        """)
        #expect(f.scenes.count == 2 && f.scenes[0].number == "4B" && f.scenes[0].heading == "INT. HOUSE - NIGHT")
        #expect(f.scenes[0].dialogue.map(\.speaker) == ["TARO","McHana"])
        #expect(f.scenes[0].dialogue[0].text == "I thought you had gone.")
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><FinalDraft><Content><Paragraph Number="7" Type="Scene Heading"><Text>INT. CAR</Text></Paragraph>
        <Paragraph Type="Character"><Text>TARO (O.S.)</Text></Paragraph><Paragraph Type="Dialogue"><Text>Drive </Text><Text>on.</Text></Paragraph></Content>
        <TitlePage><Content><Paragraph Type="Action"><Text>無視</Text></Paragraph></Content></TitlePage></FinalDraft>
        """
        let d = try Screenplay.read(Data(xml.utf8),extension:"fdx")
        #expect(d.scenes.count == 1 && d.scenes[0].number == "7" && d.scenes[0].dialogue.first?.text == "Drive on." && d.scenes[0].dialogue.first?.speaker == "TARO")
        #expect(throws:(any Error).self) { try Screenplay.read(Data("ただの文章です。".utf8),extension:"txt") }
    }
    @Test func takesFollowTheScript() throws {
        var p = Project(name:"t",settings:.init(fps:.film))
        var s = Screenplay.parse(Self.play)
        let a = MediaItem(kind:.video,path:"/a.mov",name:"A",duration:30),b = MediaItem(kind:.video,path:"/b.mov",name:"B",duration:30)
        p.media = [a,b]
        // A は最初の台詞だけ正しく、B は両方。関係ない言葉と言い間違いも混ぜる
        let ta = s.attach(a,[.init(start:1,end:2,text:"はい、よーい"),.init(start:3,end:6,text:"今日はもう帰らないと思っていた"),.init(start:7,end:9,text:"カット")])
        let tb = s.attach(b,[.init(start:2,end:5,text:"きょうはもう帰らないとおもってた"),.init(start:5.5,end:8,text:"まさか傘を忘れただけよ")])
        #expect(ta?.scene == s.scenes[0].id && tb?.spans.count == 2)
        let first = s.scenes[0].dialogue[0].id,second = s.scenes[0].dialogue[1].id
        let span = try #require(ta?.span(first))
        #expect(span.start >= 3 && span.start < 3.7 && abs(span.end-6) < 0.3 && span.match > 0.7,"\(span)")
        #expect(ta?.span(second) == nil)
        s.choices[first] = ta?.id
        p.screenplay = s
        let id = try p.assembleScript(scene:s.scenes[0].id)
        #expect(p.activeSequence.id == id)
        let cuts = try #require(p.mainTrack?.clips)
        #expect(cuts.map(\.mediaID) == [a.id,b.id] && cuts[1].start == cuts[0].duration)
        #expect(abs(cuts[1].sourceStart-5.35) < 0.4,"\(cuts[1].sourceStart)")
        // 選び直すと同じ素材が続くので、1 つのクリップになる
        p.screenplay?.choices[first] = tb?.id
        _ = try p.assembleScript(scene:s.scenes[0].id)
        #expect(p.mainTrack?.clips.count == 1)
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).screenplay == p.screenplay)
    }

    static func cut(_ list:[(MediaItem,Int,Int)]) -> Project {
        var p = Project(name:"t",settings:.init(fps:24)),at = 0
        for (m,start,n) in list {
            if p.media(m.id) == nil { p.media.append(m) }
            var c = Clip(content:.media(m.id),start:at,duration:n,name:m.name);c.sourceStart = Double(start)/24
            p.tracks[0].clips.append(c);at += n
        }
        return p
    }
    /// 変更リストどおりに前の版を並べ直すと、今の版と同じ絵になる
    static func replay(_ l:ChangeList,_ old:Project,_ new:Project) -> Bool {
        func frames(_ p:Project) -> [String] { p.mainTrack!.clips.flatMap { c in (0..<c.duration).map { "\(c.name):\(Int((c.sourceStart*24).rounded())+$0)" } } }
        let a = frames(old),b = frames(new);var out = [String](repeating:"?",count:b.count),seen = Set<Int>()
        for e in l.events {
            if let n = e.new { for k in 0..<n.count { out[n.lowerBound+k] = e.old.map { a[$0.lowerBound+k] } ?? b[n.lowerBound+k] } }
            if let o = e.old { for f in o { if !seen.insert(f).inserted { return false } } }
        }
        return out == b && seen.count == a.count
    }
    @Test func changeListReconforms() throws {
        let m = (0..<4).map { MediaItem(kind:.video,path:"/\($0).mov",name:"C\($0)",duration:100) }
        let old = Self.cut([(m[0],0,48),(m[1],24,72),(m[2],0,24)])
        #expect(try ChangeList.compare(old,old).changed.isEmpty)
        // 1 カット目の尻を 8 コマ詰め、間に別の素材を足し、2 カット目の頭を 6 コマ伸ばす
        let new = Self.cut([(m[0],0,40),(m[3],10,20),(m[1],18,78),(m[2],0,24)])
        let l = try ChangeList.compare(old,new)
        #expect(!l.changed.contains { $0.kind == .move } && l.changed.filter { $0.kind == .delete }.map(\.old) == [40..<48],"\(l.events)")
        #expect(l.changed.filter { $0.kind == .insert }.reduce(0,{ $0+$1.count }) == 26)
        #expect(l.trims.contains { $0.tail == -8 && $0.head == 0 } && l.trims.contains { $0.head == 6 })
        #expect(Self.replay(l,old,new))
        // 入れ替え
        let swapped = Self.cut([(m[0],0,48),(m[2],0,24),(m[1],24,72)])
        let s = try ChangeList.compare(old,swapped)
        #expect(s.changed.contains { $0.kind == .move } && !s.changed.contains { $0.kind == .insert || $0.kind == .delete },"\(s.events)")
        #expect(Self.replay(s,old,swapped))
        #expect(ChangeList.feet(33) == "2+01")
        #expect(l.edl(title:"x").contains("OLDCUT") && l.csv.contains("挿入"))
        // 無作為の編集でも、並べ直しが必ず一致する
        var g = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            func any() -> [(MediaItem,Int,Int)] { (0..<Int.random(in:1...7,using:&g)).map { _ in (m.randomElement(using:&g)!,Int.random(in:0...40,using:&g),Int.random(in:1...50,using:&g)) } }
            let a = Self.cut(any()),b = Self.cut(any()),l = try ChangeList.compare(a,b)
            #expect(Self.replay(l,a,b))
        }
    }
    @Test func voiceCuesKeepEveryTake() throws {
        var p = Self.cut([(MediaItem(kind:.video,path:"/0.mov",name:"C0",duration:100),0,240)])
        let id = try p.addVoiceCue(48..<96,character:"太郎",text:"帰らないと")
        let again = try p.addVoiceCue(0..<24,character:"太郎",text:"はい")
        #expect(p.voiceCues?.map(\.id) == [again,id] && p.voiceCues?[1].number.hasSuffix("101") == true && p.voiceCues?[0].number.hasSuffix("102") == true)
        #expect(throws:(any Error).self) { try p.addVoiceCue(200..<999,character:"",text:"") }
        var takes = [VoiceCue.Take]()
        for n in 0..<2 {
            var m = MediaItem(kind:.audio,path:"/v\(n).wav",name:"v\(n)",duration:6);m.hasAudio = true
            p.media.append(m);takes.append(.init(media:m.id,lag:3+Double(n)*0.01))
        }
        p.voiceCues?[1].takes = takes
        try p.placeVoiceTake(id,takes[0].id,replaceOriginal:true)
        try p.placeVoiceTake(id,takes[1].id,replaceOriginal:true)
        let voices = p.tracks.filter { $0.kind == .audio }.flatMap(\.clips)
        #expect(voices.count == 1 && voices[0].range == 48..<96 && abs(voices[0].sourceStart-3.01) < 1e-9)
        #expect(p.voiceCues?[1].chosen == takes[1].id && p.voiceCueSheet.contains("帰らないと"))
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).voiceCues == p.voiceCues)
    }
    @Test func anamorphicShape() {
        var m = MediaItem(kind:.video,path:"/a.mov",name:"a",width:2880,height:2160)
        m.squeeze = 2
        #expect(abs(m.aspect-2880*2/2160.0) < 1e-9 && m.displaySize.width == 5760)
        m.orientation = 6;m.width = 2160;m.height = 2880
        #expect(abs(m.aspect-2160/5760.0) < 1e-9)
    }
}
