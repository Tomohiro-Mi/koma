import Foundation
import Testing
@testable import KomaCore

private func video(_ seconds: Double = 10, day: Int = 1) -> MediaItem {
    MediaItem(kind: .video, path: "/tmp/\(UUID().uuidString).mov", name: "v", duration: seconds, width: 1920, height: 1080, fps: 30, hasAudio: true,
              createdAt: Date(timeIntervalSince1970: 1_767_200_000 + Double(day) * 86400))
}

private func sample(_ durations: [Int] = [60, 90, 30]) -> Project {
    var p = Project(name: "t")
    for d in durations {
        let m = video()
        p.media.append(m)
        p.tracks[0].clips.append(Clip(content: .media(m.id), start: p.duration, duration: d))
    }
    return p
}

private func isPacked(_ p: Project) -> Bool {
    var cursor = 0
    for c in p.tracks[0].clips { if c.start != cursor || c.duration < 1 { return false }; cursor = c.end }
    return true
}

private func hasNoOverlap(_ p: Project) -> Bool {
    p.tracks.allSatisfy { t in zip(t.clips, t.clips.dropFirst()).allSatisfy { $0.end <= $1.start } }
}

@Suite struct EditingTests {
    @Test func splitKeepsSourceContinuous() {
        var p = sample()
        let id = p.tracks[0].clips[1].id
        let right = p.split(id, at: 100)!
        let a = p.clip(id)!, b = p.clip(right)!
        #expect(a.duration == 40 && b.duration == 50 && b.start == 100)
        #expect(abs(b.sourceStart - 40.0 / 30) < 1e-9)
        #expect(isPacked(p))
    }

    @Test func splitReversedClip() {
        var p = sample([90])
        let id = p.tracks[0].clips[0].id
        p.update(id) { $0.isReversed = true; $0.sourceStart = 2 }
        let before = p.clip(id)!
        let right = p.split(id, at: 30)!
        // 逆再生では前半が素材の後ろ側を使う
        #expect(abs(p.clip(id)!.sourceTime(atLocal: 0, fps: 30) - before.sourceTime(atLocal: 0, fps: 30)) < 1e-9)
        #expect(abs(p.clip(right)!.sourceTime(atLocal: 0, fps: 30) - before.sourceTime(atLocal: 30, fps: 30)) < 1e-9)
        #expect(abs(p.clip(right)!.sourceTime(atLocal: 60, fps: 30) - 2) < 1e-9)
    }

    @Test func splitInterpolatesKeyframes() {
        var p = sample([100])
        let id = p.tracks[0].clips[0].id
        p.update(id) { $0.keyframes["scale"] = [Keyframe(time: 0, value: 1, easing: .linear), Keyframe(time: 100, value: 2, easing: .linear)] }
        let right = p.split(id, at: 50)!
        #expect(abs(p.clip(id)!.value(.scale, atLocal: 50) - 1.5) < 1e-9)
        #expect(abs(p.clip(right)!.value(.scale, atLocal: 0) - 1.5) < 1e-9)
        #expect(abs(p.clip(right)!.value(.scale, atLocal: 50) - 2) < 1e-9)
    }

    @Test func trimIsLimitedByMedia() {
        var p = sample([60, 60])
        let id = p.tracks[0].clips[0].id
        p.trim(id, edge: .trailing, to: 100_000)
        #expect(p.clip(id)!.duration == 300)  // 10 秒の素材を 30fps で使い切る
        p.trim(id, edge: .leading, to: -500)
        #expect(p.clip(id)!.sourceStart == 0 && p.clip(id)!.duration == 300)
        p.trim(id, edge: .leading, to: 100)
        #expect(p.clip(id)!.duration == 200 && abs(p.clip(id)!.sourceStart - 100.0 / 30) < 1e-9)
        #expect(isPacked(p))
    }

    @Test func magneticDeleteMovesAttachedTitle() {
        var p = sample([60, 90, 30])
        let title = Clip(content: .title(TitlePresets.spec("simple")), start: 155, duration: 20)
        p.place(title, onTrack: 1)
        p.delete([p.tracks[0].clips[0].id])
        #expect(isPacked(p))
        #expect(p.clip(title.id)!.start == 95)
    }

