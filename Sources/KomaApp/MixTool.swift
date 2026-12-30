import SwiftUI
import KomaCore

struct MixTool: View {
    @Environment(Editor.self) private var editor
    @State private var role = AudioRole.voice
    @State private var effects = false
    private var s:ChannelStrip { editor.project.mix[role] }
    private func bind<T>(_ path:WritableKeyPath<ChannelStrip,T>,_ label:String) -> Binding<T> {
        .init(get:{s[keyPath:path]},set:{ v in
            editor.edit(role.label+"・"+label,merging:true) { $0.mix[role][keyPath:path] = v }
        })
    }
    var body:some View {
        VStack(spacing:12) {
            HStack {
                Picker("役割",selection:$role) {
                    ForEach(AudioRole.allCases,id:\.self) { Text($0.label).tag($0) }
                }.frame(maxWidth:220)
                Picker("",selection:$effects) {
                    Text("カーブ").tag(false); Text("音質と空間").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width:188)
                Spacer()
                Toggle("ソロ",isOn:bind(\.solo,"ソロ")).toggleStyle(.button)
                Toggle("バイパス",isOn:bind(\.bypass,"バイパス")).toggleStyle(.button)
            }
            SoundTransport()
            if !editor.project.renderTimeline.soundingRoles.contains(role) {
                ToolHint(s.mute ? "この役割はミュートされています。" : "現在この役割の音は鳴りません。クリップの役割とソロを確認してください。",warning:true)
            } else if s.bypass { ToolHint("バイパス中です。カーブと音質の調整を一時停止しています。") }
            ScrollView {
                if effects { room } else { RidePanel(role:role).id(role) }
            }
        }
        .padding(18)
        .onAppear { role = editor.single?.audio.role ?? editor.project.renderTimeline.soundingRoles.first ?? .voice }
        .onChange(of:role) { _,_ in editor.playback.pause() }
        .onDisappear { editor.playback.pause() }
    }
    private var room:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(alignment:.top) {
                ToolBlock("声と低域") {
                    StudioSlider("低域を切る Hz",bind(\.rack.highPass,"低域"),0...1200,step:1)
                    StudioSlider("ゲート dB",bind(\.rack.gate,"ゲート"),-90...0,step:1)
                    StudioSlider("歯擦音",bind(\.rack.sibilance,"歯擦音"),0...1,percent:true)
                    StudioSlider("広がり",bind(\.rack.width,"広がり"),0...2,percent:true)
                    ToolHint("0 Hz と −90 dB でそれぞれオフ。広がり 0% でモノラルになります。")
                }
                ToolBlock("ディレイと残響") {
                    StudioSlider("ディレイ",bind(\.rack.echo,"ディレイ"),0...1,percent:true)
                    StudioSlider("間隔 秒",bind(\.rack.time,"間隔"),0.01...2,step:0.001)
                    StudioSlider("反復",bind(\.rack.feedback,"反復"),0...0.92,percent:true)
                    StudioSlider("残響",bind(\.rack.room,"残響"),0...1,percent:true)
                    StudioSlider("減衰 秒",bind(\.rack.decay,"減衰時間"),0.1...10,step:0.1)
                }
            }
            ToolBlock("リミッター") {
                HStack {
                    Toggle("出力の上限",isOn:Binding(get:{ s.rack.ceiling != nil },set:{ bind(\.rack.ceiling,"上限").wrappedValue = $0 ? -1 : nil }))
                    StudioSlider("dBFS",Binding(get:{ s.rack.ceiling ?? -1 },set:{ bind(\.rack.ceiling,"上限").wrappedValue = $0 }),-48...0,step:0.1)
                        .disabled(s.rack.ceiling == nil)
                    Button("このページを初期化") { bind(\.rack,"エフェクトを戻す").wrappedValue = .init() }.buttonStyle(QuietButton())
                }
                ToolHint("合流前の各入力にかかります。複数の音が重なるところは、最後に作品全体のピークを測ってください。")
            }
        }
    }
}

