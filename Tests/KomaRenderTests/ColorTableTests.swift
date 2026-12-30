import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite struct ColorTableTests {
    private let identity = """
    TITLE "Cube"
    LUT_3D_SIZE 2
    0 0 0
    1 0 0
    0 1 0
    1 1 0
    0 0 1
    1 0 1
    0 1 1
    1 1 1 # top
    """
    @Test func domainAndMalformedInputs() throws {
        #expect(LUTStore.parse(identity)?.size == 2)
        let text = "DOMAIN_MIN 0.25 0 0\nDOMAIN_MAX 0.75 1 2\n" + identity
        let remap = try #require(LUTStore.parse(text))
        let data = remap.data.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
        let n = remap.size
        #expect(n == 64)
        #expect(data[4*12] == 0 && data[4*54] == 1)
        #expect(abs(data[4*25] - Float(25.0/63-0.25)*2) < 0.00001)
        #expect(abs(data[data.count-2] - 0.5) < 0.00001)
        #expect(LUTStore.parse("LUT_3D_SIZE 99000000") == nil)
        #expect(LUTStore.parse("DOMAIN_MIN 0 0 1\n" + identity) == nil)
        #expect(LUTStore.parse(identity.replacingOccurrences(of: "1 0 1", with: "1 nan 1")) == nil)
    }
    @Test func missingOrBadLUTStopsOnlyAffectedVideoExport() throws {
        let project = StudioDemo.make()
        var p = project, s = ExportSettings()
        let lut = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".cube")
        defer { try? FileManager.default.removeItem(at: lut) }
        p.tracks[0].clips[0].lutPath = lut.path
        #expect(ExportInspection(p,s).missing == ["LUT " + lut.lastPathComponent])
        s.range = 90..<180
        #expect(ExportInspection(p,s).missing.isEmpty)
        s.range = nil
        let out = lut.deletingPathExtension().appendingPathExtension("mp4")
        try identity.write(to: lut, atomically: true, encoding: .utf8)
        let inspection = ExportInspection(p,s)
        try inspection.check(p,destination:out)
        #expect(throws: ExportError.self) { try inspection.check(p,destination:lut) }
        try Data("not a LUT".utf8).write(to: lut)
        #expect(throws: ExportError.self) { try inspection.check(p,destination:out) }
    }
}
