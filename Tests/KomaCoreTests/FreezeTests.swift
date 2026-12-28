import Foundation
@testable import KomaCore
import Testing

@Suite struct FreezeTests {
    static func project() -> (Project, UUID) {
        var p = Project(name: "t", settings: ProjectSettings(width: 480, height: 270, fps: 30))
        let m = MediaItem(kind: .video, path: "/a.mov", name: "a", duration: 20, width: 480, height: 270, fps: 30, hasAudio: true)
        p.media = [m]
        var a = Clip(content: .media(m.id), start: 0, duration: 60); a.sourceStart = 2
        let b = Clip(content: .media(m.id), start: 60, duration: 30)
        p.tracks[0].clips = [a, b]
        return (p, a.id)
    }

    @Test func 途中で止めると続きが後ろへずれる() throws {
        var (p, id) = Self.project()
        p.tracks[1].clips = [Clip(content: .title(TitlePresets.all[0].spec), start: 40, duration: 10)]
        let stillMade = p.freeze(id, at: 20); let still = try #require(stillMade)
        let c = p.tracks[0].clips
        #expect(c.map(\.start) == [0, 20, 80, 120] && c.map(\.duration) == [20, 60, 40, 30])
        #expect(c[1].id == still && c[1].isFrozen && c[1].audio.isMuted && abs(c[1].sourceStart - (2 + 20.0 / 30)) < 1e-9)
        #expect(abs(c[2].sourceStart - c[1].sourceStart) < 1e-9)
        #expect(p.tracks[1].clips[0].start == 100) // 上に載せた題字も、同じ場面に付いていく
        let again = p.freeze(still, at: 30); #expect(again == nil)
        // どこまでも伸ばせて、素材の位置は変わらない
        p.trim(still, edge: .trailing, to: 20 + 900); #expect(p.clip(still)!.duration == 900)
        p.trim(still, edge: .leading, to: 40); #expect(p.clip(still)!.duration == 880 && p.clip(still)!.sourceStart == c[1].sourceStart)
        p.setSpeed(still, 4); #expect(p.clip(still)!.duration == 880)
        let secondMade = p.split(still, at: 100); let second = try #require(secondMade); #expect(p.clip(second)!.isFrozen && p.clip(second)!.sourceStart == c[1].sourceStart)
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).tracks == p.tracks)
    }

    @Test func 先頭で止めると出だしの動きを引き継ぐ() throws {
        var (p, id) = Self.project()
        p.update(id) { $0.transition = TransitionSpec(type: "fade", duration: 10); $0.speed = 0.5; $0.isSmooth = true }
        let stillMade = p.freeze(id, at: 0, seconds: 1); let still = try #require(stillMade)
        #expect(p.tracks[0].clips.map(\.id).prefix(2) == [still, id] && p.clip(id)!.transition == nil && p.clip(still)!.transition != nil)
        #expect(p.clip(id)!.start == 30 && p.clip(id)!.duration == 60 && p.clip(id)!.isSmooth && !p.clip(still)!.isSmooth)
    }

    @Test func 逆再生では映っているコマで止まる() throws {
        var (p, id) = Self.project()
        p.update(id) { $0.isReversed = true }
        let stillMade = p.freeze(id, at: 10); let still = try #require(stillMade)
        // 2〜4秒を逆から。10コマ目には 4 − 11/30 秒から始まるコマが映る
        #expect(Int((p.clip(still)!.sourceStart * 30).rounded(.down)) == 109 && !p.clip(still)!.isReversed)
    }

    @Test func キーフレームは止めた時点の値になる() throws {
        var (p, id) = Self.project()
        var e = EffectInstance(type: "blur", amount: 0.8); e.shape(.grow, duration: 60, fps: 30, at: 0)
        p.update(id) { $0.effects = [e]; $0.setKeyframe(.scale, at: 0, value: 1, easing: .linear); $0.setKeyframe(.scale, at: 40, value: 3, easing: .linear) }
        let stillMade = p.freeze(id, at: 20); let still = try #require(stillMade), c = p.clip(still)!
        #expect(c.keyframes.isEmpty && abs(c.transform.scale - 2) < 1e-9 && c.effects[0].keyframes == nil)
        #expect(abs(c.effects[0].amount - 0.8 * 20 / 59) < 1e-9)
        let after = p.tracks[0].clips[2]
        #expect(abs(after.effects[0].amount(atLocal: 0) - c.effects[0].amount) < 1e-9 && abs(after.value(.scale, atLocal: 20) - 3) < 1e-9)
    }

    @Test func エフェクトの強さが時間で変わる() {
        for s in EffectShape.allCases {
            var e = EffectInstance(type: "glitch", amount: 0.6)
            e.shape(s, duration: 90, fps: 30, at: 45)
            let v = (0..<90).map { e.amount(atLocal: Double($0)) }
            #expect(abs(v.max()! - 0.6) < 1e-9 && v.min()! >= 0 && e.peak == 0.6, "\(s)")
            switch s {
            case .steady: #expect(!e.isAnimated && v.allSatisfy { $0 == 0.6 })
            case .grow: #expect(v[0] == 0 && v[89] == 0.6)
            case .shrink: #expect(v[0] == 0.6 && v[89] == 0)
            case .opening: #expect(v[0] == 0.6 && v[30] == 0 && v[89] == 0)
            case .closing: #expect(v[0] == 0 && v[59] == 0 && v[89] == 0.6)
            case .moment: #expect(v[45] == 0.6 && v[30] == 0 && v[70] == 0)
            }
        }
        // 1コマしかないクリップでも壊れない
        for s in EffectShape.allCases { for at in [0, 1] { var e = EffectInstance(type: "blur"); e.shape(s, duration: at + 1, fps: 30, at: at); #expect(zip(e.keyframes ?? [], (e.keyframes ?? []).dropFirst()).allSatisfy { $0.time < $1.time }) } }
        var e = EffectInstance(type: "blur", amount: 0.3); e.setKeyframe(at: 5, value: 0.9); e.removeKeyframe(at: 5)
        #expect(!e.isAnimated && e.amount == 0.9)
    }

    @Test func 分割と頭出しでエフェクトの変化がずれない() throws {
        var (p, id) = Self.project()
        var e = EffectInstance(type: "blur", amount: 1); e.shape(.grow, duration: 60, fps: 30, at: 0)
        p.update(id) { $0.effects = [e] }
        let want = { (f: Int) in Double(f) / 59 }
        let bMade = p.split(id, at: 25); let b = try #require(bMade)
        #expect(abs(p.clip(id)!.effects[0].amount(atLocal: 24) - want(24)) < 1e-9 && abs(p.clip(b)!.effects[0].amount(atLocal: 10) - want(35)) < 1e-9)
        p.trim(b, edge: .leading, to: 30)
        #expect(abs(p.clip(b)!.effects[0].amount(atLocal: 0) - want(30)) < 1e-9)
        p.setFPS(60); #expect(abs(p.clip(b)!.effects[0].amount(atLocal: 0) - want(30)) < 1e-9)
    }

    @Test func 以前のファイルも開ける() throws {
        let (p, id) = Self.project()
        var root = try JSONSerialization.jsonObject(with: ProjectFile.encode(p)) as! [String: Any]
        root["tracks"] = (root["tracks"] as! [[String: Any]]).map { t in
            var t = t
            t["clips"] = (t["clips"] as! [[String: Any]]).map { var c = $0; for k in ["isFrozen", "isSmooth", "stabilization"] { c[k] = nil }; c["effects"] = [["id": UUID().uuidString, "type": "blur", "amount": 0.4, "speed": 0.5, "isEnabled": true]]; return c }
            return t
        }
        let q = try ProjectFile.decode(JSONSerialization.data(withJSONObject: root)), c = try #require(q.clip(id))
        #expect(!c.isFrozen && !c.isSmooth && c.stabilization == nil && c.effects[0].amount(atLocal: 9) == 0.4)
    }
}
