import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct PaperEditTests {
    @Test func textToOrderAndRemovedRanges() async throws {
        let m = try await TimelineTests.source("comments",seconds:4)
        var p = TimelineTests.project([m])
        let c = Clip(content:.media(m.id),start:0,duration:120)
        p.tracks[0].clips = [c]
        let lines = [
            Dialogue(text:"えーと、次に",range:0..<30),
            Dialogue(text:"えーと、",range:30..<45),
            Dialogue(text:"では",range:75..<90),
            Dialogue(text:"ＵＭ。",range:90..<105)
        ]
        try p.insertDialogue(lines,language:"ja")
        let tr = try #require(p.captionTracks.first)
        let labelled = Dialogue.label(p.dialogue(on:tr.id),words:Dialogue.fillers,minimum:24,leave:6)
        #expect(labelled.map(\.kind) == [.speech,.filler,.pause,.speech,.filler])
        #expect(labelled[2].range == 48..<72)
        let full = p.activeSequence
        var edit = p
        edit.tracks[0].isLocked = true
        let locked = edit
        #expect(throws:StudioError.self) { try edit.trimDialogue(labelled.filter { $0.kind != .speech }) }
        #expect(edit == locked)
        edit = p
        let trimmed = try edit.trimDialogue(labelled.filter { $0.kind != .speech })
        #expect(trimmed == 54 && edit.duration == 66)
        #expect(edit.sequences.first(where:{ $0.id == full.id }) == full)
        #expect(edit.captionClips(tr.id).map(\.start) == [0,36])
        #expect(try await TimelineTests.codes(edit,[0,29,30,33,36,50,51,65]) == [0,29,45,72,75,89,105,119])
        var quotes = p
        _ = try quotes.assembleQuotes([lines[2],lines[0]])
        #expect(quotes.duration == 45 && quotes.markers.map(\.frame) == [0,15])
        #expect(try await TimelineTests.codes(quotes,[0,14,15,44]) == [75,89,0,29])
        #expect(quotes.sequences.first(where:{ $0.id == full.id }) == full)
    }
    @Test func timedWordsPreserveSourceTrimAndSpeed() {
        var c = Clip(content:.media(UUID()),start:10,duration:60)
        c.sourceStart = 0.5; c.speed = 2
        let lines = Dialogue.recognize([.init(start:0,end:0.25,text:"outside"),.init(start:0.5,end:1.5,text:"first"),.init(start:2,end:5,text:"tail")],clip:c,fps:30)
        #expect(lines.map(\.range) == [10..<25,33..<70])
    }
}
