import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

/// エージェント向けの操作。作品の中身と、断り方の両方を確かめる
@Suite(.serialized, .timeLimit(.minutes(1))) struct AgentTests {
    static func item(_ name: String, _ kind: MediaKind = .video, seconds: Double = 10) -> MediaItem {
        MediaItem(kind: kind, path: "/none/\(name)", name: name, duration: kind == .photo ? 0 : seconds, width: 1920, height: 1080, fps: 30, hasAudio: kind != .photo)
    }
    /// 3 秒ずつ a b c がメインに並び、b の上に題字が載る
    static func sample() -> Project {
        var p = Project(name: "t")
        p.media = [item("a"), item("b"), item("c"), item("song", .audio, seconds: 60)]
        for i in 0..<3 { var c = Clip(content: .media(p.media[i].id), start: i * 90, duration: 90, name: p.media[i].name); c.sourceStart = 2; p.tracks[0].clips.append(c) }
        p.tracks[1].clips = [Clip(content: .title(TitlePresets.spec("caption", ["元の文字"])), start: 100, duration: 30, name: "元の文字")]
        return p
    }
    static func run(_ ops: [[String: Any]], _ p: Project = sample()) throws -> Project {
        try AgentEdit.apply(AgentBatch(ops: JSONSerialization.data(withJSONObject: ops), media: [:]), to: p).project
    }
    static func failure(_ ops: [[String: Any]], _ p: Project = sample()) -> AgentFailure? {
        do { _ = try run(ops, p); return nil } catch { return error as? AgentFailure }
    }
    static func main(_ p: Project) -> [String] { p.mainTrack!.clips.map { "\($0.name) \($0.start)+\($0.duration)" } }

    @Test func movesAndTrimsWhereAsked() throws {
        let p = Self.sample(), id = p.tracks[0].clips.map(\.id.uuidString)
        #expect(Self.main(try Self.run([["op": "move", "clip": id[0], "to": 6]], p)) == ["b 0+90", "c 90+90", "a 180+90"])
        #expect(Self.main(try Self.run([["op": "move", "clip": id[2], "to": 3]], p)) == ["a 0+90", "c 90+90", "b 180+90"])
        #expect(Self.main(try Self.run([["op": "move", "clip": id[2], "to": 0]], p)) == ["c 0+90", "a 90+90", "b 180+90"])
        let q = try Self.run([["op": "trim", "clip": id[1], "start": 4, "end": "5.5"]], p)
        #expect(Self.main(q) == ["a 0+90", "b 90+45", "c 135+90"])
        #expect(abs(q.tracks[0].clips[1].sourceStart - 3) < 1e-6)
        #expect(Self.main(try Self.run([["op": "trim", "clip": id[1], "duration": "20f"]], p))[1] == "b 90+20")
        let up = try Self.run([["op": "move", "clip": id[2], "to": 0, "track": 1]], p)
        #expect(up.locate(UUID(uuidString: id[2])!)?.track == 1 && Self.main(up).count == 2)
    }

    @Test func timesAndLabels() throws {
        let p = Self.sample(), b = p.tracks[0].clips[1].id.uuidString
        let q = try Self.run([
            ["op": "split", "clip": String(b.prefix(8)).lowercased(), "at": "00:00:04:00", "as": "後半"],
            ["op": "title", "preset": "caption", "text": "あ", "at": "$後半.start", "duration": 1, "as": "字"],
            ["op": "marker", "at": "$字.end", "name": "m"], ["op": "marker", "at": "end", "kind": "chapter"], ["op": "marker", "at": "0:01.5"],
        ], p)
        #expect(Self.main(q) == ["a 0+90", "b 90+30", "b 120+60", "c 180+90"])
        #expect(q.markers.map(\.frame) == [45, 150, 270])
        for bad in ["1:75", "x", "-1", "1:2:3:99", "$無い.start", "nan"] { #expect(Self.failure([["op": "marker", "at": bad]], p) != nil, "\(bad)") }
        #expect(Self.failure([["op": "slip", "clip": b, "by": -1]], p) == nil)
    }

    @Test func setReachesFieldsAndRefusesTheRest() throws {
        let p = Self.sample(), a = p.tracks[0].clips[0].id.uuidString
        func set(_ v: [String: Any]) -> [[String: Any]] { [["op": "set", "clips": [a], "values": v]] }
        let q = try Self.run(set(["color.exposure": 0.25, "audio.volume": 0.5, "borderColor": "#FF0000", "blend": "screen", "transform.scale": 1.2, "isEnabled": false,
                                  "stabilization": ["strength": 0.5, "from": 2, "to": 5]]), p)
        let c = q.tracks[0].clips[0]
        #expect(c.color.exposure == 0.25 && c.audio.volume == 0.5 && c.borderColor == RGBA(1, 0, 0) && c.blend == .screen && c.transform.scale == 1.2 && !c.isEnabled && c.stabilization?.to == 5)
        #expect(try Self.run(set(["stabilization": NSNull()]), q).tracks[0].clips[0].stabilization == nil)
        #expect(Self.failure(set(["color.exposur": 1]), p)?.code == "unknown_field")
        #expect(Self.failure(set(["nothing.here": 1]), p)?.code == "unknown_field")
        #expect(Self.failure(set(["blend": "burn"]), p)?.code == "invalid_value")
        #expect(Self.failure(set(["audio.volume": "大"]), p)?.code == "invalid_value")
        for k in ["start", "duration", "id", "sourceStart", "speed"] { #expect(Self.failure(set([k: 1]), p)?.code == "reserved_field") }
        // 題字の中の色も #RRGGBB で変えられる
        let t = p.tracks[1].clips[0].id.uuidString
        let r = try Self.run([["op": "set", "clips": t, "values": ["content.title._0.elements.0.color": "#00FF00"]]], p)
        #expect(r.tracks[1].clips[0].title?.elements[0].color == RGBA(0, 1, 0))
    }

    @Test func refusesWithoutTouching() throws {
        let p = Self.sample(), a = p.tracks[0].clips[0].id.uuidString
        let late = Self.failure([["op": "rename", "name": "x"], ["op": "split", "clip": a, "at": 99]], p)
        #expect(late?.code == "out_of_range" && late?.op == 1)
        #expect(Self.failure([["op": "explode"]])?.code == "unknown_op")
        #expect(Self.failure([["op": "split", "clip": a, "at": 1, "when": 2]], p)?.code == "unknown_argument")
        #expect(Self.failure([["op": "split", "clip": a]], p)?.code == "missing_argument")
        #expect(Self.failure([["op": "delete", "clips": a, "ripple": 1]], p)?.code == "invalid_argument")
        #expect(Self.failure([["op": "filter", "clips": [a], "id": "nope"]], p)?.code == "unknown_id")
        #expect(Self.failure([["op": "add", "media": "a", "from": 8, "to": 12]], p)?.code == "out_of_range")
        #expect(Self.failure([["op": "transition", "clip": a, "id": "dissolve"]], p)?.code == "wrong_clip")
        #expect(Self.failure([["op": "title", "preset": "caption", "text": ["1", "2", "3", "4", "5", "6"], "at": 0]], p)?.code == "invalid_argument")
        var locked = p; locked.tracks[0].isLocked = true
        for op in [["op": "delete", "clips": [a]], ["op": "trim", "clip": a, "end": 1], ["op": "add", "media": "a"], ["op": "cut_range", "start": 0, "end": 1]] as [[String: Any]] {
            #expect(Self.failure([op], locked)?.code == "locked", "\(op)")
        }
    }

    @Test func everyOperationRuns() throws {
        let p = Self.sample(), ids = p.tracks[0].clips.map(\.id.uuidString), t = p.tracks[1].clips[0].id.uuidString
        let ops: [[String: Any]] = [
            ["op": "add", "media": "a", "from": 1, "to": 2.5, "as": "n"], ["op": "add", "media": "song", "at": 1, "duration": 4, "volume": 0.3, "as": "s"],
            ["op": "title", "preset": "caption", "text": "字", "at": 0], ["op": "subtitles", "cues": [["start": 0, "end": 1, "text": "一"], ["start": 1, "end": 2, "text": "二"]], "language": "ja"],
            ["op": "background", "style": "linear", "color": "#112233", "color2": "#FFFFFF", "at": "end", "duration": 1, "as": "bg"], ["op": "overlay", "id": Catalog.overlays[0].id, "at": 0], ["op": "graphic", "kind": "ring", "at": 0],
            ["op": "adjustment", "at": 0], ["op": "music", "id": "bright"], ["op": "sound", "id": "pop", "at": 2],
            ["op": "split", "clip": ids[0], "at": 1, "as": "x"], ["op": "slip", "clip": "$x", "by": 0.5], ["op": "speed", "clip": "$x", "value": 2],
            ["op": "keep", "clip": ids[1], "ranges": [[2, 2.5], [3, 4]]], ["op": "freeze", "clip": ids[2], "at": "\(ids[2]).start", "duration": 1],
            ["op": "duplicate", "clips": ["$n"], "as": "d"], ["op": "replace", "clip": "$d", "media": "b"], ["op": "detach_audio", "clip": "$d"], ["op": "text", "clip": t, "text": "新しい"],
            ["op": "transition", "clip": "$x", "id": "dissolve"], ["op": "filter", "clips": ["$n"], "id": "clean", "amount": 0.5], ["op": "film", "clips": ["$n"], "id": "portra400"],
            ["op": "effect", "clips": ["$n"], "id": Catalog.effects[0].id, "amount": 0.4], ["op": "keyframe", "clip": "$n", "property": "scale", "at": "$n.start", "value": 1.5, "easing": "linear"],
            ["op": "set", "clips": ["$n"], "values": ["opacity": 0.5]], ["op": "marker", "at": 1], ["op": "remove_marker", "at": 1],
            ["op": "add_track", "kind": "audio", "name": "声"], ["op": "track", "track": "声", "volume": 0.5, "muted": true], ["op": "remove_track", "track": "声"],
            ["op": "trim", "clip": "$bg", "duration": 2], ["op": "move", "clip": "$s", "to": 2], ["op": "cut_range", "start": 0, "end": 0.5], ["op": "delete", "clips": ["$n"]],
            ["op": "canvas", "aspect": "portrait", "fps": "24"], ["op": "rename", "name": "全部"], ["op": "master", "volume": 0.9], ["op": "remove_media", "media": "c"],
        ]
        let done = Set(ops.map { $0["op"] as! String })
        #expect(Set(AgentOperation.all.map(\.name)).subtracting(done) == ["import"])
        let out = try AgentEdit.apply(AgentBatch(ops: JSONSerialization.data(withJSONObject: ops), media: [:]), to: p)
        let steps = try #require(JSONSerialization.jsonObject(with: out.steps) as? [[String: Any]])
        for (o, s) in zip(ops, steps) { #expect((s["notes"] as? [String])?.contains("何も変わりませんでした。") != true, "\(o)") }
        let q = out.project
        #expect(q.name == "全部" && q.settings.height == 1920 && q.fps == 24 && q.clip(UUID(uuidString: t)!)?.title?.texts == ["新しい"])
        #expect(try ProjectFile.decode(ProjectFile.encode(q)).workStamp == q.workStamp)
        let fields = try AgentReport.fields(t, in: q), schema = try AgentReport.schema()
        for v in [AgentReport.project(q), fields, schema] as [Any] { #expect(JSONSerialization.isValidJSONObject(v)) }
        for c in AgentReport.catalogs { let rows = c.rows(); #expect(!rows.isEmpty && JSONSerialization.isValidJSONObject(rows), "\(c.name)") }
    }

    @Test func importsOnceAndReadsFiles() async throws {
        let m = try await TimelineTests.source("agent"), folder = URL(fileURLWithPath: m.path).deletingLastPathComponent()
        let srt = folder.appendingPathComponent("agent.srt")
        try "1\n00:00:00,500 --> 00:00:01,500\nこんにちは\n".write(to: srt, atomically: true, encoding: .utf8)
        func batch(_ s: String) async throws -> AgentBatch { try await AgentEdit.prepare(Data(s.utf8), base: folder) }
        let b = try await batch(#"[{"op":"import","path":"agent.mov"},{"op":"add","path":"agent.mov","duration":1},{"op":"subtitles","srt":"agent.srt"}]"#)
        let p = try AgentEdit.apply(b, to: Project(name: "t")).project
        #expect(p.media.count == 1 && p.duration == 45 && p.tracks.flatMap(\.clips).contains { $0.title?.texts == ["こんにちは"] })
        #expect(try AgentEdit.apply(b, to: p).project.media.count == 1)
        for bad in [#"{"op":"import","path":""}"#, #"{"op":"import","path":"no.mov"}"#, #"{"op":"import","path":"agent.srt"}"#, "[", "[]", "[1]"] {
            await #expect(throws: AgentFailure.self, "\(bad)") { try await batch(bad) }
        }
    }

    @Test func stampIgnoresAnalysis() {
        var p = Self.sample(); let before = p.workStamp
        p.media[0].score = 0.4; p.media[0].focusX = 0.2
        #expect(p.workStamp == before)
        p.masterVolume = 0.5
        #expect(p.workStamp != before)
    }

    @Test func issuesFindEmptyPicture() {
        var p = Self.sample(); p.isMagnetic = false; p.tracks[0].clips.remove(at: 1)
        #expect(AgentReport.issues(p).contains { $0["code"] as? String == "empty_picture" && $0["start"] as? Double == 3 && $0["end"] as? Double == 6 })
        #expect(AgentReport.issues(p).contains { $0["code"] as? String == "missing_media" })
    }

    @Test func socketAnswersOnlyWhileOpen() async throws {
        let url = URL(fileURLWithPath: "/tmp/koma-agent-\(UUID().uuidString.prefix(8)).sock")
        #expect(throws: AgentFailure.self) { try AgentLink.send(.init(.status), to: url) }
        let big = Data(repeating: 0x20, count: 3_000_000)
        let server = try AgentServer(at: url) { r in r.action == .undo ? .init(AgentFailure("no", "だめ", hint: "h")) : .init(big) }
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(throws: AgentFailure.self) { try AgentServer(at: url) { _ in .init(Data()) } }
        try await withThrowingTaskGroup(of: Int.self) { g in
            for _ in 0..<4 { g.addTask { try AgentLink.send(.init(.project), to: url).count } }
            for try await n in g { #expect(n == big.count) }
        }
        #expect(throws: AgentFailure("no", "だめ", hint: "h")) { try AgentLink.send(.init(.undo), to: url) }
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // ソケットでないファイルは消さない
        try Data("x".utf8).write(to: url)
        #expect(throws: AgentFailure.self) { try AgentServer(at: url) { _ in .init(Data()) } }
        #expect(try String(contentsOf: url, encoding: .utf8) == "x")
        try FileManager.default.removeItem(at: url)
    }
}
