import Foundation
import Testing
@testable import KomaCore

struct CompositeGraphTests {
    @Test func fanOutCyclesAndBranches() throws {
        var q = CompositeGraph()
        let input = q.append(.input)
        let fx = q.append(.light)
        let edge = q.append(.edge,after:input,branch:true)
        let mask = q.append(.mask,branch:true)
        let merged = q.append(.merge,after:fx,other:edge)
        try q.connect(mask,to:merged,port:.mask)
        let layer = q.append(.layer,branch:true)
        q.nodes[5].layer = UUID()
        #expect(try q.order() == [0,1,2,3,4])
        #expect(q.concealed.isEmpty)
        let valid = q
        #expect(throws:StudioError.self) { try q.connect(merged,to:fx,port:.a) }
        #expect(q == valid)
        #expect(throws:StudioError.self) { try q.connect(UUID(),to:merged,port:.b) }
        #expect(throws:StudioError.self) { try q.connect(fx,to:input,port:.a) }
        #expect(q == valid)
        try q.connect(layer,to:edge,port:.a)
        #expect(q.concealed == [q.nodes[5].layer!])
        let next = try CompositeGraph.read(q.archive())
        #expect(next.nodes.count == 6 && next.nodes[5].layer == nil && next.output == merged)
        q.nodes[4].enabled = false
        #expect(try q.order() == [0,1,4])
        #expect(q.concealed.isEmpty)
        try q.discardDisconnected()
        #expect(q.nodes.count == 6)
        q.remove(edge)
        #expect(q.nodes[3].b == layer)
        q.remove(merged)
        try q.discardDisconnected()
        #expect(q.nodes.map(\.id) == [input,fx] && q.output == fx)
        q.nodes[1].a = fx
        #expect(throws:StudioError.self) { try q.validate() }
        #expect(throws:StudioError.self) { _ = try CompositeGraph.read(JSONEncoder().encode(q)) }
    }
    @Test func allExamplesRoundTrip() throws {
        for example in CompositeGraph.Example.allCases {
            var q = CompositeGraph.example(example)
            let before = try q.order()
            q.nodes.reverse();q.layout()
            #expect(try q.order().count == before.count)
            try q.validate()
            let after = try CompositeGraph.read(q.archive())
            #expect(after == q)
        }
        var curve = ScalarCurve(0.1)
        curve.set(1,0.5);curve.set(0,0.8);curve.set(4,0.75,ease:.hold)
        #expect(curve.sample(0.5) == 0.65 && curve.sample(3.5) == 0.5 && curve.sample(5) == 0.75)
        curve.remove(4);curve.remove(0);curve.remove(1)
        #expect(curve.sample(0.5) == 0.5)
    }
    @Test func timingAndRemapping() throws {
        var p = Project(name:"Composite")
        let first = Clip(content:.background(.init(.solid,.white)),start:0,duration:120)
        var other = first;other.id = UUID()
        p.tracks[0].clips = [first];p.tracks[1].clips = [other]
        var rig = LayerRig()
        var q = CompositeGraph.example(.simple,layer:other.id)
        q.nodes[2].animate(.mix,0,0)
        q.nodes[2].animate(.mix,4,1,ease:.easeInOut)
        rig.graph = q;try p.setRig(first.id,rig)
        var loop = other.rig
        loop.graph = CompositeGraph.example(.simple,layer:first.id)
        #expect(throws:StudioError.self) { try p.setRig(other.id,loop) }
        let split = p.split(first.id,at:48)
        let half = try #require(split)
        let item = try #require(p.clip(half))
        let second = try #require(item.rig.graph)
        #expect(second.nodes[2].value(.mix,item.designTime(12,fps:30)) == 0.5)
        var copy = first;copy.duration = 60
        let transfer = try AttributeTransfer([.graph]).copy(from:p.tracks[0].clips[0],to:copy,fps:30)
        let short = try #require(transfer.rig.graph)
        #expect(short.links.isEmpty && short.nodes[2].curve(.mix).keys.last?.time == 5)
        let compound = try p.makeCompound([first.id,half,other.id],name:"reel")
        let render = p.renderTimeline
        let layers = render.tracks.flatMap(\.clips)
        let refs = layers.compactMap { $0.composite?.graph?.links.first }
        let mapped = try #require(refs.first)
        #expect(mapped != other.id && layers.contains { $0.layerKey == mapped })
        _ = try p.unpackSequence(compound)
        try p.validateLayers()
        _ = try ProjectFile.decode(ProjectFile.encode(p))
    }
}
