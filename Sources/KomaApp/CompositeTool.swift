import KomaCore
import SwiftUI

struct CompositeTool:View {
    typealias N = CompositeNode
    private enum Monitor:String,CaseIterable { case all = "合成",solo = "選択ノード",shape = "輪郭" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var job = ToolTask()
    @State private var graph = CompositeGraph()
    @State private var initial = CompositeGraph()
    @State private var changes = [CompositeGraph]()
    @State private var redo = [CompositeGraph]()
    @State private var lastChange = Date.distantPast
    @State private var restoring = false
    @State private var frame = 0
    @State private var version = 0
    @State private var selected:UUID?
    @State private var monitor = Monitor.all
    @State private var branch = false
    @State private var zoom = 1.0
    @State private var layers = [LayerChoice]()
    @State private var warning = ""
    private var p:Project { editor.project }
    private var clip:Clip? { editor.visualTarget }
    private var index:Int? { graph.index(selected) }
    private var time:Double { clip.map { $0.designTime(Double(frame-$0.start),fps:p.fps) } ?? 0 }
    private var hasShape:Bool { index.map { graph.nodes[$0].kind == .mask } ?? false }
    private var outline:Binding<Contour>? {
        guard let i = index,let shape = graph.nodes[i].contour else { return nil }
        let id = graph.nodes[i].id
        return Binding(get:{ graph.index(id).flatMap { graph.nodes[$0].contour?.value(at:time) } ?? shape.base },
                       set:{ new in
            guard let j = graph.index(id),var item = graph.nodes[j].contour else { return }
            if item.keys.isEmpty { item.base = new } else { item.record(new,at:time) }
            graph.nodes[j].contour = item
        })
    }
    private func update(_ c:Clip,view:Monitor = .all) -> Project {
        var copy = p,flow = graph
        if view != .all { flow.enabled = true;flow.output = view == .shape ? nil:selected }
        copy.update(c.id) { value in
            value.rig.graph = flow
            if view != .all { value.rig.matte = nil }
        }
        return copy
    }
    @ViewBuilder var body:some View {
        if let c = clip {
            VStack(alignment:.leading,spacing:8) {
                toolbar
                HStack(alignment:.top,spacing:13) {
                    left(c)
                    controls(c).frame(minWidth:264,idealWidth:276,maxWidth:322)
                }
                HStack(spacing:8) {
                    if !job.failure.isEmpty || !job.status.isEmpty { ToolStatus(job) }
                    else { ToolHint("右端から A・B・M に配線。タイトルをドラッグで移動。◇ でキーを追加します。") }
                    Spacer(minLength:4)
                    Button("元に戻す") { reset() }.buttonStyle(QuietButton()).disabled(graph == initial)
                    Button("反映") { commit(c) }.buttonStyle(MarkButton()).disabled(!warning.isEmpty)
                }
            }.onAppear { load(c) }
                .onChange(of:graph) { old,new in changed(old,new,c) }
                .onChange(of:selected) { if monitor == .shape && !hasShape { monitor = .all };version += 1 }
                .onChange(of:monitor) { zoom = 1;version += 1 }
        } else {
            ToolHint("ノードで合成する映像・図形・文字・3D のクリップを 1 本選択してください。")
        }
    }
    private var toolbar:some View {
        HStack(spacing:10) {
            Menu("作例") {
                ForEach(CompositeGraph.Example.allCases,id:\.self) { example in
                    Button(example.rawValue) { preset(example) }
                }
            }.fixedSize()
            Menu("＋ ノード") {
                ForEach(N.Family.allCases,id:\.self) { family in
                    Menu(family.rawValue) {
                        ForEach(N.Kind.allCases.filter { $0.family == family },id:\.self) { kind in
                            Button(kind.rawValue) { add(kind) }
                        }
                    }
                }
            }.fixedSize()
            Toggle("分岐",isOn:$branch).toggleStyle(.checkbox).help("出力を切り替えずにノードを追加します")
            Spacer(minLength:0)
            IconButton(symbol:"arrow.uturn.backward",name:"ノードの操作を取り消す",isEnabled:!changes.isEmpty) { undo(false) }
            IconButton(symbol:"arrow.uturn.forward",name:"ノードの操作をやり直す",isEnabled:!redo.isEmpty) { undo(true) }
            Toggle("有効",isOn:$graph.enabled).toggleStyle(.checkbox)
            Menu("ファイル") {
                Button("合成を開く…") { read() }
                Button("合成を保存…") { store() }
                Divider()
                Button("出力につながらない枝を外す") { prune() }
                Button("合成をすべて外す") { graph = CompositeGraph();selected = nil }
            }.fixedSize()
        }.lineLimit(1)
    }
    private func left(_ c:Clip) -> some View {
        GeometryReader { g in
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:6) {
                    Picker("モニター",selection:$monitor) {
                        Text("合成").tag(Monitor.all)
                        Text("選択まで").tag(Monitor.solo)
                        if hasShape { Text("輪郭").tag(Monitor.shape) }
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:225)
                    if monitor == .solo {
                        Picker("倍率",selection:$zoom) {
                            ForEach([1.0,2,4,8],id:\.self) { Text("\(Int($0))×").tag($0) }
                        }.labelsHidden().frame(width:75)
                    }
                    Spacer(minLength:3)
                    Text(graph.label(graph.output)).font(.caption).lineLimit(1).foregroundStyle(Ink.mark)
                }
                Group {
                    let copy = update(c,view:monitor)
                    if !warning.isEmpty { ToolHint(warning,warning:true).frame(maxWidth:.infinity) }
                    else if monitor == .all { DraftPreview(project:copy,frame:frame,version:version,range:c.range) }
                    else {
                        LayerViewer(project:copy,id:c.id,frame:frame,version:version,contour:monitor == .shape ? outline:nil,zoom:$zoom)
                    }
                }.frame(height:max(94,g.size.height*0.46))
                ClipScrubber(clip:c,fps:p.fps,frame:$frame)
                CompositeCanvas(graph:$graph,selected:$selected,connect:connect)
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
    @ViewBuilder private func controls(_ c:Clip) -> some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Picker("編集",selection:$selected) {
                    Text("選択なし").tag(Optional<UUID>.none)
                    ForEach(graph.nodes) { n in Text(graph.label(n.id)).tag(Optional(n.id)) }
                }.lineLimit(1)
                Button("出力にする") { graph.output = selected;monitor = .all }.buttonStyle(QuietButton())
                    .disabled(selected == graph.output)
            }
            if let i = index {
                let n = graph.nodes[i]
                let binding = Binding<CompositeNode>(get:{ graph.index(n.id).map { graph.nodes[$0] } ?? n },set:{ next in
                    if let j = graph.index(n.id) { graph.nodes[j] = next }
                })
                CompositeInspector(node:binding,graph:graph,layers:layers,time:time,go:{ t in
                    frame = (c.start+p.frames(t-(c.designOffset ?? 0))).clamped(to:c.start...(c.end-1))
                },connect:connect,duplicate:{ duplicate(n) },remove:{ remove(n) },viewShape:{ monitor = .shape })
                    .id(n.id)
            } else {
                ToolHint("「＋ ノード」で合成を追加します。最初に作例を選ぶと、配線済みの状態から変更できます。")
                Spacer()
            }
        }
    }
    private func load(_ c:Clip) {
        draft.label = "合成ノード"
        frame = editor.playhead.clamped(to:c.start...(c.end-1))
        layers = LayerChoice.choices(p,for:c)
        var g = c.rig.graph ?? CompositeGraph()
        if g.nodes.isEmpty { g.append(.input) }
        restoring = true;initial = g;graph = g;selected = g.output;changes = [];redo = []
        draft.dirty = false
    }
    private func changed(_ old:CompositeGraph,_ new:CompositeGraph,_ c:Clip) {
        version += 1;draft.dirty = initial != new
        if restoring { restoring = false;lastChange = .distantPast }
        else {
            if Date().timeIntervalSince(lastChange) > 0.36 || old.nodes.count != new.nodes.count || old.output != new.output {
                changes.append(old)
                if changes.count > 50 { changes.removeFirst() }
            }
            lastChange = Date();redo = []
        }
        do {
            try new.validate()
            if old.links != new.links || !warning.isEmpty { try update(c).validateLayers() }
            warning = "";job.failure = "";job.status = ""
        } catch { warning = error.localizedDescription }
    }
    private func undo(_ forward:Bool) {
        let next:CompositeGraph?
        if forward { next = redo.popLast() } else { next = changes.popLast() }
        guard let next else { return }
        if forward { changes.append(graph) } else { redo.append(graph) }
        restoring = true;graph = next
        if index == nil { selected = graph.output }
    }
    private func reset() {
        restoring = graph != initial;graph = initial;selected = graph.output;changes = [];redo = []
        monitor = .all;warning = "";job.failure = "";job.status = ""
    }
    private func preset(_ example:CompositeGraph.Example) {
        var flow = CompositeGraph.example(example,duration:p.seconds(clip?.duration ?? 1),layer:layers.first?.id)
        if let offset = clip?.designOffset,offset != 0 {
            for i in flow.nodes.indices {
                let n = flow.nodes[i]
                flow.nodes[i].curves = n.curves.mapValues { $0.timed { $0+offset } }
                flow.nodes[i].contour?.keys = (n.contour?.keys ?? []).map { item in
                    var q = item;q.seconds += offset;return q
                }
            }
        }
        graph = flow;selected = flow.output;monitor = .all
    }
    private func add(_ kind:N.Kind) {
        guard graph.nodes.count < 96 else { job.failure = "合成は 96 ノードまでです。";return }
        let side = kind.family == .source && !graph.nodes.isEmpty
        let id = graph.append(kind,after:selected,branch:branch || side)
        if kind == .layer { graph.nodes[graph.nodes.count-1].layer = layers.first?.id }
        selected = id;branch = false
        if side { monitor = .solo }
    }
    private func duplicate(_ node:N) {
        guard graph.nodes.count < 96 else { job.failure = "合成は 96 ノードまでです。";return }
        var copy = node;copy.id = UUID();copy.top += 78
        while graph.nodes.contains(where:{ abs($0.left-copy.left)<122 && abs($0.top-copy.top)<65 }) { copy.top += 78 }
        graph.nodes.append(copy);selected = copy.id;monitor = .solo
    }
    private func remove(_ n:N) {
        graph.remove(n.id);selected = n.a ?? graph.output ?? graph.nodes.first?.id
    }
    private func connect(_ source:UUID?,_ target:UUID,_ port:N.Port) {
        do { try graph.connect(source,to:target,port:port);selected = target }
        catch { job.failure = error.localizedDescription }
    }
    private func prune() {
        do { try graph.discardDisconnected();if index == nil { selected = graph.output } }
        catch { job.failure = error.localizedDescription }
    }
    private func commit(_ c:Clip) {
        job.perform {
            var rig = c.rig;rig.graph = graph.nodes.isEmpty || graph.output == nil ? nil:graph
            try editor.apply("合成ノード") { try $0.setRig(c.id,rig) }
            initial = graph;draft.dirty = false;monitor = .all
            return rig.graph == nil ? "合成を外しました。":"\(graph.nodes.count) ノードを反映しました。"
        }
    }
    private func read() {
        job.perform {
            guard let url = ToolFile.choose(["komaflow"]) else { return "" }
            let next = try CompositeGraph.read(Data(contentsOf:url,options:.mappedIfSafe))
            graph = next;selected = graph.output;monitor = .all
            return "別レイヤーの素材をこの作品で選び直してください。"
        }
    }
    private func store() {
        job.perform { try ToolFile.save(graph.archive(),"合成","komaflow") ?? "" }
    }
}
