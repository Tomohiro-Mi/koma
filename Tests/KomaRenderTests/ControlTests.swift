import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(3))) struct ControlTests {
    private typealias P = RigParameter
    private var bg:Clip { Clip(content:.background(.init(.solid,.white)),start:0,duration:60) }
    @Test func chainsDelayedLocalInputAndCycleRejection() throws {
        var p = TimelineTests.project([])
        var a = bg,b = bg,c = bg
        var dial = ControlDial("時間")
        dial.curve = ScalarCurve(0,keys:[.init(0,0),.init(2,1)])
        var first = PropertyLink(.motion(.x),input:.dial(dial.id))
        first.formula = "value + base"
        a.transform.x = 0.05;a.controls.dials = [dial];a.controls.bindings = [first]
        var second = PropertyLink(.motion(.opacity),source:a.id,input:.motion(.x))
        second.delay = 0.2;second.scale = 0.5;second.offset = 0.1
        var third = PropertyLink(.look(.exposure),source:b.id,input:.motion(.opacity))
        third.operation = .multiply;c.color.exposure = -0.8
        var local = PropertyLink(.motion(.y),input:.motion(.x))
        local.delay = 0.1;local.formula = "value * 2"
        b.transform.x = 0.08;b.controls.bindings = [second,local];c.controls.bindings = [third]
        let top = p.addTrack(.video)
        p.tracks[0].clips = [a];p.tracks[1].clips = [b];p.tracks[top].clips = [c]
        try p.validateLayers()
        let planned = RenderPlan(p)
        let got = try #require(planned.evaluated(c.id,frame:36))
        #expect(abs(got.color.exposure + 0.3) < 1e-9)
        #expect(planned.evaluated(b.id,frame:4)?.opacity == 1)
        #expect(planned.evaluated(b.id,frame:24)?.transform.y == 0.16)
        #expect(planned.evaluated(b.id,frame:1)?.transform.y == 0)
        var rig = a.rig
        rig.controls?.bindings[0].source = c.id
        let previous = p
        #expect(throws:StudioError.self) { try p.setRig(a.id,rig) }
        #expect(p == previous)
        let split = p.split(a.id,at:28)
        #expect(split != nil)
        #expect(RenderPlan(p).evaluated(c.id,frame:36)?.color.exposure == got.color.exposure)
        var t = b.rig;t.controls?.bindings[0].extend = true
        try p.setRig(b.id,t)
        let opacity = try #require(RenderPlan(p).evaluated(b.id,frame:2)?.opacity)
        #expect(abs(opacity-0.125)<1e-9)
        #expect(throws:StudioError.self) { try p.makeCompound([b.id,c.id],name:"partial") }
        t.controls?.bindings.append(second)
        #expect(throws:StudioError.self) { try p.setRig(b.id,t) }
        t = b.rig;t.controls?.bindings[0].formula = "unknown()"
        #expect(throws:StudioError.self) { try p.setRig(b.id,t) }
    }
    @Test func templateOverridesOnDifferentInstances() async throws {
        let util = CompositePassTests()
        var p = TimelineTests.project([])
        var white = bg
        let dial = ControlDial("不透明度",0.25)
        white.controls.dials = [dial];white.controls.bindings = [.init(.motion(.opacity),input:.dial(dial.id))]
        let label = TitleElement.text("最初",font:"HiraginoSans-W7",size:0.2)
        let text = Clip(content:.title(TitleSpec(elements:[label])),start:0,duration:60)
        p.tracks[0].clips = [white];p.tracks[1].clips = [text]
        let a = try p.makeCompound([white.id,text.id],name:"テンプレート")
        let key = try #require(p.clip(a)?.sequenceID)
        let b = try p.useSequence(key,at:60)
        var values = InstanceValues(),fields = InstanceValues.Title()
        fields.text = "次";fields.color = RGBA(0,0,1);fields.size = 0.17
        values.titles[.init(text.id,label.id)] = fields
        values.dials[.init(white.id,dial.id)] = 0.75
        var rig = LayerRig();rig.overrides = values
        try p.setRig(b,rig)
        p = try ProjectFile.decode(ProjectFile.encode(p))
        let q = p.renderTimeline
        let texts = q.tracks.flatMap(\.clips).compactMap(\.title)
        #expect(texts.map { $0.texts } == [["最初"],["次"]])
        #expect(texts.last?.elements[0].color == fields.color && texts.last?.elements[0].size == 0.17)
        for f in [20,80] {
            let image = try await Exporter.still(p,frame:f,size:util.size)
            let pixel = util.sample(CIImage(cgImage:image),24,48)
            #expect(abs(pixel[1]-(f < 60 ? 0.25:0.75))<0.05,"\(pixel)")
        }
        let ids = try p.unpackSequence(b)
        #expect(ids.compactMap { p.clip($0)?.title?.texts.first } == ["次"])
        #expect(ids.compactMap { p.clip($0)?.controls.dials.first?.curve.value } == [0.75])
        #expect(p.sequenceBank?.first?.tracks.flatMap(\.clips).compactMap(\.title).first?.texts == ["最初"])
    }
    @Test func driveNodeRatherThanOverwriteKeys() throws {
        var p = TimelineTests.project([])
        var c = bg
        var q = CompositeGraph()
        q.append(.input)
        let uid = q.append(.invert)
        q.nodes[1].animate(.mix,0,0.3);q.nodes[1].animate(.mix,1,0.5)
        c.rig.graph = q
        c.controls.bindings = [.init(.node(uid,.mix),input:.signal(.progress))]
        p.tracks[0].clips = [c]
        let plan = RenderPlan(p)
        let util = CompositePassTests()
        for f in [0.0,19,38,59] {
            let image = util.r.render(plan,frame:f,size:util.size) { _ in nil }
            let x = util.sample(image)[0]
            #expect(abs(x-(1-f/59)) < 0.002)
        }
        #expect(p.clip(c.id)?.composite?.graph?.nodes[1].value(.mix,0.5) == 0.4)
        let r = p.split(c.id,at:27)
        let right = try #require(r)
        let after = RenderPlan(p)
        for f in [0.0,19,26,27,38,59] {
            let part = try #require(after.evaluated(f < 27 ? c.id:right,frame:f))
            let v = try #require(part.rig.graph?.nodes[1].value(.mix,0))
            #expect(abs(v-f/59)<1e-8)
        }
    }

    @Test func amplitudeBandAndStreaming() async throws {
        let rate = 59,n = 48000
        var data = [Float]()
        for i in 0..<n {
            let phase = Double(i)*2*Double.pi/48000
            data.append(Float(sin(90*phase)*0.4))
            data.append(Float(sin(8000*phase)*0.7))
        }
        func curve(_ cfg:AmplitudeCurve,_ len:Int) -> ScalarCurve {
            var follower = AmplitudeCurve.Follower(cfg,rate:FrameRate(rate),length:rate)
            data.withUnsafeBufferPointer { block in
                for i in stride(from:0,to:block.count,by:len) {
                    follower.push(UnsafeBufferPointer(rebasing:block[i..<min(i+len,block.count)]))
                }
            }
            return follower.finish(start:2.5)
        }
        var cfg = AmplitudeCurve()
        cfg.channel = .right;cfg.scale = .linear;cfg.release = 0
        let rms = curve(cfg,1062)
        #expect(rms.keys.count == 59 && rms == curve(cfg,96000))
        #expect(rms.keys.allSatisfy { abs($0.value-0.7/sqrt(2)) < 0.001 })
        cfg.band = .bass
        let cut = curve(cfg,140)
        #expect(cut.keys.dropFirst(2).allSatisfy { $0.value < 0.001 })
        cfg.channel = .left
        let passed = curve(cfg,882)
        #expect(passed.keys.dropFirst(2).allSatisfy { $0.value > 0.25 && $0.value < 0.31 })
        cfg.band = .full;cfg.detector = .peak;cfg.every = 4;cfg.scale = .db
        let amp = curve(cfg,70)
        let measured = (20*log10(0.4)+60)/60
        #expect(amp.keys.count == 15 && abs(amp.sample(2.8)-measured)<0.0001)
        cfg = AmplitudeCurve();cfg.release = 0
        var impulse = AmplitudeCurve.Follower(cfg,rate:30,length:3)
        var x = [Float](repeating:0,count:9600)
        x[3198] = 0.1;x[3200] = 0.2
        x.withUnsafeBufferPointer { impulse.push($0) }
        #expect(impulse.finish(start:0).keys.map(\.value) == [0.5,1,0])
        let m = try await TimelineTests.source("signal-for-links",seconds:2,tone:230)
        var p = TimelineTests.project([m]),c = bg
        c.start = 15;c.duration = 30;c.designOffset = 0.7
        let a = Clip(content:.media(m.id),start:30,duration:26)
        p.tracks[0].clips = [a];p.tracks[1].clips = [c]
        let actual = try await cfg.extract(p,target:c,sound:a.id)
        #expect(actual.keys.count == 30)
        #expect(actual.keys.prefix(15).allSatisfy { $0.value == 0 })
        #expect(actual.keys.suffix(13).allSatisfy { $0.value > 0.89 })
        #expect(actual.keys[15].time == 1.2)
    }
}