    @Test func markersFollowMainButBeatsStay() {
        var p = sample()
        p.markers = [Marker(frame: 70, kind: .chapter), Marker(frame: 160), Marker(frame: 160, kind: .beat)]
        p.delete([p.tracks[0].clips[0].id])
        #expect(p.markers.map(\.frame) == [10, 100, 160])
    }
    @Test func musicStaysWhenMainChanges() {
        var p = sample([60, 90, 30])
        let m = MediaItem(kind: .audio, path: "/tmp/a.m4a", name: "a", duration: 60)
        p.media.append(m)
        var c = Clip(content: .media(m.id), start: 70, duration: 100)
        c.audio.role = .music
        p.place(c, onTrack: 2)
        p.delete([p.tracks[0].clips[0].id])
        #expect(p.clip(c.id)!.start == 70)
    }

    @Test func reorderMain() {
        var p = sample([60, 90, 30])
        let ids = p.tracks[0].clips.map(\.id)
        p.move([ids[2]], by: -100, trackDelta: 0)
        #expect(p.tracks[0].clips.map(\.id) == [ids[0], ids[2], ids[1]])
        p.move([ids[0]], by: 80, trackDelta: 0)
        #expect(p.tracks[0].clips.map(\.id) == [ids[2], ids[1], ids[0]] || p.tracks[0].clips.map(\.id) == [ids[2], ids[0], ids[1]])
        #expect(isPacked(p))
    }

    @Test func overlapGoesToFreeTrack() {
        var p = sample()
        let a = Clip(content: .title(TitlePresets.spec("simple")), start: 10, duration: 50)
        let b = Clip(content: .title(TitlePresets.spec("simple")), start: 30, duration: 50)
        p.place(a, onTrack: 1); p.place(b, onTrack: 1)
        #expect(hasNoOverlap(p))
        #expect(p.locate(a.id)!.track != p.locate(b.id)!.track)
        #expect(p.locate(b.id)!.track != 0)
    }

    @Test func speedKeepsSourceRange() {
        var p = sample([90, 30])
        let id = p.tracks[0].clips[0].id
        p.setSpeed(id, 2)
        #expect(p.clip(id)!.duration == 45)
        #expect(abs(p.clip(id)!.sourceLength(fps: 30) - 3) < 1e-9)
        #expect(isPacked(p))
    }