private struct RidePanel:View {
    @Environment(Editor.self) private var editor
    let role:AudioRole
    @State private var mode = FaderPass.Mode.read
    @State private var value = MixPoint(sample:0)
    @State private var pass:FaderPass?
    @State private var tracking = false
    @State private var exact:Int?
    @State private var clear = false
    private var s:ChannelStrip { editor.project.mix[role] }
    private var frame:Int { editor.playhead }
    private var fps:FrameRate { editor.project.fps }
    private var duration:Int { max(1,MixPoint.sample(frame:editor.project.duration,fps:fps)) }
    private var playing:Bool { editor.playback.isPlaying }
    private var position:Int { exact ?? MixPoint.sample(frame:frame,fps:fps) }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Picker("記録",selection:$mode) {
                ForEach(FaderPass.Mode.allCases,id:\.self) { m in Text(m.rawValue).tag(m) }
            }.pickerStyle(.segmented).disabled(playing)
            ToolHint(mode.help)
            RideGraph(keys:s.keys,duration:duration,position:position,jump:jump)
                .frame(height:102)
            HStack {
                Text("位置").foregroundStyle(Ink.dim)
                TextField("サンプル",value:Binding(get:{position},set:jump),format:.number.grouping(.never)).monospacedDigit().frame(width:104).disabled(playing)
                Text(" / 48 kHz").font(.caption).foregroundStyle(Ink.dim)
                Spacer()
                Button("前の点") { if let k = s.keys.last(where:{ $0.sample < position }) { jump(k.sample) } }.buttonStyle(QuietButton())
                Button("次の点") { if let k = s.keys.first(where:{ $0.sample > position }) { jump(k.sample) } }.buttonStyle(QuietButton())
            }
            ToolBlock("") {
                slider("音量 dB",\.decibels,-90...18,Ink.mark,step:0.1)
                slider("左右",\.pan,-1...1,.cyan)
                slider("空間への送り",\.send,0...2,.mint)
                HStack {
                    Toggle("次の点まで値を保つ",isOn:$value.hold)
                    Spacer()
                    Button("全消去") { clear = true }.buttonStyle(QuietButton()).disabled(s.keys.isEmpty)
                    Button("点を削除") {
                        let at = position
                        editor.edit("フェーダーの点を削除") { $0.mix[role].keys.removeAll { $0.sample == at } }
                        value = s.reading(at:at)
                    }.buttonStyle(QuietButton()).disabled(!s.keys.contains { $0.sample == position })
                    Button(s.keys.contains(where:{ $0.sample == position }) ? "点を更新" : "点を追加") {
                        var v = value; v.sample = position
                        editor.edit("フェーダーの点を設定") { $0.mix[role].insert(v) }
                    }.buttonStyle(MarkButton())
                }.disabled(playing)
            }
            ToolHint("各点はミキサーの音量と左右位置に加算します。送りはディレイと残響に渡す量です。時刻はタイムラインの先頭を基準にします。")
        }
        .confirmationDialog("この役割のカーブをすべて消去しますか？",isPresented:$clear) {
            Button("全消去",role:.destructive) { editor.edit("カーブを全消去") { $0.mix[role].keys = [] }; value = .init(sample:position) }
        }
        .onAppear { value = s.reading(at:position) }
        .onChange(of:frame) { _,new in
            if let exact, !playing, Int((Double(exact)*Double(fps)/48000).rounded(.down)) == new { return }
            exact = nil
            if pass != nil && playing { write() }
            else if !tracking { value = s.reading(at:position) }
        }
        .onChange(of:playing) { _,now in
            if now {
                exact = nil
                if mode == .write { pass = .init(s); write() }
            } else { pass = nil; tracking = false; value = s.reading(at:position) }
        }
        .onDisappear { if pass != nil { editor.playback.pause() }; pass = nil }
    }
    private func slider(_ name:String,_ path:WritableKeyPath<MixPoint,Double>,_ range:ClosedRange<Double>,_ color:Color,step:Double = 0.01) -> some View {
        let b = Binding<Double>(get:{ value[keyPath:path] },set:{ x in
            guard x.isFinite else { return }
            value[keyPath:path] = x.clamped(to:range)
            if playing && mode != .read {
                if pass == nil { pass = .init(s) }
                write()
            }
        })
        return HStack {
            Text(name).frame(width:88,alignment:.leading).font(.system(size:12))
            Slider(value:b,in:range,step:step) { editing in
                tracking = editing
                if playing && mode != .read {
                    if editing && pass == nil { pass = .init(s) }
                    if !editing && mode == .touch { write(); pass = nil }
                }
            }.tint(color)
            TextField(name,value:b,format:.number.precision(.fractionLength(0...2))).frame(width:55).monospacedDigit().disabled(playing)
        }.disabled(playing && mode == .read)
    }
    private func write() {
        var v = value; v.sample = position
        pass?.add(v)
        guard let keys = pass?.result(recover:mode == .touch ? 4800 : 480) else { return }
        editor.edit(role.label+"・フェーダー記録",merging:true) { $0.mix[role].keys = keys }
    }
    private func jump(_ sample:Int) {
        editor.playback.pause()
        let x = sample.clamped(to:0...duration)
        exact = x
        editor.playback.seek(Int((Double(x)*Double(fps)/48000).rounded(.down)))
        value = s.reading(at:x)
    }
}


