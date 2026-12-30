import Foundation
import CoreImage
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(3))) struct CompositePassTests {
    let size = CGSize(width:320,height:180)
    var rect:CGRect { .init(origin:.zero,size:size) }
    let r = FrameRenderer.shared
    func image(_ c:RGBA) -> CIImage {
        CIImage(color:CIColor(red:c.r,green:c.g,blue:c.b,alpha:c.a)).cropped(to:rect)
    }
    func sample(_ image:CIImage,_ x:Int = 160,_ y:Int = 90) -> [Double] {
        var data = [Float](repeating:0,count:4)
        r.context.render(image,toBitmap:&data,rowBytes:16,bounds:CGRect(x:x,y:y,width:1,height:1),format:.RGBAf,colorSpace:ColorSpaces.srgb)
        return data.map(Double.init)
    }
    func render(_ q:CompositeGraph,_ a:CIImage,_ b:CIImage?,_ t:Double = 0) throws -> CIImage {
        try q.validate()
        return r.composite(a,q,order:try q.order(),time:t,size:size,reference:{ _ in b })
    }
    @Test func everyNodeAndPreset() throws {
        let a = image(RGBA(0.8,0.65,0.8,0.6)).cropped(to:CGRect(x:0,y:70,width:189,height:85))
        let b = image(RGBA(0.13,0.09,0.91,1))
        for name in ["nodeCombine","nodeMask","nodeWarp","nodeWrap","nodePaint"] { #expect(Kernels.kernel(name) != nil) }
        for kind in CompositeNode.Kind.allCases {
            var q = CompositeGraph()
            let input = q.append(.input)
            let layer = q.append(.layer);q.nodes[1].layer = UUID()
            q.append(kind,after:input,other:layer)
            if kind == .layer { q.nodes[2].layer = UUID() }
            let out = try render(q,a,b)
            let px = sample(out)
            #expect(px.allSatisfy { $0.isFinite } && px[3] >= 0 && px[3] <= 1.0002,"\(kind): \(px)")
        }
        for example in CompositeGraph.Example.allCases {
            let q = CompositeGraph.example(example,layer:UUID())
            let result = try render(q,a,b,1.3)
            #expect(result.extent == rect && sample(result).allSatisfy(\.isFinite))
        }
    }
    @Test func threeWayMergeAndBypass() throws {
        var q = CompositeGraph.example(.simple,layer:UUID())
        let final = try #require(q.output)
        let mask = q.append(.mask,branch:true)
        try q.connect(mask,to:final,port:.mask)
        let a = image(RGBA(1,0,0)),b = image(RGBA(0,0,1))
        var out = try render(q,a,b)
        #expect(sample(out)[2]>0.99 && sample(out,28)[0]>0.99)
        q.nodes[2].maskMode = .inverseAlpha
        out = try render(q,a,b)
        #expect(sample(out)[0]>0.99 && sample(out,28)[2]>0.99)
        q.nodes[2].enabled = false
        #expect(sample(try render(q,a,b),28)[0]>0.99)
        q.nodes[2].enabled = true
        q.nodes[2].animate(.mix,0,0);q.nodes[2].animate(.mix,2,1)
        let half = sample(try render(q,a,b,1),28)
        #expect(abs(half[0]-0.5)<0.002 && abs(half[2]-0.5)<0.002)
        q.nodes.reverse()
        #expect(sample(try render(q,a,b,1),28) == half)
    }
    @Test func channelCombiningAndDisplacement() throws {
        var q = CompositeGraph()
        let a = q.append(.input),b = q.append(.layer)
        q.nodes[1].layer = UUID()
        q.append(.channels,after:a,other:b)
        q.nodes[2].mapping = [.bg,.ar,.ag,.ba]
        let red = image(RGBA(1,0.2,0.3)),green = image(RGBA(0,0.7,0,0.5))
        let mixed = sample(try render(q,red,green))
        for (got,want) in zip(mixed,[0.35,0.5,0.1,0.5]) { #expect(abs(got-want) < 0.002) }
        q.nodes.removeLast();q.output = a
        q.append(.warp,after:a,other:b)
        q.nodes[2].set(.x,0.25);q.nodes[2].set(.y,0)
        let band = red.cropped(to:CGRect(x:200,y:0,width:80,height:180))
        let result = try render(q,band,red)
        #expect(sample(result)[0]>0.99 && sample(result,241)[3] < 0.002)
        q.nodes[2].kind = .transform
        q.nodes[2].b = nil;q.nodes[2].set(.x,-0.25)
        #expect(sample(try render(q,band,nil))[0]>0.99)
    }
    @Test func graphOnAdjustmentLayer() async throws {
        var p = TimelineTests.project([])
        let base = Clip(content:.background(.init(.solid,RGBA(1,0,0))),start:0,duration:60)
        var adjust = Clip(content:.adjustment,start:0,duration:60)
        var flow = CompositeGraph();flow.append(.input);flow.append(.invert)
        adjust.rig.graph = flow
        p.tracks[0].clips = [base];p.tracks[1].clips = [adjust]
        let top = p.addTrack(.video)
        p.tracks[top].clips = [Clip(content:.background(.init(.solid,.white)),start:0,duration:60)]
        let seen = sample(CIImage(cgImage:try await Exporter.still(p,frame:4,size:size,isolate:adjust.id)))
        #expect(seen[0] < 0.01 && seen[1] > 0.98 && seen[2] > 0.98)
        #expect(sample(r.render(RenderPlan(p),frame:4,size:size) { _ in nil })[0] > 0.98)
    }
    @Test func nestedKeyerAndComposite() async throws {
        var p = TimelineTests.project([])
        let base = Clip(content:.background(.init(.solid,RGBA(1,0,0))),start:0,duration:60)
        var other = Clip(content:.background(.init(.solid,RGBA(0,0,1))),start:0,duration:60)
        var first = base
        first.rig.graph = CompositeGraph.example(.simple,layer:other.id)
        first.rig.graph?.nodes[2].animate(.mix,0,0);first.rig.graph?.nodes[2].animate(.mix,2,1)
        other.rig.graph = CompositeGraph.example(.double)
        p.tracks[0].clips = [first];p.tracks[1].clips = [other]
        let id = try p.makeCompound([first.id,other.id],name:"nested")
        let q = try ProjectFile.decode(ProjectFile.encode(p))
        for f in [0,30,58] {
            let runtime = r.render(RenderPlan(q),frame:Double(f),size:size) { _ in nil }
            let expected = Double(f)/60,got = sample(runtime)
            #expect(abs(got[2]-expected)<0.003 && abs(got[0]-(1-expected))<0.003)
            let av = sample(CIImage(cgImage:try await Exporter.still(q,frame:f,size:size)))
            #expect(abs(av[2]-expected)<0.04 && abs(av[0]-(1-expected))<0.04)
        }
        _ = try p.unpackSequence(id)
        #expect(abs(sample(r.render(RenderPlan(p),frame:30,size:size) { _ in nil })[2]-0.5)<0.003)
    }
}
