import KomaCore
import KomaRender
import SwiftUI

struct ControllerTool:View {
    private enum Tab:String,CaseIterable { case links = "リンク",dials = "スライダー",audio = "音 → キー",instance = "差し替え" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var job = ToolTask()
    @State private var tab = Tab.links
    @State private var controls = LayerControls()
    @State private var overrides = InstanceValues()
    @State private var layers = [LayerChoice]()
    @State private var sources = [UUID:[Clip]]()
    @State private var from:UUID?
    @State private var input = RigParameter.signal(.progress)
    @State private var target = RigParameter.motion(.opacity)
    @State private var frame = 0
    @State private var version = 0
    @State private var error = ""
    @State private var evaluator:RenderPlan?
    private var p:Project { editor.project }
    private var time:Double { c.map { $0.designTime(Double(frame-$0.start),fps:p.fps) } ?? 0 }
    private var c:Clip? { editor.visualTarget }
    private var picked:PropertyLink? { controls.bindings.first(where:{ $0.target == target }) }
    private func clip(_ original:Clip) -> Clip {
        var next = original;next.controls = controls;next.rig.overrides = overrides.empty ? nil:overrides
        return next
    }
    private func candidate(_ next:Clip) -> Project {
        var copy = p
        copy.update(next.id) { $0.rig = next.rig }
        return copy
    }
    private func source(_ next:Clip,_ key:UUID?) -> Clip {
        if let key,let split = sources[key] {
            return split.first { $0.range.contains(frame) } ?? split.first ?? next
        }
        return next
    }
    var body:some View {
        if let original = c {
            let next = clip(original)
            VStack(spacing:11) {
                HStack(spacing:10) {
                    Picker("種類",selection:$tab) {
                        ForEach(Tab.allCases.filter { $0 != .instance || original.sequenceID != nil },id:\.self) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:405)
                    Spacer()
                    Button("元に戻す") { load(original) }.buttonStyle(QuietButton()).disabled(!draft.dirty)
                    Button("反映") { commit(original) }.buttonStyle(MarkButton()).disabled(!error.isEmpty || !draft.dirty)
                }.disabled(job.working)
                HStack(alignment:.top,spacing:14) {
                    left(next)
                    ScrollView {
                        VStack(alignment:.leading,spacing:11) {
                            switch tab {
                            case .links:linkEditor(next)
                            case .dials:dials(next)
                            case .audio:AudioKeyPanel(job:job,project:p,clip:next,apply:{ add($0,auto:true) })
                            case .instance:
                                if let child = p.sequenceBank?.first(where:{ $0.id == original.sequenceID }) {
                                    OverridePanel(sequence:child,overrides:$overrides,rendered:original.renderedVideo != nil)
                                }
                            }
                        }.padding(.trailing,3)
                    }.frame(minWidth:309,idealWidth:331,maxWidth:440).disabled(job.working)
                }
                if !job.status.isEmpty || !job.failure.isEmpty || job.working {
                    ToolStatus(job).frame(maxWidth:.infinity,alignment:.leading)
                } else if !error.isEmpty { ToolHint(error,warning:true).frame(maxWidth:.infinity,alignment:.leading) }
            }.onAppear { load(original) }
                .onChange(of:controls) { before,after in changed(original,validate:before.sources != after.sources) }
                .onChange(of:overrides) { changed(original,validate:false) }
        } else { ToolHint("制御したい映像、タイトル、図形、3D、複合クリップのいずれかを選択してください。") }
    }
    private func left(_ next:Clip) -> some View {
        GeometryReader { g in
            VStack(alignment:.leading,spacing:8) {
                if error.isEmpty {
                    DraftPreview(project:candidate(next),frame:frame,version:version,range:next.range)
                        .frame(height:g.size.height*0.49)
                } else { ToolHint(error,warning:true).frame(height:g.size.height*0.49) }
                ClipScrubber(clip:next,fps:p.fps,frame:$frame)
                HStack {
                    Text("連動中  \(controls.bindings.count)").font(.caption.bold()).foregroundStyle(Ink.dim)
                    Spacer()
                    if let value = evaluator?.evaluated(next.id,frame:Double(frame)),
                       let out = target.read(value,frame:Double(frame),rate:p.fps) {
                        Text(target.name(next)+"  "+String(format:"%.4f",out)).font(.caption.monospacedDigit()).foregroundStyle(Ink.mark).lineLimit(1)
                    }
                }
                if controls.bindings.isEmpty {
                    ToolHint("左の入力から右の出力へ線を引くとリンクします。まずは下の作例で再生してみましょう。")
                    HStack(spacing:6) {
                        Button("徐々に拡大") { example(.progress,.motion(.scale),0.25,1) }
                        Button("拍で光る") { example(.beat,.look(.exposure),0.7,0) }
                        Button("ゆっくり回転") { example(.time,.motion(.rotation),36,0) }
                    }.buttonStyle(QuietButton()).disabled(job.working)
                } else {
                    ScrollView {
                        LazyVStack(spacing:3) {
                            ForEach(controls.bindings) { b in
                                let name = b.input.name(source(next,b.source))
                                HStack(spacing:6) {
                                    Button {
                                        from = b.source;input = b.input;target = b.target;tab = .links
                                    } label:{
                                        HStack(spacing:5) {
                                            if b.source != nil { Image(systemName:"square.2.layers.3d") }
                                            Text(name).truncationMode(.middle)
                                            Image(systemName:"arrow.right").foregroundStyle(Ink.dim)
                                            Text(b.target.name(next)).truncationMode(.middle)
                                            Spacer(minLength:2)
                                        }.lineLimit(1).foregroundStyle(b.enabled ? (b.target == target ? Ink.mark:Ink.text):Ink.dim)
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    IconButton(symbol:b.enabled ? "eye":"eye.slash",name:"リンクを有効・無効にする") {
                                        if let i = index(b.id) { controls.bindings[i].enabled.toggle() }
                                    }
                                    IconButton(symbol:"xmark",name:"リンクを外す") { controls.bindings.removeAll { $0.id == b.id } }
                                }.font(.caption).padding(.horizontal,5)
                                    .background(b.target == target ? Ink.mark.opacity(0.09):Ink.raised,in:RoundedRectangle(cornerRadius:5))
                            }
                        }
                    }.disabled(job.working)
                }
                Spacer(minLength:0)
            }
        }
    }
    private func index(_ id:UUID) -> Int? { controls.bindings.firstIndex { $0.id == id } }
    @ViewBuilder private func linkEditor(_ next:Clip) -> some View {
        let src = source(next,from)
        LayerPicker(label:"参照元",value:Binding(get:{ from },set:{ id in
            from = id
            if !RigParameter.available(source(next,id),inputs:true).contains(input) { input = .signal(.progress) }
        }),choices:layers,empty:"このクリップ（リンク前）")
        LinkSockets(source:src,destination:next,input:$input,port:$target,connect:connect)
        let bound = picked != nil && picked?.input == input && picked?.source == from
        let valid = (from.map { sources[$0] != nil } ?? true) && RigParameter.available(src,inputs:true).contains(input) &&
                     RigParameter.available(next,inputs:false).contains(target)
        HStack(spacing:6) {
            Text(input.name(src)+"  →  "+target.name(next)).lineLimit(2).font(.caption).foregroundStyle(Ink.mark)
            Spacer(minLength:4)
            if !bound {
                Button(picked == nil ? "リンク":"付け替え") { connect(input,target) }.buttonStyle(QuietButton()).disabled(!valid)
            }
        }
        if !valid { ToolHint("参照元か対象が見つかりません。左右の項目を選び直してください。",warning:true) }
        if let link = picked,bound {
            let binding = Binding<PropertyLink>(get:{ index(link.id).map { controls.bindings[$0] } ?? link },
                                                set:{ new in if let i = index(link.id) { controls.bindings[i] = new } })
            LinkFormula(value:binding).id(link.id)
        } else {
            ToolHint("項目をドラッグして配線するか、両側を選び「リンク」を押します。出力ごとに 1 本つなげます。")
            ToolHint("矢印で入力と出力をめくれます。入力・出力メニューからも直接選べます。")
        }
    }
    @ViewBuilder private func dials(_ next:Clip) -> some View {
        HStack {
            Text("公開する値").font(.subheadline.bold())
            Spacer()
            Button("＋ スライダー") { add(ControlDial("調整 \(controls.dials.count+1)"),auto:false) }.buttonStyle(QuietButton())
        }
        ToolHint("◇ でキーを追加。公開にすると複合クリップの配置ごとにこの値を差し替えられます。")
        ForEach(controls.dials) { dial in
            let value = Binding<ControlDial>(get:{ controls.dials.first(where:{ $0.id == dial.id }) ?? dial },
                                             set:{ item in
                if let i = controls.dials.firstIndex(where:{ $0.id == dial.id }) { controls.dials[i] = item }
            })
            DialEditor(dial:value,time:time,go:{ t in
                frame = (next.start+Int(((t-(next.designOffset ?? 0))*Double(p.fps)).rounded())).clamped(to:next.start...(next.end-1))
            },use:{ from = nil;input = .dial(dial.id);tab = .links },remove:{
                controls.bindings.removeAll { $0.source == nil && $0.input == .dial(dial.id) }
                controls.dials.removeAll { $0.id == dial.id }
                if input == .dial(dial.id) { input = .signal(.progress) }
            })
        }
        if controls.dials.isEmpty { Button("音からスライダーを作る") { tab = .audio }.buttonStyle(QuietButton()) }
    }
    private func connect(_ x:RigParameter,_ y:RigParameter) {
        input = x;target = y
        if let i = controls.bindings.firstIndex(where:{ $0.target == y }) {
            controls.bindings[i].input = x;controls.bindings[i].source = from;controls.bindings[i].enabled = true
        } else { controls.bindings.append(PropertyLink(y,source:from,input:x)) }
    }
    private func example(_ signal:RigParameter.Signal,_ property:RigParameter,_ scale:Double,_ offset:Double) {
        from = nil;tab = .links;connect(.signal(signal),property)
        if let i = controls.bindings.firstIndex(where:{ $0.target == property }) {
            controls.bindings[i].scale = scale;controls.bindings[i].offset = offset
        }
    }
    private func add(_ dial:ControlDial,auto:Bool) {
        guard controls.dials.count < 64 else { job.failure = "スライダーは 64 個までです。";return }
        controls.dials.append(dial)
        if auto {
            from = nil;input = .dial(dial.id)
            if !controls.bindings.contains(where:{ $0.target == .motion(.scale) }) {
                connect(input,.motion(.scale))
                if let i = controls.bindings.indices.last { controls.bindings[i].scale = 0.18;controls.bindings[i].operation = .add }
            }
        }
        tab = .dials
    }
    private func load(_ c:Clip) {
        draft.label = "プロパティのリンク"
        frame = editor.playhead.clamped(to:c.start...(c.end-1))
        controls = c.controls;overrides = c.rig.overrides ?? InstanceValues()
        layers = LayerChoice.choices(p,for:c)
        let wanted = Set(layers.map(\.id) + controls.sources)
        sources = Dictionary(grouping:p.videoTracks.filter { !$0.isHidden }.flatMap(\.clips).filter { wanted.contains($0.layerKey) && $0.isEnabled },by:\.layerKey)
        if let b = controls.bindings.first { from = b.source;input = b.input;target = b.target }
        else { from = nil;input = .signal(.progress);target = .motion(.opacity) }
        if c.sequenceID != nil && tab == .links && controls.empty { tab = .instance }
        changed(c,validate:true)
    }
    private func changed(_ original:Clip,validate:Bool) {
        draft.dirty = controls != original.controls || overrides != (original.rig.overrides ?? InstanceValues())
        if !job.working { job.status = "";job.failure = "" }
        version += 1
        do {
            let copy = candidate(clip(original))
            try controls.validate();try overrides.validate()
            if validate || !error.isEmpty { try copy.validateLayers() }
            evaluator = RenderPlan(copy);error = ""
        } catch let issue { error = issue.localizedDescription;evaluator = nil }
    }
    private func commit(_ c:Clip) {
        job.perform {
            let rig = clip(c).rig
            try editor.apply("プロパティのリンク") { try $0.setRig(c.id,rig) }
            draft.dirty = false
            return "リンクと公開値を反映しました。"
        }
    }
}