    @Test func speedCurvesAreMonotonic() {
        for curve in SpeedCurve.allCases {
            var last = -1.0
            for i in 0...200 { let v = curve.progress(Double(i) / 200); #expect(v >= last); last = v }
            #expect(abs(curve.progress(0)) < 1e-9 && abs(curve.progress(1) - 1) < 1e-9)
        }
    }

    @Test func fpsChangeKeepsAdjacency() {
        var p = sample([31, 47, 29, 53])
        p.setFPS(24)
        #expect(isPacked(p))
        p.setFPS(60)
        #expect(isPacked(p))
    }

    @Test func silenceCut() {
        var p = sample([300])
        let id = p.tracks[0].clips[0].id
        p.keepSourceRanges(id, [0.5...2, 4...6, 9...10])
        #expect(p.tracks[0].clips.count == 3 && isPacked(p))
        #expect(p.duration == 45 + 60 + 30)
        let silence = [Float](repeating: 0.001, count: 100), voice = [Float](repeating: 0.5, count: 100)
        #expect(SilenceDetector.voicedRanges(levels: silence + voice + silence + voice, rate: 100).count == 2)
    }

    @Test func beatSnap() {
        var p = sample([50, 70, 40])
        let beats = Array(stride(from: 0, through: 600, by: 15))
        p.snapCutsToBeats(beats)
        #expect(isPacked(p))
        #expect(p.tracks[0].clips.allSatisfy { $0.end % 15 == 0 })
    }

    /// 乱数で編集を繰り返しても、並びと素材の範囲が壊れないこと
    @Test func randomEditsKeepInvariants() {
        var rng = SeededRandom(42)
        var p = sample([60, 90, 30, 120, 45])
        for step in 0..<600 {
            let clips = p.tracks.flatMap(\.clips)
            guard let c = clips.randomElement(using: &rng) else { break }
            switch Int(rng.unit() * 8) {
            case 0: p.split(c.id, at: c.start + Int(rng.unit() * Double(c.duration)))
            case 1: p.trim(c.id, edge: .leading, to: c.start + Int(rng.range(-60, 60)))
            case 2: p.trim(c.id, edge: .trailing, to: c.end + Int(rng.range(-60, 60)))
            case 3: p.move([c.id], by: Int(rng.range(-200, 200)), trackDelta: Int(rng.range(-1.9, 1.9)))
            case 4: if clips.count > 6 { p.delete([c.id], ripple: rng.unit() < 0.5) }
            case 5: if clips.count < 30 { p.duplicate([c.id]) }
            case 6: p.setSpeed(c.id, rng.range(0.3, 3))
            default: p.place(Clip(content: .title(TitlePresets.spec("simple")), start: Int(rng.range(0, 400)), duration: 30), onTrack: 1)
            }
            #expect(isPacked(p), "step \(step)")
            #expect(hasNoOverlap(p), "step \(step)")
            for clip in p.tracks.flatMap(\.clips) {
                #expect(clip.start >= 0 && clip.duration >= 1)
                if let item = p.mediaItem(for: clip) {
                    #expect(clip.sourceStart >= -1e-6 && clip.sourceStart + clip.sourceLength(fps: 30) <= item.duration + 0.08, "step \(step)")
                }
            }
        }
    }
}

@Suite struct FileTests {
    @Test func roundTrip() throws {
        var p = sample()
        p.place(Clip(content: .title(TitlePresets.spec("yearBig")), start: 0, duration: 60), onTrack: 1)
        p.update(p.tracks[0].clips[0].id) { $0.setKeyframe(.scale, at: 3, value: 2); $0.effects = [EffectInstance(type: "blur")]; $0.transition = TransitionSpec(type: "dissolve", duration: 10) }
        let q = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(q.tracks == p.tracks && q.media.map(\.id) == p.media.map(\.id) && q.settings == p.settings)
    }

    @Test func missingKeysUseDefaults() throws {
        let p = sample([60])
        var root = try JSONSerialization.jsonObject(with: ProjectFile.encode(p)) as! [String: Any]
        var tracks = root["tracks"] as! [[String: Any]]
        var clip = (tracks[0]["clips"] as! [[String: Any]])[0]
        for k in ["motion", "mask", "color", "speedCurve", "lutAmount", "keyframes"] { clip[k] = nil }
        tracks[0]["clips"] = [clip]
        root["tracks"] = tracks; root["masterVolume"] = nil
        let q = try ProjectFile.decode(JSONSerialization.data(withJSONObject: root))
        #expect(q.tracks[0].clips[0] == p.tracks[0].clips[0])
    }

    @Test func rejectsGarbage() {
        #expect(throws: ProjectFile.LoadError.self) { try ProjectFile.decode(Data("hello".utf8)) }
        #expect(throws: ProjectFile.LoadError.self) { try ProjectFile.decode(Data("{\"formatVersion\": 99}".utf8)) }
    }

    @Test func subRip() {
        let cues = SubRip.parse("1\r\n00:00:01,500 --> 00:00:03,000\r\nこんにちは\r\n世界\r\n\r\n2\r\n00:01:00.000 --> 00:01:02.250\r\n<i>two</i>\r\n")
        #expect(cues == [SubtitleCue(start: 1.5, end: 3, text: "こんにちは\n世界"), SubtitleCue(start: 60, end: 62.25, text: "two")])
        #expect(SubRip.parse(SubRip.format(cues)) == cues)
        #expect(SubRip.wrap("今日は朝から海まで歩いて、とても楽しい一日でした").contains("\n"))
    }
}
