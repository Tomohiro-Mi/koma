import Foundation
import Testing
@testable import KomaCore

@Suite struct FrameRateTests {
    @Test func realAndNominalSpeed() {
        #expect(abs(Double(FrameRate.film) - 24000.0/1001) < 1e-12)
        #expect(FrameRate.film.base == 24 && FrameRate.film != 24 && FrameRate.film < 24)
        #expect(FrameRate(25, ntsc: true) == 25)
        #expect(FrameRate(nearest: 23.98) == .film && FrameRate(nearest: 23.976023976) == .film)
        #expect(FrameRate(nearest: 24) == 24 && FrameRate(nearest: 29.97) == FrameRate(30, ntsc: true) && FrameRate(nearest: 27.4) == nil)
        #expect(FrameRate("24000/1001") == .film && FrameRate("59.94")?.description == "59.94")
    }

    @Test func projectFilesStayReadable() throws {
        let old = #"{"width":1920,"height":1080,"fps":30,"background":\#(String(data: try JSONEncoder().encode(BackgroundSpec(.solid, .black)), encoding: .utf8)!)}"#
        #expect(try JSONDecoder().decode(ProjectSettings.self, from: Data(old.utf8)).fps == 30)
        for rate in FrameRate.choices {
            let data = try JSONEncoder().encode(ProjectSettings(fps: rate))
            #expect(try JSONDecoder().decode(ProjectSettings.self, from: data).fps == rate)
        }
        #expect(String(data: try JSONEncoder().encode([FrameRate.film, 24]), encoding: .utf8) == "[23.976,24]")
    }

    /// 2 時間でも時刻とコマが 1 コマもずれず、番号は 24 刻みで進む
    @Test func twoHoursStayOnTheFrame() {
        let p = Project(name: "長編", settings: .init(fps: .film))
        for f in [0, 1, 23, 24, 86_313, 172_627] { #expect(p.frames(p.seconds(f)) == f) }
        #expect(abs(p.seconds(86_400) - 3603.6) < 1e-9)
        #expect(Timecode.smpte(86_400, fps: .film) == "01:00:00:00")
        #expect(Timecode.parse("02:00:00:00", fps: .film) == 172_800)
        let ntsc = FrameRate(30, ntsc: true)
        #expect(Timecode.smpte(107_892, fps: ntsc, drop: true) == "01:00:00;00")
        #expect(Timecode.smpte(107_892, fps: ntsc) == "00:59:56:12")
    }

    /// 23.976 fps の 1 コマは 48 kHz でちょうど 2002 サンプル
    @Test func soundLinesUpWithPicture() {
        #expect(MixPoint.sample(frame: 1000, fps: .film) == 2_002_000)
        for rate in FrameRate.choices where rate.isNTSC {
            #expect(rate.soundScale * rate.tick % rate.timescale == 0 && rate.soundScale % 48_000 == 0)
            for f in [1, 7, 999, 172_800] {
                let n = f * 48_000 * rate.tick / rate.timescale
                #expect(rate.frames(coveringSamples: n) == f)
                #expect(rate.frame(atSample: n + 1) == f || rate.frame(atSample: n) == f)
            }
        }
    }

    @Test func changingRateKeepsTimeAndStartTimecode() {
        var p = Project(name: "変換", settings: .init(fps: 30))
        p.settings.timecodeOffset = 108_000
        p.tracks[0].clips = [Clip(content: .background(.init(.solid, .black)), start: 0, duration: 3000, name: "A"),
                             Clip(content: .background(.init(.solid, .black)), start: 3000, duration: 3000, name: "B")]
        p.setFPS(.film)
        #expect(p.settings.timecodeOffset == 86_400)
        #expect(p.tracks[0].clips[0].end == p.tracks[0].clips[1].start)
        #expect(abs(p.seconds(p.duration) - 200) < 0.03)
    }

    @Test(arguments: [EditDocument.Format.edl, .otio, .fcpxml]) func interchangeKeepsFilmRate(_ format: EditDocument.Format) throws {
        var p = Project(name: "受け渡し", settings: .init(fps: .film))
        let m = MediaItem(kind: .video, path: "/tmp/A001.mov", name: "A001", duration: 5000, width: 1920, height: 1080, fps: 24000.0/1001, hasAudio: true)
        p.media = [m]
        p.tracks[0].clips = (0..<4).map { i in
            var c = Clip(content: .media(m.id), start: i * 1001, duration: 1001, name: "A001"); c.sourceStart = p.seconds(i * 5000 + 7); return c
        }
        let back = try EditDocument.read(EditDocument(p, format: format).encoded(format), format: format, folder: URL(fileURLWithPath: "/tmp"), fps: .film)
        #expect(back.fps == .film)
        let cuts = back.events.filter { $0.kind == .video }.sorted { $0.start < $1.start }
        #expect(cuts.map(\.start) == [0, 1001, 2002, 3003] && cuts.allSatisfy { $0.duration == 1001 })
        for (i, c) in cuts.enumerated() { #expect(abs(c.source - p.seconds(i * 5000 + 7)) < 0.001) }
    }
}
