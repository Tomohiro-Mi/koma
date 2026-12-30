import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized, .timeLimit(.minutes(2))) struct MulticamTests {
    private func camera(_ n: Int, seconds: Double = 10) -> MediaItem {
        MediaItem(kind: .video, path: "/camera\(n)", name: "camera\(n)", duration: seconds, fps: 30, hasAudio: n != 3)
    }
    @Test func sharedWindowAndUndoablePlacement() throws {
        var cameras = (1...4).map { camera($0) }
        cameras[1].useFrom = 0.5; cameras[1].useTo = 8; cameras[2].useFrom = 0.75
        var s = try #require(Multicam(cameras, fps: 30))
        s.align(1, frames: 30); s.align(2, frames: -30)
        #expect(s.start == 45 && s.duration == 225)
        #expect(s.sourceFrame(1, at: 3) == 18 && s.sourceFrame(2, at: 3) == 78)
        s.select(2, at: 25); s.select(0, at: 47); s.select(3, at: 80)
        s.select(2, at: 20)
        #expect(s.cuts.map(\.frame) == [0, 20, 47, 80])
        s.align(1, frames: 15); s.removeCut(at: 65)
        #expect(s.offsets[1] == 30 && s.cuts.map(\.camera) == [0, 2, 3])
        s.listen(to: 2)
        #expect(s.sound == 0)
        s.listen(to: 1)
        let grid = s.preview()
        #expect(grid.videoTracks.count == 4 && grid.videoTracks[3].clips[0].cell == UnitRect(0.5,0.5,0.5,0.5))
        #expect(grid.videoTracks.flatMap(\.clips).filter { !$0.audio.isMuted }.first?.mediaID == cameras[1].id)
        var p = TimelineTests.project(cameras)
        p.tracks[0].isLocked = true; p.tracks[2].isMuted = true
        let ids = s.place(in: &p, at: 55)
        #expect(ids.count == 3 && p.tracks[0].clips.isEmpty && p.tracks[2].name == "マルチカム")
        #expect(p.tracks[2].clips.map(\.start) == [55, 75, 135])
        #expect(p.tracks[2].clips.allSatisfy { $0.audio.isMuted })
        let audio = try #require(p.audioTracks.flatMap(\.clips).only)
        #expect(audio.start == 55 && audio.duration == 225 && audio.mediaID == cameras[1].id && audio.sourceStart == 0.5)
        s.reset(); s.align(2, frames: -4000); let copy = p
        #expect(s.duration == 0 && s.place(in: &p, at: 0).isEmpty && p == copy)
        #expect(Multicam([cameras[0], cameras[0]], fps: 30) == nil)
    }

    @Test func rendersCorrectCamerasAndContinuousAudio() async throws {
        let a = try await TimelineTests.source("angle-a", seconds: 3, tone: 600)
        let b = try await TimelineTests.source("angle-b", seconds: 3, fps: 60, tone: 950)
        var s = try #require(Multicam([a,b], fps: 30))
        s.align(1, frames: 12); s.listen(to: 1)
        s.select(1, at: 15); s.select(0, at: 40)
        var p = TimelineTests.project([a,b])
        let ids = s.place(in: &p, at: 0)
        #expect(ids.count == 3 && p.duration == 78)
        #expect(try await TimelineTests.codes(p, [0,14,15,16,39,40,77]) == [12,26,30,32,78,52,89])
        #expect(try await TimelineTests.codes(s.preview(output: p.settings), [15,40]) == [30,52])
        for preview in [p, s.preview()] {
            let samples = try await Exporter.mixdown(preview)
            for at in [0.1,0.43,0.8,1.25,1.8,2.4] {
                #expect(TimelineTests.level(samples, 950, at, at + 0.14) > 0.225)
                #expect(TimelineTests.level(samples, 600, at, at + 0.14) < 0.01)
            }
        }
        let energy = try #require(await CameraSync.energy(a))
        #expect((285...303).contains(energy.count))
        #expect(CameraSync.align(energy, energy, fps: 30) == nil)
        s.listen(to: nil)
        #expect(s.preview().soundingRoles.isEmpty)
    }
    @Test func synchronizeEncodedRecordingsWithDifferentStartsAndGains() async throws {
        let root = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // 非周期の強弱を付けた計測音。録音ゲインと開始時刻だけが異なる。
        func recording(_ name: String, offset: Double, scale: Double) async throws -> MediaItem {
            let u = root.appendingPathComponent(name+".mov")
            try await SampleMedia.movie(u, size: CGSize(width: 320, height: 180), seconds: 6.4,
                                        fps: 25, tone: 487, toneLevel: { t in
                let i = floor((t+offset+1)*20)
                return scale*(0.02+0.65*pow(abs(sin(i*1.63)*cos(i*0.861+sin(i*i*0.1))), 2))
            }) { t,size in SampleMedia.coded(Int((t*25).rounded()), size: size) }
            return try #require(await MediaImporter.item(u))
        }
        let a = try await recording("reference", offset: 0, scale: 1)
        let b = try await recording("late", offset: 0.72, scale: 0.4)
        let c = try await recording("early", offset: -0.4, scale: 0.8)
        var group = try #require(Multicam([a,b,c], fps: 25))
        let matches = await CameraSync.analyze(group)
        #expect(matches[1]?.offset == 18 && matches[2]?.offset == -10)
        for (n,m) in matches { group.align(n, frames: m.offset) }
        #expect(group.start == 18 && group.duration == 132)
        #expect(group.sourceFrame(1, at: 20) == 20 && group.sourceFrame(2, at: 20) == 48)
    }

    @Test func syncOffsetsAndConfidence() throws {
        let a = (0..<1592).map { i -> Double in
            let k = Double(i/5)
            return 0.01 + pow(abs(sin(k*3.173)*cos(k*23.67) + 0.13*sin(k*k)), 3)
        }
        let b = a.dropFirst(84).enumerated().map { i,x in 0.32*x + 0.005*abs(cos(Double(i))) }
        let match = try #require(CameraSync.align(a,b,fps:25))
        #expect(match.offset == 21 && match.correlation > 0.95)
        #expect(CameraSync.align(b,a,fps:60)?.offset == -50)
        let repeating = (0..<1000).map { Double($0%20)/20 }
        #expect(CameraSync.align(repeating,repeating,fps:30) == nil)
        #expect(CameraSync.align(a,Array(repeating: 0, count: a.count),fps:30) == nil)
        #expect(CameraSync.align(a,Array(a.prefix(100)),fps:30) == nil)
    }
}
private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
