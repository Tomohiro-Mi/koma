import CoreImage
import Foundation
import Testing
@testable import KomaRender
@testable import KomaCore

@Suite(.serialized,.timeLimit(.minutes(3))) struct PortraitTests {
    private typealias D = Portrait.Detection
    private var eyes:D {
        let a = Portrait.Eye(x:0.4,y:0.5,dx:0.2,dy:0,opening:0.4,u:-0.09,v:0.04)
        let b = Portrait.Eye(x:0.7,y:0.5,dx:0.2,dy:0,opening:0.4,u:-0.09,v:0.04)
        return D(seconds:0,rect:UnitRect(0.2,0.1,0.6,0.8),left:a,right:b,quality:1)
    }
    @Test func crossingPathsAndManualRepair() throws {
        var tracker = PortraitAnalyzer.Tracker(gap:0.15,mode:.cover)
        for frame in 0..<10 {
            let t = Double(frame)/30,x = Double(frame)*0.073
            let a = D(seconds:t,rect:UnitRect(0.05+x,0.42,0.17,0.23))
            let b = D(seconds:t,rect:UnitRect(0.72-x,0.42,0.17,0.23))
            try tracker.add(frame == 3 ? [b]:(frame < 5 ? [a,b]:[b,a]),at:t)
        }
        let next = D(seconds:0.7,rect:UnitRect(0.72,0.42,0.17,0.23))
        try tracker.add([next],at:0.7)
        var rig = try tracker.finish()
        #expect(rig.tracks.count == 3 && rig.tracks.map { $0.detections.count } == [9,10,1])
        #expect(abs((rig.tracks[0].sample(0.3)?.rect.x ?? 0)-0.707)<1e-9)
        let id = rig.tracks[0].id
        let other = try rig.divide(id,at:0.2)
        #expect(rig.tracks.count == 4)
        #expect(throws:StudioError.self) { try rig.join(other,with:id) }
        try rig.join(id,with:other)
        let tail = nextKey(rig);try rig.join(id,with:tail)
        #expect(rig.tracks[0].sample(0.6) == nil)
        let c = Clip(content:.adjustment,start:30,duration:30)
        #expect(rig.tracks[0].gaps(c,fps:30) == [40..<51,52..<60])
        rig.tracks[0].bridge = true
        #expect(rig.tracks[0].gaps(c,fps:30) == [52..<60])
        let manual = UnitRect(0.6,0.14,0.09,0.1)
        rig.tracks[0].correct(manual,time:0.5)
        #expect(rig.tracks[0].sample(0.5)?.rect == manual)
        #expect(rig.tracks[0].sample(0.5)?.adjusted == true)
        try rig.validate()
        rig.tracks[0].delete(0.5)
        #expect(rig.tracks[0].exact(0.5) == nil)
        rig.tracks[0].detections[0].rect.w = -0.2
        #expect(throws:StudioError.self) { try rig.validate() }
    }
    private func nextKey(_ p:Portrait) -> UUID { p.tracks.last!.id }
    @Test func eyeWarpIsLocalAndBlinkSafe() throws {
        let util = CompositePassTests()
        let image = util.image(.white)
        let iris = util.image(.black).cropped(to:CGRect(x:119,y:83,width:6,height:14)).composited(over:image)
        var face = Portrait.Track("両目",[eyes])
        face.mode = .gaze;face.amount.value = 1
        var rig = Portrait();rig.tracks = [face]
        func result() -> CIImage { util.r.portraitPass(iris,rig,time:0,size:util.size) }
        let changed = result()
        #expect(util.sample(iris,122)[0] < 0.01)
        #expect(util.sample(changed,122)[0] > 0.95)
        #expect(util.sample(changed,128)[0] < 0.05)
        #expect(util.sample(changed,34,60) == util.sample(iris,34,60))
        rig.tracks[0].detections[0].left?.opening = 0.06
        #expect(util.sample(result(),122)[0] < 0.01)
        #expect(util.sample(result(),128)[0] > 0.95)
        rig.tracks[0].detections[0].left?.opening = 0.25
        rig.tracks[0].detections[0].quality = 0
        #expect(util.sample(result(),128)[0] > 0.95)
    }
    @Test func hiddenGapsAndRenderedCoverage() async throws {
        var p = TimelineTests.project([])
        let util = CompositePassTests()
        var layer = Clip(content:.adjustment,start:0,duration:30)
        var f = Portrait.Track("隠す",[eyes])
        f.mode = .cover;f.margin = 0;f.color = RGBA(0.05,0.52,0.15)
        var q = Portrait();q.coverGaps = true;q.tracks = [f]
        layer.rig.portrait = q
        p.tracks[0].clips = [Clip(content:.background(.init(.solid,.white)),start:0,duration:30)]
        p.tracks[1].clips = [layer]
        let reloaded = try ProjectFile.decode(ProjectFile.encode(p))
        let a = CIImage(cgImage:try await Exporter.still(reloaded,frame:0,size:util.size))
        let b = CIImage(cgImage:try await Exporter.still(reloaded,frame:5,size:util.size))
        #expect(abs(util.sample(a)[1]-0.52) < 0.04)
        #expect(util.sample(a,26,22)[0] > 0.93)
        #expect(util.sample(b)[0] < 0.1 && util.sample(b,26,22)[0] < 0.1)
        for m in Portrait.Mode.allCases {
            q.tracks[0].mode = m;q.tracks[0].smooth = 0.5
            let out = util.r.portraitPass(util.image(RGBA(0.8,0.2,0.8)),q,time:0,size:util.size)
            #expect(util.sample(out).allSatisfy { $0.isFinite })
        }
    }
    @Test func localAnalyzerFixture() async throws {
        guard let path = ProcessInfo.processInfo.environment["KOMA_PORTRAIT_TEST"] else { return }
        let data = try Data(contentsOf:URL(fileURLWithPath:path))
        var p = try ProjectFile.decode(data)
        let clip = try #require(p.tracks[0].clips.first)
        let report = try await PortraitAnalyzer.analyze(p,clip:clip.id,options:.init())
        let item = try #require(report.rig.tracks.first)
        #expect(item.detections.count == clip.duration && report.noFaces.isEmpty && report.skippedGaze.isEmpty)
        var rig = clip.rig;rig.portrait = report.rig
        try p.setRig(clip.id,rig)
        let out = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(out.clip(clip.id)?.rig.portrait == report.rig)
        _ = try await Exporter.still(out,frame:0)
    }
}

