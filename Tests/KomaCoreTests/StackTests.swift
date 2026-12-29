import Foundation
@testable import KomaCore
import Testing

@Suite struct StackTests {
    static let t0 = Date(timeIntervalSince1970: 1_780_000_000)
    /// 向きの角度で似ている度合いを決めた特徴
    static func trait(_ angle: Double, sharp: Double = 1, face: Double? = nil) -> PhotoTraits { PhotoTraits(print: [Float(cos(angle)), Float(sin(angle))], sharpness: sharp, face: face) }
    static func photo(_ name: String, _ seconds: Double) -> MediaItem { var m = MediaItem(kind: .photo, path: "/\(name).jpg", name: name, createdAt: t0.addingTimeInterval(seconds)); m.score = 0.5; return m }

    @Test func 続けて撮った似た写真だけを組にする() {
        let a = Self.photo("a", 0), b = Self.photo("b", 3), c = Self.photo("c", 6), d = Self.photo("d", 9), late = Self.photo("late", 86400), copy = Self.photo("copy", 90000)
        let t = [a.id: Self.trait(0), b.id: Self.trait(0.3), c.id: Self.trait(0.1), d.id: Self.trait(1.4), late.id: Self.trait(0.35), copy.id: Self.trait(0.36)]
        // 同じ時の似た3枚は1組、別の絵は入らない。翌日の似た絵とは組にせず、ほぼ同じ絵どうしは時間が離れても組にする
        #expect(PhotoStacks.groups([copy, d, c, b, a, late], t).map(Set.init) == [[a.id, b.id, c.id], [late.id, copy.id]])
    }
    @Test func 少しずつ変わる写真が全部つながらない() {
        let m = (0..<12).map { Self.photo(String(format: "%02d", $0), Double($0) * 4) }
        let t = Dictionary(uniqueKeysWithValues: m.enumerated().map { ($1.id, Self.trait(Double($0) * 0.25)) })
        let g = PhotoStacks.groups(m, t)
        #expect(g.count >= 3 && g.allSatisfy { $0.count <= 4 }, "\(g.map(\.count))")
    }
    @Test func よく撮れた1枚を選び手で選んだものは守る() {
        var items = [Self.photo("a", 0), Self.photo("b", 2), Self.photo("c", 4)]
        var t = [items[0].id: Self.trait(0, sharp: 2, face: 0.4), items[1].id: Self.trait(0.05, sharp: 9, face: 0.7), items[2].id: Self.trait(0.1, sharp: 8, face: 0.3)]
        #expect(PhotoStacks.apply(&items, t) == 1)
        #expect(items.map { $0.isStackTop == true } == [false, true, false] && Set(items.map(\.stackID)).count == 1 && items.filter(\.isStacked).count == 2)
        var p = Project(name: "t"); p.media = items
        p.tracks[0].clips = [Clip(content: .media(items[1].id), start: 0, duration: 30, name: "b"), Clip(content: .media(items[0].id), start: 30, duration: 30, name: "a")]
        // 選び直すと、前の代表を使っていた所だけが入れ替わる
        #expect(p.setStackTop(items[2].id) == 1 && p.tracks[0].clips.map(\.name) == ["c", "a"] && p.tracks[0].clips[0].mediaID == items[2].id)
        // 新しい代表が、前の代表のいた場所に出る
        #expect(p.media.map(\.name) == ["a", "c", "b"])
        let more = Self.photo("d", 5); p.media.append(more); t[more.id] = Self.trait(0.08, sharp: 20, face: 0.9)
        #expect(PhotoStacks.apply(&p.media, t) == 1 && p.media.map { $0.isStackTop == true } == [false, true, false, false] && p.media[3].stackID == p.media[1].stackID)
        // 組から外したものは戻らず、残りが1枚になったら組をやめる
        p.leaveStack(items[2].id); #expect(p.media[1].stackID == nil && p.media.filter { $0.isStackTop == true }.count == 1)
        PhotoStacks.apply(&p.media, t); #expect(p.media[1].stackID == nil && p.media.filter { $0.stackID != nil }.count == 3)
        p.leaveStack(items[0].id); p.leaveStack(items[1].id); #expect(!p.hasStacks)
        p.removeStacks(); #expect(PhotoStacks.apply(&p.media, t) == 1)
    }
    @Test func 組が分かれても番号は重ならない() {
        var items = (0..<4).map { Self.photo("\($0)", Double($0)) }
        PhotoStacks.apply(&items, Dictionary(uniqueKeysWithValues: items.map { ($0.id, Self.trait(0)) }))
        PhotoStacks.apply(&items, [items[0].id: Self.trait(0), items[1].id: Self.trait(0), items[2].id: Self.trait(1.5), items[3].id: Self.trait(1.5)])
        #expect(items[0].stackID == items[1].stackID && items[2].stackID == items[3].stackID && items[0].stackID != items[2].stackID && items.filter { $0.isStackTop == true }.count == 2)
    }
}

