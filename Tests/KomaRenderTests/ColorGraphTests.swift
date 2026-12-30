import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(3))) struct ColorGraphTests {
    let size = CGSize(width:128,height:72)
    private func image(_ c:RGBA) -> CIImage { FrameRenderer.shared.background(BackgroundSpec(.solid,c),size:size,time:0) }
    private func rgba(_ image:CIImage,x:Int = 64,y:Int = 36) -> SIMD4<Double> {
        var value = [Float](repeating:0,count:4)
        FrameRenderer.shared.context.render(image,toBitmap:&value,rowBytes:16,bounds:CGRect(x:x,y:y,width:1,height:1),format:.RGBAf,colorSpace:ColorSpaces.srgb)
        return SIMD4(Double(value[0]),Double(value[1]),Double(value[2]),Double(value[3]))
    }
    private func pixel(_ g:ColorGraph,_ c:RGBA,_ t:Double = 0,x:Int = 64) -> SIMD4<Double> {
        rgba(FrameRenderer.shared.colorGraph(image(c),g,seconds:t,size:size),x:x)
    }
    @Test func xmlAndDisplayMatch() throws {
        var cd = ColorDecision()
        cd.slope = SIMD3(1.5,0.8,1.2);cd.offset = SIMD3(0.1,-0.01,0.03);cd.power = SIMD3(0.88,1.4,2)
        cd.label = "赤 & <青>";cd.saturation = 0.62
        var graph = ColorGraph();graph.append(.cdl);graph.nodes[0].decision = cd
        for ext in ColorDecision.Format.allCases {
            let list = ext == .cc ? [cd] : [cd,ColorDecision()]
            let xml = try ColorDecision.write(list,as:ext)
            #expect(try ColorDecision.read(xml) == list)
        }
        for c in [RGBA(1,0.1,0.25),RGBA(0.4,0.85,0.1),RGBA.black,RGBA.white] {
            let expected = cd.apply(SIMD3(c.r,c.g,c.b)),got = pixel(graph,c)
            for i in 0..<3 { #expect(abs(got[i]-expected[i]) < 0.002) }
        }
        #expect(throws:StudioError.self) { try ColorDecision.read(Data("<ColorCorrection/>".utf8)) }
    }
    @Test func graphBranchesAnimateAndSerialize() throws {
        var graph = ColorGraph()
        let a = graph.append(.channels)
        graph.nodes[0].channels.constant.x = 0.2
        graph.nodes[0].strength = 0; graph.nodes[0].record(0)
        graph.nodes[0].strength = 1; graph.nodes[0].record(2)
        let z = graph.append(.cdl)
        let b = graph.insert(.channels,after:a,parallel:true)
        graph.nodes[1].channels.constant.y = 0.4
        #expect(graph.nodes.count == 4 && graph.nodes[2].second == b && graph.output == z)
        let g = try ColorGraph.read(graph.archive())
        #expect(graph == g && g.active.count == 4)
        let x = pixel(g,RGBA(0.1,0.2,0.3),1)
        #expect(abs(x.x-0.15) < 0.002 && abs(x.y-0.4) < 0.002 && abs(x.z-0.3) < 0.002)
        graph.remove(b);graph.remove(graph.nodes[1].id);try graph.validate()
        #expect(graph.nodes.last?.input == a)
        graph.nodes[0].input = z
        #expect(throws:StudioError.self) { try graph.validate() }
    }
    @Test func hueMaskAndMovingWindow() throws {
        var g = ColorGraph();g.append(.matte)
        var key = ColorRange();key.pick(RGBA(1,0,0.03))
        g.nodes[0].key = key
        for c in [RGBA(1,0.03,0),RGBA(1,0,0.6),RGBA(0.6,0,0.2),RGBA(0,1,0),.black,.white] {
            let value = pixel(g,c)
            #expect(abs(value.x-key.weight(c)) < 0.01)
        }
        var window = GradeWindow();window.feather = 0.0
        window.path.record(Contour(.box,rect:UnitRect(0,0,0.5,1)),at:0)
        window.path.record(Contour(.box,rect:UnitRect(0.5,0,0.5,1)),at:2)
        g.nodes[0].window = window
        let red = RGBA(1,0,0)
        #expect(pixel(g,red,0,x:32).x > 0.99 && pixel(g,red,0,x:96).x < 0.01)
        #expect(pixel(g,red,2,x:32).x < 0.01 && pixel(g,red,2,x:96).x > 0.99)
        g.nodes[0].kind = .alpha
        #expect(pixel(g,red,0,x:96).w == 0)
        #expect(throws:StudioError.self) { try LookExchange.bake(g) }
        var p = TimelineTests.project([])
        var c = Clip(content:.background(BackgroundSpec(.solid,red)),start:0,duration:92,name:"Red")
        c.gradeGraph = g;p.tracks[0].clips = [c]
        _ = p.split(c.id,at:38)
        let decoded = try ProjectFile.decode(ProjectFile.encode(p))
        let after = FrameRenderer.shared.render(RenderPlan(decoded),frame:60,size:size) { _ in nil }
        #expect(rgba(after,x:96).x > 0.99 && rgba(after,x:32).x < 0.01)
    }
    @Test func latticeAndFilmTone() throws {
        var g = ColorGraph();g.append(.zone)
        g.nodes[0].zone.exposure = 1
        let gray = RGBA(0.46,0.46,0.46)
        #expect(pixel(g,gray).x > 0.59)
        g.append(.hue);g.nodes[1].adjustment.curves.red = ToneCurve([(0,0),(0.5,0.67),(1,1)])
        #expect(pixel(g,RGBA(0,1,1)).y < 0.1)
        g.append(.cdl);g.nodes[2].decision.slope.z = 0.86
        let map = try LookExchange.bake(g,dimension:17)
        let round = try LookExchange.table(LookExchange.write(map),name:"round")
        var inverse = ColorGraph();inverse.append(.lut);inverse.nodes[0].table = round
        for i in 0..<17 {
            let color = RGBA(Double(i)/16,Double(16-i)/16,Double((i+3)%17)/16)
            let x = pixel(g,color),y = pixel(inverse,color)
            for j in 0..<3 { #expect(abs(x[j]-y[j]) < 0.004) }
        }
    }
    @Test func standardOpenColorIO() async throws {
        guard ProcessInfo.processInfo.environment["KOMA_OCIO_DIR"] != nil else { return }
        let cfg = try await OpenColor.inspect()
        #expect(cfg.spaces.contains("ACEScg") && cfg.spaces.contains("Apple Log"))
        let table = try await OpenColor.bake(cfg,from:"Apple Log",display:"sRGB - Display",view:"ACES 2.0 - SDR 100 nits (Rec.709)",dimension:33)
        let legacy = try await OpenColor.inspect(OpenColor.legacy)
        #expect(legacy.spaces.contains("ACEScct"))
        let expectedBytes = 33*33*33*16
        #expect(table.data.count == expectedBytes)
        var g = ColorGraph();g.append(.lut);g.nodes[0].table = table
        let x = pixel(g,RGBA(0.05,0.05,0.05)), y = pixel(g,RGBA(0.8,0.8,0.8))
        #expect(x.x < 0.08 && y.x > 0.8)
        let cc = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".cc")
        defer { try? FileManager.default.removeItem(at:cc) }
        var d = ColorDecision();d.offset = SIMD3(0.1,0.3,-0.05);d.slope.z = 0.8;d.power.x = 1.6;d.saturation = 0.49
        try ColorDecision.write([d]).write(to:cc)
        g.nodes[0].table = try await OpenColor.file(cc,dimension:17)
        let color = RGBA(0.75,0.5,0.25),got = pixel(g,color)
        let expected = d.apply(SIMD3(color.r,color.g,color.b))
        print("Koma: OCIO \(cfg.version) · \(cfg.spaces.count) spaces · \(cfg.displays.count) displays · CDL",got,expected)
        for j in 0..<3 { #expect(abs(got[j]-expected[j]) < 0.002) }
    }
}
