import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct BeatPatternTests {
    @Test func saveReloadAndRenderUserSteps() async throws {
        var grid = BeatPattern()
        #expect(grid.isEmpty)
        grid.bpm = 120; grid.swing = 0.25; grid.loops = 2
        grid.lanes[0].steps[1] = 80
        #expect(abs(grid.stepTime(1) - 0.15625) < 1e-9)
        #expect(grid.step(at: 0.14) == 0 && grid.step(at: 0.16) == 1)
        let m = try BuiltInAudio.pattern(grid)
        #expect(BuiltInAudio.pattern(in: m.path) == grid)
        #expect(m.duration == 4 && m.beatMap?.bpm == 120)
        #expect(try BuiltInAudio.pattern(grid).path == m.path)
        let url = try BuiltInAudio.file(m.path)
        #expect(url.lastPathComponent.utf8.count < 64)
        let file = try AVAudioFile(forReading: url)
        #expect(file.length == 44100*4)
        var p = Project(name: "beat")
        let id = try p.installPattern(grid, at: 15, markers: true)
        #expect(p.beatFrames == [15, 30, 45, 60, 75, 90, 105, 120])
        #expect(p.clip(id)?.audio.role == .music)
        let roundtrip = try ProjectFile.decode(ProjectFile.encode(p))
        let s = try await Exporter.mixdown(roundtrip)
        #expect(s.count >= 420000)
        func energy(_ t: Double) -> Float {
            let f = Int(t*48000*2)
            return s.dropFirst(f).prefix(4800).map(abs).max() ?? 0
        }
        #expect(energy(0.52) < 0.001)
        #expect(energy(0.68) > 0.06 && energy(2.68) > 0.06)
        let data = try grid.midi()
        let seq = AVAudioSequencer()
        try seq.load(from: data, options: .smf_ChannelsToTracks)
        #expect(!seq.tracks.isEmpty)
        #expect(abs(seq.seconds(forBeats: 8) - 4) < 0.01)
    }

    @Test func fitAtVideoEndUsesCompleteBarsButDoesNotAddBlackFrames() throws {
        var grid = BeatPattern(), p = StudioDemo.make()
        grid.lanes[0].steps[0] = 101
        let length = p.duration, start = 11
        let id = try p.installPattern(grid, at: start, markers: true, fitToPicture: true)
        let c = try #require(p.clip(id))
        #expect(c.end == length && p.duration == length)
        #expect(c.audio.fadeOut > 0 && c.audio.fadeOut <= c.duration)
        #expect(p.mediaItem(for: c)?.duration == 10)
        #expect(p.beatFrames.first == start && p.beatFrames.allSatisfy { $0 < length })
        grid.bpm = 137
        try p.installPattern(grid, at: 0, replacing: id, fitToPicture: true)
        #expect(p.clip(id)?.end == length && p.clip(id)?.start == start)
        let adjusted = try p.patternFit(grid, at: start)
        #expect(adjusted.pattern.loops == 5 && adjusted.frames == length-start)
        let seq = AVAudioSequencer()
        try seq.load(from: adjusted.pattern.midi(), options: .smf_ChannelsToTracks)
        #expect(abs(seq.seconds(forBeats: 20) - 1200.0 / 137.0) < 0.001)
        let saved = p
        #expect(throws: PatternError.noPicture) { try p.installPattern(grid, at: length, fitToPicture: true) }
        #expect(p == saved)
        p.tracks[0].clips[2].duration = 5000
        let long = p
        #expect(throws: PatternError.tooLong) { try p.installPattern(grid, at: start, fitToPicture: true) }
        #expect(p == long)
    }

    @Test func changingOnePartKeepsTheOther() throws {
        var p = Project(name: "edit"), grid = BeatPattern()
        grid.lanes[2].steps[0] = 72
        let first = try p.installPattern(grid, at: 0)
        let split = p.split(first, at: 30)
        let second = try #require(split)
        let original = try #require(p.clip(first))
        grid.lanes[2].steps[0] = 125
        try p.installPattern(grid, at: 0, replacing: second, keepTrim: true)
        #expect(p.clip(first) == original)
        #expect(p.clip(second)?.sourceStart == 1 && p.clip(second)?.duration == 30)
        #expect(p.media.count == 2 && p.clip(second)?.mediaID != original.mediaID)
        let before = p
        grid.loops = 4
        #expect(throws: PatternError.collision) { try p.installPattern(grid, at: 0, replacing: first) }
        #expect(p == before)
        grid.bpm = 240; grid.loops = 1
        #expect(throws: PatternError.short) { try p.installPattern(grid, at: 0, replacing: second, keepTrim: true) }
        #expect(p == before)
        p.tracks[p.locate(first)!.track].isLocked = true
        #expect(throws: PatternError.locked) { try p.installPattern(grid, at: 0, replacing: first) }
    }
    @Test func pianoRollUsesTheSelectedPitchInWavesMIDIAndCopies() throws {
        var grid = BeatPattern()
        grid.lanes[5].setNote(69, strength: 100, at: 0)
        #expect(grid.lanes[5].note(at: 0) == 69)
        #expect(grid.lanes[5].note(at: 1) == 60)
        let single = try grid.renderCycle()
        var equivalent = BeatPattern()
        equivalent.lanes[5].pitch = 69; equivalent.lanes[5].steps[0] = 100
        #expect(try single.l == equivalent.renderCycle().l)
        let midi = try grid.midi()
        #expect(midi.range(of: Data([0x95,69,80])) != nil)
        #expect(midi.range(of: Data([0x85,69,0])) != nil)
        grid.copyBar(0, to: 1)
        grid.clearBar(0)
        #expect(grid.lanes[5].note(at: 0) == 60)
        #expect(grid.lanes[5].note(at: 16) == 69)
        #expect(BuiltInAudio.pattern(in: try BuiltInAudio.pattern(grid).path) == grid)
        grid.clearBar(1)
        #expect(grid.lanes[5].notes == nil && grid.isEmpty)
        for lane in grid.lanes.indices {
            for step in 0..<64 { grid.lanes[lane].setNote(96, strength: 127, at: step) }
        }
        let full = try BuiltInAudio.pattern(grid)
        #expect(BuiltInAudio.pattern(in: full.path) == grid)
    }

    @Test func boundsAndEveryInstrument() throws {
        var grid = BeatPattern()
        #expect(BuiltInAudio.pattern(in: "builtin:pattern/broken") == nil)
        grid.bpm = 0
        #expect(throws: (any Error).self) { try BuiltInAudio.pattern(grid) }
        grid.bpm = 180
        grid.lanes[0].steps[3] = 90
        grid.copyBar(0, to: 1); grid.clearBar(0)
        #expect(grid.lanes[0].steps[3] == 0 && grid.lanes[0].steps[19] == 90)
        for s in BeatPattern.Sound.allCases {
            grid.lanes[0].sound = s
            let audio = try grid.renderCycle()
            #expect(audio.l.allSatisfy { $0.isFinite && abs($0) <= 1 })
            #expect(audio.l.map(abs).max() ?? 0 > 0.001)
        }
    }
}
