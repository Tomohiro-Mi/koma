import Foundation
import Testing
@testable import KomaCore

/// 一年分のまばらな素材
private func year(_ count: Int) -> [MediaItem] {
    var rng = SeededRandom(7)
    return (0..<count).map { i in
        let isVideo = rng.unit() < 0.35
        let portrait = rng.unit() < 0.4
        var m = MediaItem(kind: isVideo ? .video : .photo, path: "/tmp/\(i)", name: "IMG_\(i)", duration: isVideo ? rng.range(0.6, 25) : 0,
                          width: portrait ? 3024 : 4032, height: portrait ? 4032 : 3024, fps: 30, hasAudio: isVideo,
                          createdAt: Date(timeIntervalSince1970: 1_767_193_200 + rng.unit() * 364 * 86400))
        m.score = rng.unit()
        return m
    }
}

private func fakeMusic(_ s: MusicStyle, _ d: Double) -> MediaItem { MediaItem(kind: .audio, path: "/tmp/bgm.m4a", name: s.name, duration: d) }

@Suite struct TemplateTests {
    @Test(arguments: ProjectTemplates.all.map(\.id), [0, 1, 7, 60, 400])
    func everyTemplateBuildsCleanTimeline(id: String, count: Int) {
        let t = ProjectTemplates.template(id)!
        var o = TemplateOptions(template: t)
        o.originalVolume = 0.4
        let items = year(count)
        let p = TemplateBuilder.build(t, items: items, options: o, renderMusic: fakeMusic)
        var cursor = 0
        for c in p.tracks[0].clips { #expect(c.start == cursor && c.duration > 0); cursor = c.end }
        for track in p.tracks { for (a, b) in zip(track.clips, track.clips.dropFirst()) { #expect(a.end <= b.start) } }
        // 最後に消えていく先の色が、締めの背景とそろっていること
        if p.tracks[0].clips.last?.animOut?.type == "fade" { #expect(p.settings.background == BackgroundSpec(.solid, .black)) }
        #expect(p.duration == cursor, "題字や飾りが本編からはみ出している")
        for c in p.tracks.flatMap(\.clips) {
            if let item = p.mediaItem(for: c), item.kind == .video {
                #expect(c.sourceStart >= 0 && c.sourceStart + c.sourceLength(fps: p.fps) <= item.duration + 0.05)
            }
            if let id = c.mediaID { #expect(p.media(id) != nil) }
            if case .title(let s) = c.content { #expect(!s.texts.contains { $0.contains("{year}") || $0.contains("{next}") }) }
            if let tr = c.transition { #expect(Catalog.transition(tr.type) != nil) }
            for e in c.effects { #expect(Catalog.effect(e.type) != nil) }
        }
        if o.targetSeconds > 0, count >= 60 { #expect(abs(p.seconds(p.duration) - o.targetSeconds) < o.targetSeconds * 0.4, "\(p.seconds(p.duration)) 秒") }
    }

    @Test func cutsLandOnBeats() {
        let t = ProjectTemplates.template("yearBeat")!
        var o = TemplateOptions(template: t)
        var song = MediaItem(kind: .audio, path: "/tmp/s.mp3", name: "s", duration: 200)
        song.beatMap = BeatMap(bpm: 97, beats: (0..<320).map { 0.42 + Double($0) * 60 / 97 }, downbeatOffset: 2)
        o.music = .file(song)
        let p = TemplateBuilder.build(t, items: year(120), options: o, renderMusic: fakeMusic)
        let beats = Set(song.beatMap!.beats.map { Int(($0 * 30).rounded()) })
        for c in p.tracks[0].clips.dropFirst() { #expect(beats.contains(c.start)) }
    }

    @Test func themesReferToExistingParts() {
        for t in Themes.all {
            for id in [t.opening, t.month, t.chapter, t.date, t.caption, t.ending] { #expect(TitlePresets.preset(id) != nil, "\(t.id): \(id)") }
            for id in t.transitions { #expect(Catalog.transition(id) != nil, "\(t.id): \(id)") }
            for o in t.overlays { #expect(Catalog.overlay(o.type) != nil) }
            if let f = t.filter { #expect(Filters.preset(f) != nil) }
            #expect(Music.style(t.music) != nil)
        }
        for t in ProjectTemplates.all { #expect(Themes.all.contains { $0.id == t.themeID } && Music.style(t.musicID) != nil) }
    }

    @Test func catalogIDsAreUnique() {
        for list in [Catalog.transitions, Catalog.effects, Catalog.overlays, Catalog.textAnim, Catalog.animLoop, SoundEffects.all] { #expect(Set(list.map(\.id)).count == list.count) }
        #expect(Set(Filters.all.map(\.id)).count == Filters.all.count)
        #expect(Set(TitlePresets.all.map(\.id)).count == TitlePresets.all.count)
        #expect(Set(ProjectTemplates.all.map(\.id)).count == ProjectTemplates.all.count)
        let animations = Set(Catalog.textAnim.map(\.id)), loops = Set(Catalog.animLoop.map(\.id))
        for p in TitlePresets.all { for e in p.spec.elements {
            if let a = e.animIn { #expect(animations.contains(a.type), "\(p.id) \(a.type)") }
            if let a = e.animLoop { #expect(loops.contains(a.type)) }
        } }
    }
}

@Suite struct AudioTests {
    @Test func planMatchesLength() {
        for style in Music.styles { for d in [12.0, 30, 61, 183] {
            let plan = MusicPlan(bpm: style.bpm, duration: d)
            #expect(plan.energy.count == plan.bars)
            #expect(abs(plan.finale + MusicPlan.tail - d) <= plan.bar / 2 + 0.01 || d < 15)
        } }
    }

    @Test(arguments: Music.styles.map(\.id))
    func detectsTempoOfOwnMusic(id: String) {
        let style = Music.style(id)!
        let buffer = Music.render(style, duration: 40)
        #expect(!buffer.l.contains { !$0.isFinite })
        let peak = buffer.l.map(abs).max()!
        #expect(peak > 0.3 && peak <= 0.95)
        let map = BeatDetector.detect(samples: buffer.l, sampleRate: StereoBuffer.rate)
        #expect(map != nil)
        let ratio = (map?.bpm ?? 0) / style.bpm
        #expect([0.5, 1, 2].contains { abs(ratio - $0) < 0.02 }, "\(id): \(map?.bpm ?? 0) / \(style.bpm)")
        if abs(ratio - 1) < 0.02, let map {
            // 拍の位置のずれ
            // 裏拍が主役の曲では半拍ずれを許す（アプリ側に半拍ずらす操作がある）
            let unit = 60 / style.bpm / (id == "funk" ? 2 : 1)
            let errors = map.beats.map { b in abs(b / unit - (b / unit).rounded()) * unit }
            #expect(errors.reduce(0, +) / Double(errors.count) < 0.03, "\(id): 平均 \(errors.reduce(0, +) / Double(errors.count)) 秒")
        }
    }

    @Test func soundEffectsRender() {
        for e in SoundEffects.all { let b = SoundEffects.render(e.id); #expect(b != nil && b!.l.allSatisfy(\.isFinite) && (b!.l.map(abs).max() ?? 0) > 0.1, "\(e.id)") }
    }
}
