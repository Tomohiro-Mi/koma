import Foundation
import Testing
@testable import KomaCore

@Suite struct RangeEditingTests {
    private func project() -> Project {
        var p = Project(name: "test")
        var media = MediaItem(kind: .video, path: "/test", name: "camera", duration: 5, hasAudio: true)
        media.bin = "B roll"; p.media = [media]
        var a = Clip(content: .media(media.id), start: 0, duration: 60)
        a.setKeyframe(.x, at: 0, value: 0); a.setKeyframe(.x, at: 60, value: 1, easing: .linear)
        var b = Clip(content: .media(media.id), start: 60, duration: 30); b.sourceStart = 0.5
        p.tracks[0].clips = [a, b]
        var voice = Clip(content: .media(media.id), start: 0, duration: 90)
        voice.audio.role = .voice
        p.tracks[2].clips = [voice]
        p.addSubtitles([.init(start: 1, end: 2, text: "発言をひとつ")], preset: "caption")
        p.markers = [Marker(frame: 30), Marker(frame: 60, kind: .chapter), Marker(frame: 89, kind: .beat)]
        return p
    }

    @Test func inOutAndLocks() {
        var p = project()
        var mark = CutSelection(); mark.markOut(29); mark.markIn(29)
        #expect(mark.range(duration: p.duration) == 29..<30)
        mark.markIn(30)
        #expect(mark.range(duration: p.duration) == 30..<90)
        mark.markOut(10)
        #expect(mark.range(duration: p.duration) == 0..<11)
        p.tracks[0].isLocked = true
        let before = p
        let changed = !p.removeTime(15..<25, ripple: true)
        #expect(changed)
        #expect(p == before)
    }

    @Test func deleteSpeechAcrossAllTracks() throws {
        var p = project()
        let changed = p.removeTime(30..<60, ripple: true)
        #expect(changed)
        #expect(p.duration == 60 && p.subtitleCues().isEmpty)
        #expect(p.markers.map(\.frame) == [30, 59])
        #expect(p.tracks[0].clips.map(\.start) == [0, 30])
        let audio = try #require(p.audioTracks.first?.clips.last)
        #expect(audio.start == 30 && audio.sourceStart == 2 && audio.duration == 30)
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).tracks == p.tracks)
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).media.first?.bin == "B roll")
    }
    @Test func liftAndRoll() throws {
        var p = project()
        let b = p.tracks[0].clips[1]
        #expect(p.roll(b.id, by: -30) == -15)
        #expect(p.tracks[0].clips.map(\.duration) == [45, 45])
        #expect(p.clip(b.id)?.sourceStart == 0)
        #expect(p.duration == 90)
        #expect(p.roll(b.id, by: 15) == 15)
        let changed = p.removeTime(15..<30, ripple: false)
        #expect(changed)
        #expect(p.duration == 90 && !p.isMagnetic)
        #expect(p.mainTrack?.clip(at: 16) == nil)
        let c = try #require(p.mainTrack?.clip(at: 30))
        #expect(c.sourceStart == 1)
        #expect(c.value(.x, atLocal: 0) == 0.5)
    }
    @Test func generalTemplatesDoNotRequireAYear() {
        let templates = ProjectTemplates.all.filter { $0.category == "作品づくり" }
        #expect(templates.count == 6)
        for t in templates {
            let o = TemplateOptions(template: t, year: 2039)
            let p = TemplateBuilder.build(t, items: [], options: o) { _, _ in MediaItem(kind: .audio, path: "fake", name: "") }
            let text = p.videoTracks.flatMap(\.clips).compactMap(\.title).flatMap(\.texts).joined()
            #expect(!text.contains("2039") && !text.contains("2040") && !text.contains("2026"), "\(t.id): \(text)")
        }
    }
}
