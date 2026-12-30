import AppKit
import KomaCore
import KomaRender
import SwiftUI

struct ColorTool:View {
    enum Page:String,CaseIterable { case grade = "補正",key = "色域",window = "範囲",link = "接続",share = "保存" }
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var graph = ColorGraph()
    @Environment(ToolDraft.self) private var draft
    @State private var baseline:ColorGraph?
    @State private var active:UUID?
    @State private var frame = 0
    @State private var version = 0
    @State private var page = Page.grade
    @State private var mode = GradeMonitor.Mode.result
    @State private var job = ToolTask()
    @State private var sampleMore = false
    @State private var picked:RGBA?
    @State private var handles = true
    @State private var method = RegionTracker.Method.subject
    @State private var cubeSize = 33
    @State private var multiple = false
    @State private var loaded = false
    @State private var cdlItems = [ColorDecision]()
    @State private var cdlIndex = 0
    private var p:Project { editor.project }
    private var selected:[Clip] { p.tracks.filter { $0.kind == .video && !$0.isLocked }.flatMap(\.clips).filter { editor.selection.contains($0.id) } }
    private var clip:Clip? { editor.visualTarget ?? selected.first }
    private var time:Double { clip.map { $0.designTime(Double(frame-$0.start),fps:p.fps) } ?? 0 }
    private var index:Int { graph.nodes.firstIndex(where:{$0.id == active}) ?? max(0,graph.nodes.count-1) }
    private var current:GradeNode { graph.nodes.indices.contains(index) ? graph.nodes[index] : GradeNode() }
    private var node:Binding<GradeNode> {
        Binding(get:{current},set:{ v in
            if graph.nodes.indices.contains(index),v.id == current.id { graph.nodes[index] = v }
        })
    }
    private var value:Binding<GradeNode> {
        Binding(get:{ current.sample(time) },set:{ v in
            var changed = v
            if !v.keys.isEmpty { changed.record(time) }
            node.wrappedValue = changed
        })
    }
    private var key:Binding<ColorRange> { Binding(get:{current.key ?? ColorRange()},set:{node.key.wrappedValue = $0}) }
    private var window:Binding<GradeWindow> { Binding(get:{current.window ?? GradeWindow()},set:{node.window.wrappedValue = $0}) }
    private var area:Binding<Contour>? {
        guard page == .window,handles,current.window != nil else { return nil }
        return Binding(get:{ window.wrappedValue.path.value(at:time) },set:{ v in
            var w = window.wrappedValue
            if w.path.keys.isEmpty && w.path.track == nil { w.path.base = v }
            else { w.path.record(v,at:time) }
            window.wrappedValue = w
        })
    }
    private var picking:((RGBA)->Void)? {
        guard page == .key,current.key != nil else { return nil }
        return { v in
            picked = v
            var color = key.wrappedValue;color.pick(v,plus:sampleMore);key.wrappedValue = color
            if !sampleMore { mode = .mask }
        }
    }
    var body:some View {
        if let c = clip,let loc = p.locate(c.id),!p.tracks[loc.track].isLocked {
            HStack {
                Text(c.name.isEmpty ? "映像クリップ" : c.name).fontWeight(.medium).lineLimit(1)
                Spacer()
                Toggle("有効",isOn:$graph.enabled)
                if selected.count > 1 { Toggle("選択 \(selected.count) 本に反映",isOn:$multiple) }
                Menu("ノードを追加") {
                    ForEach(GradeNode.Kind.allCases,id:\.self) { k in
                        Button(k.rawValue) { insert(k) }
                    }
                    Divider()
                    Button("分岐して合流") { insert(.balance,parallel:true) }.disabled(graph.nodes.count > 62 || graph.nodes.isEmpty)
                    Button("同じ補正を複製") { duplicate() }.disabled(graph.nodes.isEmpty)
                }.fixedSize().disabled(graph.nodes.count >= 64 || job.working)
            }
            HStack(alignment:.top,spacing:15) {
                VStack(alignment:.leading,spacing:9) {
                    if loaded {
                        GradeMonitor(project:p,clip:c,graph:graph,index:index,frame:frame,version:version,mode:$mode,contour:area,pick:picking)
                        ClipScrubber(clip:c,fps:p.fps,frame:$frame)
                        strip
                        if !graph.nodes.isEmpty { keys(c) }
                    }
                    Spacer(minLength:0)
                }.frame(maxWidth:.infinity)
                VStack(alignment:.leading,spacing:10) {
                    Picker("ノード操作",selection:$page) {
                        ForEach(Page.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            if page == .share { library(c) }
                            else if graph.nodes.isEmpty {
                                ToolBlock("元の絵から始める") {
                                    Button("基本補正を追加") { insert(.balance) }.buttonStyle(MarkButton())
                                    Button("カメラの色を変換") { insert(.lut) }.buttonStyle(QuietButton())
                                    ToolHint("ノードは補正の単位です。「ノードを追加」から色や明るさの補正をつなぎます。")
                                }
                            } else {
                                switch page {
                                case .grade:
                                    grade
                                case .key: qualifier
                                case .window: bounds(c)
                                case .link: links(c)
                                case .share:EmptyView()
                                }
                            }
                        }.padding(.trailing,3)
                    }.id("\(page.rawValue)-\(current.id)")
                }.frame(width:305)
            }.disabled(job.working)
            HStack {
                ToolStatus(job);Spacer()
                Button("編集を戻す") { load(c) }.buttonStyle(QuietButton()).disabled(job.working)
                Button("適用して閉じる") { save(c) }.buttonStyle(MarkButton()).disabled(job.working)
            }
            .onAppear { if !loaded { load(c);loaded = true } }
            .onChange(of:graph) {
                version += 1;draft.label = "カラー補正"
                draft.dirty = baseline != nil && graph != baseline
            }
            .onChange(of:page) { if mode == .input || mode == .mask { mode = .result } }
            .onChange(of:active) { picked = nil;sampleMore = false }
        } else {
            ToolHint("映像、写真、題字、または調整レイヤーを選び、トラックのロックを外してください。複数のクリップにも同じ補正を適用できます。")
        }
    }
    private var strip:some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:7) {
                    if graph.nodes.isEmpty { Text("補正なし").foregroundStyle(Ink.dim) }
                    let used = graph.active
                    ForEach(Array(graph.nodes.enumerated()),id:\.element.id) { i,n in
                        Button {
                            active = n.id
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                HStack(spacing:4) {
                                    Text("\(i+1)").monospacedDigit().fontWeight(.semibold)
                                    Text(n.name).lineLimit(1)
                                }.foregroundStyle(i == index ? Ink.mark : Ink.text)
                                HStack(spacing:4) {
                                    Image(systemName:n.kind == .combine ? "arrow.triangle.merge" : "arrow.right")
                                    Text("入力 \(number(n.input))"+(n.kind == .combine ? "・\(number(n.second))" : ""))
                                    if n.window != nil || n.key != nil { Image(systemName:"circle.dashed") }
                                    if !n.keys.isEmpty { Text("◆") }
                                }.font(.system(size:10)).foregroundStyle(Ink.dim)
                            }.padding(8).frame(width:109,alignment:.leading)
                                .background(i == index ? Ink.mark.opacity(0.13) : Ink.panel,in:RoundedRectangle(cornerRadius:6))
                                .overlay(RoundedRectangle(cornerRadius:6).stroke(i == index ? Ink.mark : Ink.line))
                                .opacity(n.enabled && used.contains(n.id) ? 1 : 0.54)
                        }.id(n.id).buttonStyle(.plain).contextMenu {
                            Button(n.enabled ? "一時的に外す" : "有効にする") { graph.nodes[i].enabled.toggle() }
                            Button("この補正を削除") { remove(n.id) }
                        }.help(n.name + (used.contains(n.id) ? "" : "　出力につながっていません"))
                    }
                }.padding(1)
            }.frame(height:58)
                .onChange(of:active) { if let active { proxy.scrollTo(active,anchor:.center) } }
                .onAppear { if let active { proxy.scrollTo(active,anchor:.center) } }
        }
    }
    private func number(_ id:UUID?) -> String {
        graph.nodes.firstIndex(where:{$0.id == id}).map { String($0+1) } ?? "元"
    }
    private func keys(_ c:Clip) -> some View {
        let n = current,t = time
        let exists = n.keys.contains { abs($0.seconds-t) < 0.00001 }
        let earlier = n.keys.last { $0.seconds < t-1e-5 },later = n.keys.first { $0.seconds > t+1e-5 }
        return HStack {
            Button(exists ? "◆ 補正キーを外す" : "◇ 補正キーを打つ") {
                var edited = n.sample(t)
                if exists { edited.forget(t) } else { edited.record(t) }
                node.wrappedValue = edited
            }.buttonStyle(QuietButton(isOn:exists))
            .help("強さ・基本補正・ホイール・明るさの範囲・CDL を記録します。カーブ、接続、LUT と色域は全体に反映します。")
            Text("\(n.keys.count) 点").foregroundStyle(Ink.dim)
            Spacer()
            IconButton(symbol:"chevron.left",name:"前の補正",isEnabled:earlier != nil) { if let earlier { go(earlier.seconds,c) } }
            IconButton(symbol:"chevron.right",name:"次の補正",isEnabled:later != nil) { if let later { go(later.seconds,c) } }
        }
    }
    private func go(_ seconds:Double,_ c:Clip) { frame = (c.start+p.frames(seconds-(c.designOffset ?? 0))).clamped(to:c.start...(c.end-1)) }
    private func load(_ c:Clip) {
        graph = c.gradeGraph ?? ColorGraph()
        if graph.nodes.isEmpty { graph.append() }
        baseline = graph;draft.dirty = false
        active = graph.nodes.first?.id;frame = editor.playhead.clamped(to:c.start...(c.end-1))
        mode = .result;page = .grade;multiple = false
        version += 1
    }
    private func insert(_ kind:GradeNode.Kind,parallel:Bool = false) {
        if graph.nodes.isEmpty { active = graph.append(kind) }
        else { let id = current.id;active = graph.insert(kind,after:id,parallel:parallel) }
        page = kind == .combine ? .link : .grade
    }
    private func duplicate() {
        var copy = current
        let id = graph.insert(copy.kind,after:copy.id)
        if let n = graph.nodes.firstIndex(where:{$0.id == id}) {
            copy.input = graph.nodes[n].input;copy.id = id;graph.nodes[n] = copy;active = id
        }
    }
    private func remove(_ id:UUID) {
        let i = index
        graph.remove(id);active = graph.nodes.isEmpty ? nil : graph.nodes[min(i,graph.nodes.count-1)].id
    }
    private func save(_ c:Clip) {
        job.perform {
            try graph.validate()
            if graph.nodes.contains(where:{ $0.enabled && $0.kind == .lut && $0.table == nil }) {
                throw StudioError("未設定の LUT ノードがあります。変換表を選ぶか、ノードを外してください。")
            }
            let ids:Set<UUID> = multiple ? Set(selected.map(\.id)) : [c.id]
            editor.edit("カラーノード") { p in p.update(ids) { $0.gradeGraph = graph.nodes.isEmpty ? nil : graph } }
            draft.dirty = false;editor.playback.seek(frame);dismiss();return ""
        }
    }


    @ViewBuilder private var grade:some View {
        ToolBlock("") {
            HStack {
                Text("\(index+1)　\(current.name)").fontWeight(.semibold).lineLimit(1)
                Spacer()
                Toggle("有効",isOn:node.enabled).labelsHidden().help("この補正を有効にする")
                IconButton(symbol:"trash",name:"この補正を外す") { remove(current.id) }
            }
            StudioSlider("強さ",value.strength,0...1,percent:true)
        }
        switch current.kind {
        case .balance: BalanceControls(grade:value.adjustment)
        case .hue: GraphCurves(curves:node.adjustment.curves,selective:true)
        case .channels: ChannelControls(mix:node.channels)
        case .cdl:
            DecisionControls(d:value.decision)
            ToolBlock("カラー決定リスト") {
                HStack {
                    Button("読み込む…") { readDecisions() }.buttonStyle(QuietButton())
                    Button("CC を保存…") { writeCDL(.cc) }.buttonStyle(QuietButton())
                }
                if cdlItems.count > 1 {
                    Picker("補正",selection:$cdlIndex) {
                        ForEach(cdlItems.indices,id:\.self) { i in Text(cdlItems[i].label).tag(i) }
                    }.onChange(of:cdlIndex) { if cdlItems.indices.contains(cdlIndex) { value.decision.wrappedValue = cdlItems[cdlIndex] } }
                }
            }
        case .zone: ZoneControls(zone:value.zone)
        case .combine:
            ToolBlock("2 つの入力を合成") {
                inputPickers
                ToolHint("通常では強さ 0% で入力 A、100% で入力 B を表示します。色域と範囲を使うと、指定した部分だけを合成できます。")
            }
        case .lut:
            OCIOPanel(table:node.table,encoded:$graph.encodedVideo,job:job,video:clip.flatMap { p.mediaItem(for:$0)?.kind } == .video)
        case .alpha,.matte:
            ToolBlock("色域と範囲") {
                ToolHint(current.kind == .matte ? "選択部分を白、それ以外を黒で表示します。別のレイヤーの輝度マットとしても使えます。" : "選択部分を残し、それ以外を透明にします。下のトラックに背景を置いてください。")
                Button("色から選ぶ") { if current.key == nil { node.key.wrappedValue = ColorRange() };page = .key }.buttonStyle(QuietButton())
                Button("形から選ぶ") { if current.window == nil { node.window.wrappedValue = GradeWindow() };page = .window }.buttonStyle(QuietButton())
            }
        }
    }
    @ViewBuilder private var inputPickers:some View {
        let choices = Array(graph.nodes.prefix(index))
        Picker("入力 A",selection:node.input) {
            Text("元の絵").tag(UUID?.none)
            ForEach(choices) { n in Text("\(number(n.id))  \(n.name)").tag(Optional(n.id)) }
        }
        if current.kind == .combine {
            Picker("入力 B",selection:node.second) {
                Text("元の絵").tag(UUID?.none)
                ForEach(choices) { n in Text("\(number(n.id))  \(n.name)").tag(Optional(n.id)) }
            }
            Picker("合成",selection:node.mix) {
                ForEach(GradeNode.Mix.allCases,id:\.self) { k in Text(k.rawValue).tag(k) }
            }
        }
    }
    @ViewBuilder private func links(_ c:Clip) -> some View {
        ToolBlock("ノード \(index+1)") {
            TextField(current.kind.rawValue,text:node.label)
            inputPickers
            HStack {
                Button("直列に追加") { insert(.balance) }.buttonStyle(QuietButton()).disabled(graph.nodes.count > 63)
                Button("分岐と合流") { insert(.balance,parallel:true) }.buttonStyle(QuietButton()).disabled(graph.nodes.count > 62)
            }
            Button("このノードを削除") { remove(current.id) }.buttonStyle(QuietButton())
            ToolHint("出力は最後のノードです。手前の番号を入力に選べます。出力に届かないノードは薄く表示され、描画を省きます。")
        }
        if p.mediaItem(for:c)?.kind == .video {
            ToolBlock("カメラ収録値") {
                Picker("入力",selection:$graph.source) {
                    ForEach(ColorGraph.Input.allCases,id:\.self) { s in Text(s.rawValue).tag(s) }
                }
                ToolHint("タグが欠けた映像の入力色を指定できます。Log 変換を先頭に置くときは「元の符号値」を選びます。標準の色補正やフィルタはノードより先に適用されます。")
            }
        }
    }
    @ViewBuilder private var qualifier:some View {
        ToolBlock("色から範囲を選ぶ") {
            Toggle("色域を使う",isOn:Binding(get:{current.key != nil},set:{node.key.wrappedValue = $0 ? ColorRange() : nil}))
            if current.key != nil {
                HStack {
                    Button("画面から採る") { mode = .input }.buttonStyle(QuietButton(isOn:mode == .input))
                    Toggle("追加で採る",isOn:$sampleMore)
                    Spacer()
                    if let picked { Circle().fill(Color(picked)).frame(width:16,height:16).help(picked.hex) }
                }
                if mode == .input { ToolHint("左の絵をクリックしてください。選択範囲で白く見えるところに補正がかかります。") }
                Toggle("色域を反転",isOn:key.inverse)
                StudioSlider("中心色相",key.hue,0...360,step:1)
                StudioSlider("色の幅",key.width,0...180,step:1)
                StudioSlider("境界",key.softness,0...90,step:1)
                SliderBand(title:"彩度",low:key.satMin,high:key.satMax,soft:key.satSoft)
                SliderBand(title:"輝度",low:key.lumMin,high:key.lumMax,soft:key.lumSoft)
            } else { ToolHint("このノードを特定の色にだけ適用します。明るさで選ぶ場合は色の幅を 180、彩度の範囲を 0 から 100% にします。") }
        }
    }
    @ViewBuilder private func bounds(_ c:Clip) -> some View {
        ToolBlock("ウィンドウ") {
            Toggle("形で限定する",isOn:Binding(get:{current.window != nil},set:{node.window.wrappedValue = $0 ? GradeWindow() : nil}))
            if let w = current.window {
                Picker("形",selection:Binding(get:{w.path.value(at:time).shape},set:{ kind in
                    let v = Contour(kind,rect:w.path.value(at:time).bounds)
                    window.path.wrappedValue = AnimatedContour(v)
                })) {
                    ForEach(Contour.Shape.allCases,id:\.self) { s in Text(s.rawValue).tag(s) }
                }.disabled(w.path.track != nil || !w.path.keys.isEmpty)
                HStack { Toggle("輪郭",isOn:$handles);Toggle("内外を反転",isOn:window.inverse) }
                StudioSlider("ぼかす",window.feather,0...0.4,step:0.002)
                StudioSlider("広げる",window.expand,-0.25...0.25,step:0.002)
                let exists = w.path.keys.contains { abs($0.seconds-time) < 0.00001 }
                HStack {
                    Button(exists ? "◆ 形のキーを外す" : "◇ 形のキーを打つ") {
                        var path = w.path
                        if exists { path.keys.removeAll { abs($0.seconds-time) < 1e-5 } }
                        else { path.record(path.value(at:time),at:time) }
                        window.path.wrappedValue = path
                    }.buttonStyle(QuietButton(isOn:exists))
                    Spacer()
                    Text("\(w.path.keys.count) 点")
                }
                ToolHint("白い点をドラッグして形を変えます。キーや追跡を使うとそのコマの修正が記録されます。")
            }
        }
        if let w = current.window {
            ToolBlock("対象の動きを追う") {
                Picker("追跡方式",selection:$method) {
                    ForEach(RegionTracker.Method.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
                HStack {
                    Button("ここから追跡") { track(c,w) }.buttonStyle(QuietButton()).disabled(frame >= c.end-1)
                    Button("動きを解除") { window.path.wrappedValue = AnimatedContour(w.path.value(at:time)) }.buttonStyle(QuietButton())
                }
                if let trail = w.path.track {
                    let weak = trail.points.filter { $0.confidence < 0.5 }
                    Text("\(trail.points.count) 点　要確認 \(weak.count) 点").monospacedDigit()
                    if !weak.isEmpty {
                        Button("次の要確認コマへ") { if let next = weak.first(where:{$0.seconds > time+0.001}) ?? weak.first { go(next.seconds,c) } }.buttonStyle(QuietButton())
                    }
                }
            }
        }
    }
    private func track(_ c:Clip,_ w:GradeWindow) {
        var input = p
        var r = RegionEffect();r.path = w.path
        input.update(c.id) { layer in layer.gradeGraph = nil;layer.rig.regions = [r] }
        let id = r.id,f = frame,m = method
        job.run("範囲を追跡しています") { progress in
            let trajectory = try await RegionTracker.track(input,clipID:c.id,regionID:id,from:f,method:m,progress:progress)
            try Task.checkCancellation()
            var range = w.path;range.track = trajectory
            window.path.wrappedValue = range
            return "範囲の動きを記録しました。"
        }
    }


    @ViewBuilder private func library(_ c:Clip) -> some View {
        ToolBlock("ノードごと保存") {
            ToolHint("LUT、色域、ウィンドウ、追跡、キー、接続をまとめた .komalook です。別のクリップに読み込むと編集中のノードを置き換えます。")
            HStack {
                Button("ルックを開く…") { readLook() }.buttonStyle(QuietButton())
                Button("ルックを保存…") { job.perform { try ToolFile.save(graph.archive(),p.name+"-ルック","komalook") ?? "" } }.buttonStyle(QuietButton())
            }
            Button("補正をすべて外す") { graph = ColorGraph();active = nil }.buttonStyle(QuietButton()).disabled(graph.nodes.isEmpty)
        }
        ToolBlock("他のソフトに渡す") {
            Picker("3D LUT",selection:$cubeSize) {
                ForEach([17,33,65],id:\.self) { Text("\($0)³").tag($0) }
            }.pickerStyle(.segmented)
            Button("このコマの色を .cube に保存…") { writeCube() }.buttonStyle(QuietButton(wide:true)).disabled(graph.nodes.isEmpty || !graph.enabled)
            ToolHint("ノード内の色変換を格子状に記録します。位置や透明度に依存する処理は保存できません。通常のインスペクタでの補正は含みません。")
            if graph.nodes.contains(where:{$0.kind == .cdl}) {
                Button("CDL ノードをまとめて保存…") { writeCDL(.ccc) }.buttonStyle(QuietButton())
            }
        }
    }
    private func readLook() {
        guard let file = ToolFile.choose(["komalook"]) else { return }
        job.run("ルックを読み込んでいます") { _ in
            let new = try await Task.detached { try ColorGraph.read(Data(contentsOf:file,options:.mappedIfSafe)) }.value
            try Task.checkCancellation()
            graph = new;active = new.nodes.first?.id;page = .grade
            return "「\(file.lastPathComponent)」を開きました。"
        }
    }
    private func writeCube() {
        let g = graph,t = time,n = cubeSize,title = p.name+"-Look"
        guard let destination = ToolFile.destination(title,"cube") else { return }
        job.run("変換表を作っています") { _ in
            let data = try await Task.detached { try LookExchange.write(LookExchange.bake(g,seconds:t,dimension:n,title:title)) }.value
            try Task.checkCancellation()
            try ExchangeFiles.write(data,to:destination,extension:"cube",replace:true)
            return "「\(destination.lastPathComponent)」を保存しました。"
        }
    }
    private func readDecisions() {
        guard let file = ToolFile.choose(["cc","ccc","cdl"]) else { return }
        job.perform {
            let items = try ColorDecision.read(Data(contentsOf:file,options:.mappedIfSafe))
            cdlItems = items;cdlIndex = 0;value.decision.wrappedValue = items[0]
            return "補正を \(items.count) 件読み込みました。"
        }
    }
    private func writeCDL(_ format:ColorDecision.Format) {
        let list = format == .cc ? [value.wrappedValue.decision] : graph.nodes.filter { $0.kind == .cdl }.map { $0.sample(time).decision }
        job.perform { try ToolFile.save(ColorDecision.write(list,as:format),p.name+"-CDL",format.rawValue) ?? "" }
    }
}

private struct SliderBand:View {
    let title:String
    @Binding var low:Double
    @Binding var high:Double
    @Binding var soft:Double
    var body:some View {
        Divider()
        StudioSlider(title+" 下限",Binding(get:{low},set:{low = min(high,$0)}),0...1,percent:true)
        StudioSlider(title+" 上限",Binding(get:{high},set:{high = max(low,$0)}),0...1,percent:true)
        StudioSlider("境界", $soft,0...1,percent:true)
    }
}

