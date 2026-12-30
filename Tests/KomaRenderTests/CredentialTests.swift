import Foundation
import AVFoundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct CredentialTests {
    @Test(.enabled(if:ContentCredential.available && ProcessInfo.processInfo.environment["KOMA_C2PA_SAMPLES"] != nil)) func referenceIdentityIsNeverTrusted() async throws {
        let reference = URL(fileURLWithPath:ProcessInfo.processInfo.environment["KOMA_C2PA_SAMPLES"]!)
        let cert = reference.appendingPathComponent("es256_certs.pem")
        let key = reference.appendingPathComponent("es256_private.key")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let source = try await TimelineTests.source("auth-content",seconds:1.1)
        let input = root.appendingPathComponent("test.mp4")
        let output = root.appendingPathComponent("result.mp4")
        var p = TimelineTests.project([source]); p.tracks[0].clips = [Clip(content:.media(source.id),start:0,duration:23)]
        var settings = ExportSettings(); settings.shortSide = 0; settings.evensLoudness = false
        try await Exporter().run(p,settings,to:input) { _ in }
        let previous = try await FileIdentity.verified(input)
        await #expect(throws:StudioError.self) { _ = try await ContentCredential.inspect(input) }
        let report = try await ContentCredential.sign(input,to:output,title:"確認用ファイル",certificate:cert,key:key,algorithm:.es256)
        #expect(report.consistent && !report.trusted)
        #expect(report.signatureOK && report.contentOK && report.issues == ["signingCredential.untrusted"])
        #expect(try await ContentCredential.inspect(output) == report)
        #expect(try await FileIdentity.verified(input) == previous)
        let decoded = try #require(await MediaImporter.item(output))
        #expect(abs(decoded.duration-23/30.0) < 0.002 && decoded.hasAudio)
        let mismatch = root.appendingPathComponent("wrong.mp4")
        await #expect(throws:StudioError.self) { _ = try await ContentCredential.sign(input,to:mismatch,title:"試験",certificate:cert,key:key,algorithm:.ps384) }
        #expect(!FileManager.default.fileExists(atPath:mismatch.path))
        print("Koma: C2PA",report.status,report.issues,report.success,"duration",decoded.duration)
    }
    @Test func statusNeedsActualEvidence() throws {
        let text = #"{"validation_state":"Trusted","active_manifest":"A","manifests":{"A":{"title":"Sample"}},"validation_results":{"activeManifest":{"success":[{"code":"claimSignature.validated"}]}}}"#
        let report = try CredentialReport.parse(text)
        #expect(!report.contentOK && !report.trusted && !report.consistent)
    }
}
