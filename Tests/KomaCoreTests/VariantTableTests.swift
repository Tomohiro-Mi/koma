import Foundation
import Testing
@testable import KomaCore

@Suite struct VariantTableTests {
    @Test func applyByHeaderAndPreserveAnimation() throws {
        let p = StudioDemo.make()
        let table = VariantTable(p)
        #expect(table.header == ["版名","題字2","物体色1","数列1"])
        let csv = "\u{feff}版名,数列1,物体色1,題字2\r\n朝,\"5, -4, 2.9\",#a0b1C2,\"A, \"\"B\"\"\r\n日本語\"\r\n夕,,,\r\n"
        let edited = try table.importing(csv)
        #expect(edited.rows.count == 2)
        let a = try edited.project(for: edited.rows[0])
        let b = try edited.project(for: edited.rows[1])
        #expect(a.id != b.id && a.id != p.id && a.name == "朝")
        #expect(b.tracks == p.tracks && a.markers == p.markers)
        #expect(table.original.tracks == p.tracks && table.rows.count == 1)
        let clips = a.tracks.flatMap(\.clips)
        #expect(clips.contains { $0.title?.texts.contains("A, \"B\"\n日本語") == true })
        #expect(clips.first(where: { $0.graphic?.kind == .bars })?.graphic?.values == [5,-4,2.9])
        #expect(clips.first(where: { $0.scene != nil })?.scene?.models.first?.tint.hex == "#A0B1C2")
        for c in clips {
            let old = try #require(p.clip(c.id))
            #expect(c.start == old.start && c.duration == old.duration && c.keyframes == old.keyframes)
        }
        #expect(try ProjectFile.decode(ProjectFile.encode(a)).tracks == a.tracks)
    }

    @Test func pastedTSVAndBadgeUseTheSameMapping() throws {
        var p = Project(name: "titles")
        p.tracks[0].clips = [GraphicSpec(.badge).clip(start: 30, duration: 66, fps: 30),
                             GraphicSpec(.line).clip(start: 100, duration: 66, fps: 30)]
        let table = VariantTable(p)
        #expect(table.header == ["版名","文字1","補足1","数列1"])
        let modified = try table.importing("会場 1\t青,空\t受付\t1 2 3\n会場 2\t山\t司会\t\n")
        let p1 = try modified.project(for: modified.rows[0])
        #expect(p1.tracks[0].clips[0].graphic?.primary == "青,空")
        #expect(p1.tracks[0].clips[0].graphic?.secondary == "受付")
        #expect(p1.tracks[0].clips[1].graphic?.values == [1,2,3])
        let p2 = try modified.project(for: modified.rows[1])
        #expect(p2.tracks[0].clips[1] == p.tracks[0].clips[1])
        let smaller = try table.importing("版名,文字1\n企画,新しいラベル")
        #expect(smaller.selected == ["文字1"])
        #expect(try smaller.project(for: smaller.rows[0]).tracks[0].clips[0].graphic?.secondary == "肩書き・所属")
        p.tracks[0].isHidden = true
        #expect(VariantTable(p).fields.isEmpty)
    }

    @Test func rejectIncorrectDataInsteadOfGuessing() throws {
        let table = VariantTable(StudioDemo.make())
        let invalid = [
            "", "版名,題字1", "版名,存在しない列\nX,名前", "版名,題字1,題字1\nX,重複,列",
            "版名,数列1\nx,-1", "版名,数列1\nx,3 NaN", "版名,数列1\nx,3 2e20",
            "版名,数列1\nx,2 x 0", "版名,数列1\nx," + Array(repeating:"1",count:65).joined(separator:" "),
            "版名,物体色1\nx,#ZZ8844", "版名,物体色1\nx,#AABBCCFF", "版名,題字1\nx,余分,列",
            "版名,題字1\nx,\"切れた文字", "版名,題字1\nx,\"閉じた\"ら余計", "版名,題字1\n,名称なし",
            "版名,題字1\n" + String(repeating:"x,文字\n", count:101),
            "版名,題字1\nx," + String(repeating:"a", count:4097),
        ]
        for bad in invalid {
            #expect(throws: VariantTable.Issue.self) { try table.importing(bad) }
        }
    }
}