private struct RideGraph:View {
    let keys:[MixPoint]
    let duration:Int
    let position:Int
    let jump:(Int) -> Void
    var body:some View {
        GeometryReader { proxy in
            Canvas { g,size in
                let height = size.height-12
                func x(_ i:Int) -> CGFloat { CGFloat(i)*size.width / CGFloat(max(1,duration)) }
                func guide(_ y:CGFloat,_ color:Color) {
                    var line = Path(); line.move(to:CGPoint(x:0,y:y)); line.addLine(to:CGPoint(x:size.width,y:y))
                    g.stroke(line,with:.color(color),lineWidth:1)
                }
                for y in [0.0,0.25,0.5,0.75,1] { guide(6+height*y,Ink.line.opacity(0.7)) }
                func draw(_ color:Color, _ transform:(MixPoint)->Double) {
                    let k = keys.isEmpty ? [MixPoint(sample:0)] : keys
                    func y(_ point:MixPoint) -> CGFloat { 6+height*(1-transform(point).clamped(to:0...1)) }
                    var line = Path()
                    var previous = k[0]
                    line.move(to:.init(x:0,y:y(previous)))
                    for point in k {
                        let cx = x(point.sample), cy = y(point)
                        if previous.hold { line.addLine(to:.init(x:cx,y:y(previous))) }
                        line.addLine(to:.init(x:cx,y:cy))
                        if !keys.isEmpty && (k.count < 300 || position == point.sample) {
                            let radius = position == point.sample ? 4.0 : 2.5
                            g.fill(Path(ellipseIn:CGRect(x:cx-radius,y:cy-radius,width:2*radius,height:2*radius)),with:.color(color))
                        }
                        previous = point
                    }
                    if previous.sample <= duration { line.addLine(to:.init(x:size.width,y:y(previous))) }
                    g.stroke(line,with:.color(color),lineWidth:1.6)
                }
                draw(.mint) { $0.send*0.5 }; draw(.cyan) { ($0.pan+1)*0.5 }
                draw(Ink.mark) { ($0.decibels+60)/78 }
                g.fill(Path(CGRect(x:x(position)-0.8,y:0,width:1.6,height:size.height)),with:.color(.white))
            }
            .background(Ink.canvas,in:RoundedRectangle(cornerRadius:6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { v in
                let x = (v.location.x/max(1,proxy.size.width)).clamped(to:0...1)
                let point = Int((x*Double(duration)).rounded())
                let closest = keys.min { abs($0.sample-point)<abs($1.sample-point) }
                let radius = Double(duration)*6.0/max(1,proxy.size.width)
                if let closest,Double(abs(closest.sample-point))<radius { jump(closest.sample) } else { jump(point) }
            })
            .accessibilityLabel("音量・左右・空間への送り。\(keys.count) 個の点")
        }
    }
}

