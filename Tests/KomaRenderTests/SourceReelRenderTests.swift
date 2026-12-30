import Foundation
import AVFoundation
import Testing
@testable import KomaCore
@testable import KomaRender

struct SourceReelRenderTests {
    @Test func distinctRatesAndProgram() async throws {
        var a = try await TimelineTests.source("reel-a",fps:30,tone:321)
        var b = try await TimelineTests.source("reel-b",fps:60,tone:714)
        a.useFrom = 1;a.useTo = 2;b.useFrom = 0.25;b.useTo = 2.25
        let p = TimelineTests.project([a,b])
        let reel = try SourceReel(p.media,fps:p.fps,scope:.inOut)
        let positions = [0,1,29,30,31,89]
        let seen = try await TimelineTests.codes(reel.timeline(p),positions)
        #expect(seen == [30,31,59,15,17,133])
        let patch = SourcePatch(video:p.tracks[0].id,audio:p.tracks[2].id)
        let action = try patch.edit(reel.selects(15..<75),at:0,in:p,mode:.insert)
        #expect(action.ids.count == 4)
        let written = try await TimelineTests.codes(action.project,[0,1,14,15,16,59])
        #expect(written == [45,46,59,15,17,103])
        let fit = try patch.edit(reel.slices,at:0,in:p,mode:.fit,fit:0..<45)
        let faster = try await TimelineTests.codes(fit.project,[0,1,14,15,16,44])
        #expect(faster == [30,32,58,15,19,131])
        let mixed = CompositionBuilder.build(fit.project)
        #expect(mixed.composition.tracks(withMediaType:.audio).count > 0)
    }
}
