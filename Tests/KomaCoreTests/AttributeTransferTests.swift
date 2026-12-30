import Foundation
import Testing
@testable import KomaCore

struct AttributeTransferTests {
    @Test func selectedKeysAndEffects() throws {
        var p = Project(name:"Style")
        let id = UUID()
        var s = Clip(content:.media(id),start:0,duration:120,name:"original")
        s.designOffset = 2;s.sourceStart = 7;s.speed = 2
        s.keyframes[AnimProperty.opacity.rawValue] = [Keyframe(time:0,value:0.2),Keyframe(time:119,value:0.9)]
        s.keyframes[AnimProperty.x.rawValue] = [Keyframe(time:60,value:0.3)]
        s.effects = [EffectInstance(type:"grain"),EffectInstance(type:"blur")]
        s.effects[1].keyframes = [Keyframe(time:80,value:0.5)]
        s.audio.volume = 0.1;s.opacity = 0.8
        s.color.exposure = 0.4;s.rig.warp = AnimatedContour()
        s.rig.warp?.record(Contour(),at:3)
        var b = Clip(content:.media(UUID()),start:120,duration:60,name:"target")
        b.designOffset = 0.1
        b.keyframes[AnimProperty.x.rawValue] = [Keyframe(time:12,value:0.99)]
        b.effects = [EffectInstance(type:"existing")]
        p.tracks[0].clips = [s,b]
        var other = b;other.id = UUID()
        p.tracks[1].clips = [other];p.tracks[1].isLocked = true
        let options = AttributeTransfer([.opacity,.effects,.grade,.warp],appendEffects:true,effects:[s.effects[1].id])
        let count = try p.pasteAttributes(options,from:s,onto:[s.id,b.id,other.id])
        #expect(count == 1)
        let c = try #require(p.clip(b.id))
        #expect(c.opacity == 0.8 && c.color.exposure == 0.4 && c.sourceStart == 0 && c.name == b.name)
        #expect(c.audio.volume == b.audio.volume && c.keyframes["x"] == b.keyframes["x"])
        #expect(c.keyframes["opacity"]?.map(\.time) == [0,59])
        #expect(c.effects.map(\.type) == ["existing","blur"])
        #expect(c.effects[1].id != s.effects[1].id)
        #expect(c.effects[1].keyframes?.first?.time == 40)
        #expect(c.rig.warp?.keys.first?.seconds == 0.6)
        #expect(p.tracks[1].clips.first == other)
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).clip(b.id) == c)
    }
    @Test func typeAndAudioPreserveWordsAndSync() throws {
        var s = Clip(content:.title(TitlePresets.spec("caption",["ABC"])),start:45,duration:120)
        var b = Clip(content:.title(TitlePresets.spec("caption",["そのまま"])),start:0,duration:60)
        let index = try #require(s.title?.elements.firstIndex(where:{ $0.kind == .text }))
        s.title?.elements[index].font = "Kefa";s.title?.elements[index].letterEffects = [GlyphAnimation.Preset.card.animation]
        s.audio.patch.routing = .difference;s.audio.patch.stream = 7
        s.audio.fadeIn = 20;s.audio.volume = 0.54
        b.audio.patch.stream = 2;b.audio.patch.offset = -240
        let c = try AttributeTransfer([.type,.letters,.gain,.route]).copy(from:s,to:b,fps:30)
        #expect(c.title?.texts == ["そのまま"] && c.title?.elements[index].font == "Kefa")
        #expect(c.title?.elements[index].animators.first?.duration == 0.3)
        #expect(c.audio.patch.stream == 2 && c.audio.patch.offset == -240 && c.audio.patch.routing == .difference)
        #expect(c.audio.fadeIn == 10 && c.audio.volume == 0.54)
    }
}
