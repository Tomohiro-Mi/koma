import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct TypographyTests {
    let size = CGSize(width:640,height:360)
    func pixels(_ element:TitleElement,_ time:Double,beat:Double = 0) throws -> [UInt8] {
        let c = LetterClock(time:time,duration:4,fps:30,beat:beat)
        let im = try #require(TitleRenderer.shared.image(TitleSpec(elements:[element]),size:size,time:time,duration:4,clock:c))
        var x = [UInt8](repeating:0,count:640*360*4)
        FrameRenderer.shared.context.render(im,toBitmap:&x,rowBytes:640*4,bounds:CGRect(origin:.zero,size:size),format:.RGBA8,colorSpace:ColorSpaces.srgb)
        return x
    }
    @Test func rangesAndAnimation() throws {
        let r = TitleRenderer.shared
        var e = TitleElement.text("晴天と  Koma\n帰り道",font:"HiraginoSans-W6",size:0.14)
        var a = GlyphAnimation.Preset.byWord.animation
        a.mode = .fixed;a.first = 3;a.last = 3;a.color = RGBA(1,0,0);a.opacity = 1;a.dy = 0
        e.animators = [a]
        let l = r.layout(e.text,e,size:36,limit:600)
        let groups = try #require(l.spelling)
        let western = groups.addresses[0][5...8]
        #expect(Set(western.map(\.word)).count == 1)
        #expect(groups.counts.character == e.text.count-1 && groups.counts.ink == e.text.count-3)
        #expect(groups.counts.line == 2)
        let address = TitleRenderer.Spelling(lines:["X👩🏾‍🚀e\u{301}Y"],spans:[])
        #expect(address.counts.character == 4 && address.counts.ink == 4)
        #expect(address.addresses[0].last?.character == 3)
        #expect(address.addresses[0].filter({$0.character == 1}).count == "👩🏾‍🚀".utf16.count)
        let moves = r.glyphTransforms(e,layout:l,clock:LetterClock(time:0,duration:4),letters:nil)
        for move in moves {
            let g = try #require(l.glyphs[move.index].source)
            #expect((move.color != nil) == (g.address.word == 2))
        }
        var span = TypeSpan("Georgia-Bold")
        span.first = 6;span.last = 9;span.color = RGBA(0,1,0);span.size = 1.2
        e.animators = [];e.typeSpans = [span]
        let rich = try pixels(e,0)
        let painted = stride(from:0,to:rich.count,by:4).filter { rich[$0+1] > 200 && rich[$0] < 20 }
        #expect(painted.count > 350)
        e.isVertical = true
        let vertical = try pixels(e,0)
        #expect(rich != vertical && vertical.contains { $0 > 225 })
        e.isVertical = false;e.animators = [GlyphAnimation.Preset.card.animation]
        let first = try pixels(e,0)
        #expect(!first.contains { $0 > 0 })
        let middle = try pixels(e,0.55)
        let last = try pixels(e,2)
        #expect(first != middle && middle != last)
        #expect(try pixels(e,0.55) == middle)
        e.animators = [GlyphAnimation.Preset.rhythm.animation]
        #expect(try pixels(e,1,beat:1) != pixels(e,1,beat:0))
    }
    @Test func variableGlyphs() throws {
        let font = try #require(["KefaIII-Light","STIXTwoText","Skia"].first { !VariableType.axes($0).isEmpty })
        let axis = try #require(VariableType.axes(font).first)
        var e = TitleElement.text("Koma",font:font,size:0.29)
        var a = GlyphAnimation.Preset.weight.animation
        a.frequency = 1;a.stagger = 0;a.axis = axis;a.axisValue = axis.base == axis.upper ? axis.lower : axis.upper
        e.animators = [a]
        let rest = try pixels(e,0),peak = try pixels(e,0.5)
        let diff = zip(rest,peak).reduce(0) { $0+($1.0 == $1.1 ? 0:1) }
        #expect(diff > 1000)
        #expect(try pixels(e,1) == rest)
        let renderer = TitleRenderer.shared
        let l = renderer.layout(e.text,e,size:90,limit:560)
        let frames = renderer.glyphTransforms(e,layout:l,clock:LetterClock(time:0.5,duration:1),letters:nil)
        if font == "KefaIII-Light" {
            #expect(frames[0].matrix.columns.3.x < -1 && frames[3].matrix.columns.3.x > 1)
            e.animators[0].fixedMetrics = true
            #expect(try pixels(e,0.5) != peak)
        }
        print("Koma: variable font",font,axis.name,axis.base,a.axisValue,diff)
    }
    @Test func selectorsCutsAndArchive() throws {
        var a = GlyphAnimation.Preset.blank.animation
        a.mode = .formula;a.formula = "if(index<3,1,0)"
        try a.validate()
        let rule = GlyphSelector(a,count:5,time:0,duration:1,fps:30)
        #expect((0..<5).map { rule.strength($0) } == [1,1,0,0,0])
        a.mode = .fixed;a.last = 1
        a.setKey(.init(0,amount:1,offset:0),at:0,record:true)
        a.setKey(.init(1,amount:0.5,offset:4),at:1,record:true)
        let shifted = GlyphSelector(a,count:5,time:0.5,duration:2,fps:30)
        #expect((0..<5).map { shifted.strength($0) } == [0,0,0.75,0,0])
        var e = TitleElement.text("Koma!",font:"Helvetica-Bold",size:0.16)
        a.color = .white;a.dy = 0.6;e.animators = [a,GlyphAnimation.Preset.sway.animation]
        let c = Clip(content:.title(TitleSpec(elements:[e])),start:0,duration:90)
        var p = TimelineTests.project([]);p.tracks[0].clips = [c]
        let before = RenderPlan(p)
        let split = p.split(c.id,at:12)
        let segment = try #require(split)
        let saved = try ProjectFile.decode(ProjectFile.encode(p))
        let second = try #require(saved.clip(segment))
        #expect(second.designTime(0,fps:30) == 0.4)
        let r = FrameRenderer.shared
        let a1 = try #require(r.rawLayer(c,before,18,size,{_ in nil}))
        let a2 = try #require(r.rawLayer(second,RenderPlan(saved),18,size,{_ in nil}))
        let p1 = r.context.pngRepresentation(of:a1,format:.RGBA8,colorSpace:ColorSpaces.srgb)
        let p2 = r.context.pngRepresentation(of:a2,format:.RGBA8,colorSpace:ColorSpaces.srgb)
        #expect(p1 != nil && p1 == p2)
        e.animators[0].mode = .formula;e.animators[0].formula = "bad(time)"
        #expect(throws:StudioError.self) { try e.validateTypography() }
    }
}