@Suite struct VersionTests {
    static func store() -> VersionStore { VersionStore(FileManager.default.temporaryDirectory.appendingPathComponent("koma-versions-\(UUID().uuidString)")) }

    @Test func 間を置いて残し同じ内容は残さない() throws {
        let s = Self.store(); defer { try? FileManager.default.removeItem(at: s.root) }
        var p = FreezeTests.project().0; let t = Date(), file = URL(fileURLWithPath: "/x/一年.koma")
        #expect(try s.add(p, from: file, now: t))
        #expect(try !s.add(p, force: true, now: t.addingTimeInterval(1000)))
        let old = p
        p.tracks[0].clips.removeLast()
        #expect(try !s.add(p, now: t.addingTimeInterval(200)))          // まだ間がない
        #expect(try s.add(p, force: true, now: t.addingTimeInterval(200)))
        p.name = "変えた名前"
        #expect(try s.add(p, now: t.addingTimeInterval(200 + 301)))
        // 裏の解析だけの違いは残さない
        p.media[0].score = 0.9; p.media[0].highlight = 3
        #expect(try !s.add(p, force: true, now: t.addingTimeInterval(2000)))
        let l = s.list(p.id)
        #expect(l.count == 3 && l[0].date > l[1].date && l[1].date > l[2].date)
        #expect(try s.load(l[2]).tracks == old.tracks && s.load(l[0]).name == "変えた名前")
        #expect(s.latest(for: file)?.0.name == "変えた名前" && s.latest(for: URL(fileURLWithPath: "/x/別.koma")) == nil)
        // 壊れた1つがあっても、その前のものを返す
        try Data("x".utf8).write(to: l[0].url); #expect(s.latest(for: file)?.0.name == "t")
    }
    @Test func 古いものほど間引く() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let ages = Array(stride(from: 0.0, to: 100 * 86400, by: 600))
        let all = ages.map { VersionStore.Entry(url: URL(fileURLWithPath: "/\($0)"), date: now.addingTimeInterval(-$0)) }
        let gone = Set(VersionStore.surplus(all, now: now).map(\.id)), kept = all.filter { !gone.contains($0.id) }.map { now.timeIntervalSince($0.date) / 86400 }
        #expect(kept.filter { $0 < 1 }.count == 144)
        #expect((143...146).contains(kept.filter { $0 >= 1 && $0 < 7 }.count) && (82...85).contains(kept.filter { $0 >= 7 }.count) && kept.max()! <= 90)
        // 間引いたあとに、もう一度かけても減り続けない
        let rest = all.filter { !gone.contains($0.id) }; #expect(VersionStore.surplus(rest, now: now).isEmpty)
        // 長く開いていない動画でも、最後の1つは残す
        #expect(VersionStore.surplus([all[ages.count - 1]], now: now).isEmpty)
    }
}

@Suite struct RangeTests {
    @Test func 使う場面だけをずらす() throws {
        var (p, id) = FreezeTests.project()
        let madeSound = p.detachAudio(id), sound = try #require(madeSound)
        p.update(id) { $0.keyframes = ["scale": [Keyframe(time: 5, value: 2)]] }
        let before = p.clip(id)!
        p.slip(id, by: 3.5)
        var want = before; want.sourceStart = 5.5
        #expect(p.clip(id)! == want && p.clip(sound)!.sourceStart == 5.5 && p.tracks[0].clips[1].sourceStart == 0)
        var over = p.clip(id)!; over.id = UUID(); p.tracks[1].clips = [over]
        p.slip(id, by: 1); #expect(p.clip(over.id)!.sourceStart == 5.5 && p.clip(sound)!.sourceStart == 6.5) // 上に重ねた同じ映像は別もの
        p.slip(sound, by: 100); #expect(p.clip(id)!.sourceStart == 18 && p.clip(sound)!.sourceStart == 18) // 素材の終わりで止まる
        p.slip(id, by: -100); #expect(p.clip(id)!.sourceStart == 0)
        p.tracks[0].isLocked = true; p.slip(id, by: 1); #expect(p.clip(id)!.sourceStart == 0)
    }
    @Test func 選んだ範囲を差し替えにも使う() throws {
        var (p, id) = FreezeTests.project()
        var m = MediaItem(kind: .video, path: "/b.mov", name: "b", duration: 30, width: 480, height: 270, fps: 30); m.highlight = 25
        #expect(m.useRange == 0...30 && !m.hasUseRange)
        m.useFrom = 8; m.useTo = 14
        p.replaceMedia(id, with: m); #expect(p.clip(id)!.sourceStart == 8)      // 範囲のほうが長ければ、その頭から
        m.useFrom = 10; m.useTo = 11
        p.replaceMedia(id, with: m); #expect(p.clip(id)!.sourceStart == 9.5)    // 短ければ、まわりを足す
        m.useFrom = 20; m.useTo = 5; #expect(m.useRange == 0...30)
        p.media = p.media.map { var x = $0; x.useFrom = 1; return x }
        p.update(id) { $0.audio.voice = VoiceCare(); $0.audio.level = 1.5 }
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).tracks == p.tracks)
    }
}
