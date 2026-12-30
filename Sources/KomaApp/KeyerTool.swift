import SwiftUI
import KomaCore
import KomaRender

struct KeyerTool:View {
    private enum Tab:String,CaseIterable { case pull = "抽出",matte = "境界",spill = "色かぶり",links = "マット" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var changes
    @State private var key = ScreenKeyer()
    @State private var initial = ScreenKeyer()
    @State private var job = ToolTask()
    @State private var frame = 0
    @State private var revision = 0
    @State private var zoom = 1.0
    @State private var tab = Tab.pull
    @State private var view = ScreenKeyer.View.output
    @State private var append = false
    @State private var layers = [LayerChoice]()
    @State private var warning = ""
    private var p:Project { editor.project }
    private var clip:Clip? { editor.visualTarget }
    private var time:Double { clip.map { $0.designTime(Double(frame-$0.start),fps:p.fps) } ?? 0 }
    private var current:Binding<ScreenKeyer.Pull> {
        Binding(get:{ key.sample(time) },set:{ value in
            var v = value
            if v.floor >= v.ceiling { v.floor = max(0,v.ceiling-0.001);v.ceiling = max(v.ceiling,v.floor+0.001) }
            if key.keys.isEmpty { key.pull = v } else { key.record(time,v) }
        })
    }
    private var marking:Bool { key.keys.contains { abs($0.seconds-time) < 0.000001 } }
    private func project(_ c:Clip) -> Project {
        var copy = p,item = key
        if view != .output { item.enabled = true;item.view = view }
        copy.update(c.id) { $0.rig.keyer = item;$0.chromaKey.isEnabled = false }
        return copy
    }
    @ViewBuilder var body:some View {
        if let c = clip {
            VStack(spacing:10) {
                HStack(alignment:.top,spacing:12) {
                    left(c)
                    VStack(alignment:.leading,spacing:12) {
                        Picker("調整",selection:$tab) {
                            ForEach(Tab.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden()
                        SteadyScroll {
                            VStack(alignment:.leading,spacing:9) {
                                switch tab {
                                case .pull:extract
                                case .matte:edges
                                case .spill:spill
                                case .links:links
                                }
                            }.padding(.trailing,4)
                        }
                    }.frame(width:279)
                }
                HStack(spacing:9) {
                    Button("開く…") { read() }.buttonStyle(QuietButton())
                    Button("設定を保存…") { store() }.buttonStyle(QuietButton())
                    if c.composite?.keyer != nil {
                        Button("効果を外す") { apply(c,remove:true) }.buttonStyle(QuietButton())
                    }
                    Spacer()
                    Button("編集を戻す") { key = initial;view = .output }.buttonStyle(QuietButton()).disabled(key == initial)
                    Button("クリップに反映") { apply(c) }.buttonStyle(MarkButton()).disabled(!warning.isEmpty || job.working)
                }
            }.onAppear { load(c) }
                .onChange(of:key) { changed(c) }
                .onChange(of:view) { revision += 1 }
        } else {
            ToolHint("映像トラックで、背景を抜くクリップを 1 本選んでください。")
        }
    }

    private func left(_ c:Clip) -> some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:7) {
                Picker("表示",selection:$view) {
                    ForEach(ScreenKeyer.View.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.frame(width:142)
                Spacer()
                if view != .output {
                    Picker("倍率",selection:$zoom) {
                        ForEach([1.0,2,4,8],id:\.self) { Text("\(Int($0))×").tag($0) }
                    }.labelsHidden().frame(width:76)
                }
                Button { view = view == .source ? .output:.source } label:{
                    Label("採取",systemImage:"eyedropper")
                }.buttonStyle(QuietButton()).foregroundStyle(view == .source ? Ink.mark:Ink.text)
                Button("合成") { view = .output }.buttonStyle(QuietButton())
            }
            let copy = project(c)
            if !warning.isEmpty {
                ToolHint(warning,warning:true).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if view == .output {
                DraftPreview(project:copy,frame:frame,version:revision,range:c.range)
            } else {
                LayerViewer(project:copy,id:c.id,frame:frame,version:revision,pick:view == .source ? pick:nil,zoom:$zoom)
            }
            ClipScrubber(clip:c,fps:p.fps,frame:$frame)
            timing(c)
            if view == .source {
                ToolHint("背景の色をクリック。範囲をドラッグすると、色域では最大 8 色を採取します。⌥ ドラッグで拡大中の位置を変更。")
            } else if let id = key.plate,!layers.contains(where:{ $0.id == id && $0.ranges.contains(where:{ $0.contains(frame) }) }) {
                ToolHint("現在のコマに背景参照がありません。背景差分は元の映像を表示します。",warning:true)
            } else if !key.keys.isEmpty {
                ToolHint("抽出色・しきい値・移行幅・境界・色抜き量の変更は、今のコマにキーを追加します。")
            } else if c.chromaKey.isEnabled {
                ToolHint("反映時に従来のグリーンバック設定をこの効果に置き換えます。")
            } else {
                ToolHint("「採取」で背景を選び、「マット」で白が残る範囲を確認します。市松では半透明の縁を確認できます。")
            }
            if !job.status.isEmpty || !job.failure.isEmpty { ToolStatus(job) }
        }.frame(maxWidth:.infinity)
    }

    private func timing(_ c:Clip) -> some View {
        let prev = key.keys.last { $0.seconds < time-0.000001 }
        let next = key.keys.first { $0.seconds > time+0.000001 }
        return HStack(spacing:8) {
            IconButton(symbol:"chevron.left",name:"前のキー") { if let prev { go(c,prev.seconds) } }.disabled(prev == nil)
            Button(marking ? "キーを削除":"キーを追加") {
                let v = current.wrappedValue
                if marking {
                    key.keys.removeAll { abs($0.seconds-time) < 0.000001 }
                    if key.keys.isEmpty { key.pull = v }
                } else { key.record(time,v) }
            }.buttonStyle(QuietButton())
            IconButton(symbol:"chevron.right",name:"次のキー") { if let next { go(c,next.seconds) } }.disabled(next == nil)
            Text("\(key.keys.count) 点").font(.caption).foregroundStyle(Ink.dim)
            Spacer(minLength:1)
            Toggle("有効",isOn:$key.enabled)
            Toggle("白黒で出力",isOn:Binding(get:{ key.view == .alpha },set:{ key.view = $0 ? .alpha:.output }))
        }.toggleStyle(.checkbox).font(.system(size:12)).lineLimit(1)
    }
    private func go(_ c:Clip,_ t:Double) {
        frame = min(max(c.start,c.start+p.frames(t-(c.designOffset ?? 0))),c.end-1)
    }

    @ViewBuilder private var extract:some View {
        HStack {
            Menu("初期設定") {
                ForEach(ScreenKeyer.Preset.allCases,id:\.self) { option in
                    Button(option.rawValue) { preset(option) }
                }
            }.fixedSize()
            Picker("方式",selection:$key.mode) {
                ForEach(ScreenKeyer.Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
        }
        if key.mode == .screen || key.mode == .hue {
            ColorRow(label:"抜く色",value:current.color)
            if key.mode == .hue {
                HStack(spacing:5) {
                    Toggle("追加採取",isOn:$append).toggleStyle(.checkbox)
                    ForEach(key.samples.indices,id:\.self) { i in
                        let color = key.samples[i]
                        Button { if key.samples.indices.contains(i) { key.samples.remove(at:i) } } label:{
                            Circle().fill(Color(color)).overlay(Circle().stroke(.white.opacity(0.3))).frame(width:16,height:16)
                        }.buttonStyle(.plain).help("クリックで "+color.hex+" を外す")
                    }
                    Spacer()
                }.frame(height:22)
            }
        }
        StudioSlider("しきい値",current.threshold,0...1,step:0.001)
        StudioSlider("移行幅",current.softness,0...1,step:0.001)
        if key.mode == .hue || key.mode == .screen { StudioSlider("影の許容",$key.shadows,0...1) }
        if key.mode == .screen { StudioSlider("色バランス",$key.balance,0...1) }
        Toggle("マットを反転",isOn:$key.invert).toggleStyle(.checkbox)
        if key.mode != .luma { reference }
        if key.mode == .luma {
            ToolHint("暗部を透明にします。白背景は初期設定の「白を抜く」を使います。")
        } else if key.mode == .difference {
            ToolHint("同じ画角で人物のいない背景を同じ時間の別トラックに置き、「背景」で指定します。")
        } else if key.mode == .screen {
            ToolHint("緑・青などの色の強さで透け具合を推定します。髪や薄い布には「髪と透過」から始めます。")
        }
    }
    @ViewBuilder private var edges:some View {
        StudioSlider("黒の締め",current.floor,0...max(0.001,current.wrappedValue.ceiling-0.001),step:0.001)
        StudioSlider("白の締め",current.ceiling,min(0.999,current.wrappedValue.floor+0.001)...1,step:0.001)
        StudioSlider("中間調",current.gamma,0.1...8)
        StudioSlider("縮小",current.shrink,-24...24,step:0.1)
        StudioSlider("ぼかし",current.blur,0...24,step:0.1)
        StudioSlider("前ぼかし",$key.denoise,0...16,step:0.1)
        Toggle("点状のノイズを除去",isOn:$key.median).toggleStyle(.checkbox)
        Button("縁を点検") { view = .fringe }.buttonStyle(QuietButton())
        ToolHint("縮小は負の値で拡張。幅の単位は短辺 1080 px 換算です。縁では半透明の部分を白く表示します。")
    }
    @ViewBuilder private var spill:some View {
        StudioSlider("色抜き",current.spill,0...1)
        StudioSlider("奥行き",$key.spillRange,0...1)
        StudioSlider("色の復元",current.rebuild,0...1)
        StudioSlider("明るさ",$key.protectLights,0...1)
        ColorRow(label:"補色",value:$key.tint)
        Button("取り除いた色を見る") { view = .spill }.buttonStyle(QuietButton())
        ToolHint("色抜きの奥行きが大きいほど不透明な内側まで補正します。色の復元は背景と混じった縁から背景色を差し引きます。")
    }
    @ViewBuilder private var reference:some View {
        LayerPicker(label:"背景",value:$key.plate,choices:layers,empty:key.still != nil ? "保存した静止画":(key.mode == .difference ? "選んでください":"抽出色を使用"))
        HStack {
            Button(key.still == nil ? "今のコマを背景に":"参照画像を撮り直す") { capture() }.buttonStyle(QuietButton()).disabled(job.working)
            if key.still != nil {
                Button("外す") { key.still = nil }.buttonStyle(QuietButton())
                Text("静止画").font(.caption).foregroundStyle(Ink.mark)
            }
        }
        if key.plate != nil { Toggle("参照レイヤーを単独で映さない",isOn:$key.hidePlate).toggleStyle(.checkbox) }
    }
    @ViewBuilder private var links:some View {
        if key.mode != .luma { reference }
        mask("残す範囲",$key.keep)
        mask("消す範囲",$key.remove)
        ToolHint("図形や白黒のレイヤーを補助マットに使います。同じ位置は「消す」が優先です。")
    }
    private func mask(_ label:String,_ value:Binding<LayerMatte?>) -> some View {
        ToolBlock(label) {
            LayerPicker(label:"参照先",value:Binding(get:{ value.wrappedValue?.source },set:{ id in
                value.wrappedValue = id.map { LayerMatte($0,mode:value.wrappedValue?.mode ?? .alpha) }
            }),choices:layers)
            if let item = Binding(value) {
                Picker("使う値",selection:item.mode) {
                    ForEach(MatteMode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("参照レイヤーを隠す",isOn:item.hideSource).toggleStyle(.checkbox)
            }
        }
    }

    private func capture() {
        guard let clip else { return }
        let project = p,at = frame
        job.run("背景を取り込み中…") { _ in
            let data = try await ScreenSampling.plate(project,for:clip.id,at:at)
            try Task.checkCancellation()
            key.plate = nil;key.still = data
            if key.mode == .luma { key.mode = .difference }
            return Timecode.smpte(at,fps:project.fps)+" の画像を背景に設定しました。"
        }
    }
    private func pick(_ image:CGImage,_ area:CGRect) {
        let many = key.mode == .hue
        let samples = ScreenSampling.swatches(image,in:area,limit:many ? 8:1)
        guard let first = samples.first else { return }
        if key.mode == .luma {
            var v = current.wrappedValue
            v.threshold = (first.luminance-(key.invert ? v.softness:0)).clamped(to:0...1)
            current.wrappedValue = v
        } else {
            if key.mode == .difference { key.mode = .hue }
            if !append || key.mode != .hue {
                current.color.wrappedValue = first
                key.samples = Array(samples.dropFirst())
            } else {
                guard key.samples.count < 7 else { job.failure = "色は合計 8 色までです。追加色をクリックすると外せます。";return }
                key.samples += samples.prefix(7-key.samples.count)
            }
        }
        if !append { view = .check }
        job.failure = ""
    }
    private func preset(_ option:ScreenKeyer.Preset) {
        var v = ScreenKeyer(option)
        v.plate = key.plate;v.hidePlate = key.hidePlate;v.keep = key.keep;v.remove = key.remove;v.still = key.still
        key = v;append = false;view = .check
    }
    private func load(_ c:Clip) {
        changes.label = "キーイング"
        frame = editor.playhead.clamped(to:c.start...(c.end-1))
        layers = LayerChoice.choices(p,for:c)
        var start = c.rig.keyer ?? ScreenKeyer()
        if c.chromaKey.isEnabled,c.rig.keyer == nil {
            start.pull.color = c.chromaKey.color
            start.pull.threshold = c.chromaKey.tolerance*0.55;start.pull.softness = c.chromaKey.softness*0.4
            start.pull.spill = c.chromaKey.spill
        }
        key = start;initial = start;changes.dirty = false;revision += 1
    }
    private func changed(_ c:Clip) {
        revision += 1;changes.dirty = key != initial
        do {
            guard key.mode != .difference || key.still != nil || key.plate != nil else {
                throw StudioError("別レイヤーを選ぶか、人物のいないコマで「今のコマを背景に」を押してください。")
            }
            try key.validate()
            if key.links != initial.links { try project(c).validateLayers() }
            warning = ""
        } catch { warning = error.localizedDescription }
    }
    private func apply(_ c:Clip,remove:Bool = false) {
        job.perform {
            var rig = c.rig
            rig.keyer = remove ? nil:key
            try editor.apply(remove ? "キーイングを外す":"キーイング") { copy in
                try copy.setRig(c.id,rig)
                if !remove { copy.update(c.id) { $0.chromaKey.isEnabled = false } }
            }
            view = .output
            if remove { key = ScreenKeyer() }
            initial = key;changes.dirty = false;revision += 1
            return remove ? "効果を外しました。":"クリップに反映しました。"
        }
    }
    private func store() {
        job.perform {
            var copy = key
            copy.keep = nil;copy.remove = nil;copy.plate = nil;copy.still = nil
            try copy.validate()
            return try ToolFile.save(JSONEncoder().encode(copy),"キーイング","komakey") ?? ""
        }
    }
    private func read() {
        job.perform {
            guard let url = ToolFile.choose(["komakey"]) else { return "" }
            let data = try Data(contentsOf:url,options:.mappedIfSafe)
            guard data.count <= 16*1024*1024 else { throw StudioError("設定が大きすぎます。") }
            var copy = try JSONDecoder().decode(ScreenKeyer.self,from:data)
            copy.keep = key.keep;copy.remove = key.remove;copy.plate = key.plate;copy.still = key.still
            try copy.validate();key = copy
            return "設定を読み込みました。マットと背景参照はこの作品の設定を使います。"
        }
    }
}
