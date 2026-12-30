import SwiftUI
import KomaCore
import KomaRender

private struct DialValue:View {
    let name:String
    @Binding var value:Double
    var body:some View {
        HStack(spacing:5) {
            Text(name).font(.caption).foregroundStyle(Ink.dim).fixedSize()
            TextField(name,value:Binding(get:{ value },set:{ if $0.isFinite { value = $0.clamped(to:-1e7...1e7) } }),
                      format:.number.precision(.fractionLength(0...6)))
                .monospacedDigit().multilineTextAlignment(.trailing).frame(minWidth:44)
        }
    }
}

struct LinkFormula:View {
    @Binding var value:PropertyLink
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Picker("計算",selection:$value.operation) {
                    ForEach(PropertyLink.Operation.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("端を保持",isOn:$value.extend).toggleStyle(.checkbox)
                    .help("参照先の外では一番近い先頭・末尾の値を使います")
            }
            HStack(spacing:9) {
                DialValue(name:"倍率",value:$value.scale)
                DialValue(name:"加算",value:$value.offset)
                DialValue(name:"遅れ 秒",value:$value.delay)
            }
            HStack(spacing:7) {
                TextField("式を入力　例  base + value * 0.2",text:$value.formula,axis:.vertical)
                    .font(.system(size:12,design:.monospaced)).lineLimit(1...4)
                Menu("作例") {
                    Button("元の値に 2 割足す") { value.formula = "base + value * 0.2" }
                    Button("反転") { value.formula = "1 - value" }
                    Button("範囲を制限") { value.formula = "clamp(value, 0, 1)" }
                    Button("脈動") { value.formula = "base + value * sin(2 * pi * time)" }
                    Button("滑らかに 0 → 1") { value.formula = "ease(0, 1, value)" }
                    Button("揺れ") { value.formula = "base + wiggle(3, value)" }
                    Divider()
                    Button("式を外す") { value.formula = "" }
                }.fixedSize().controlSize(.small)
            }
            ToolHint("value は入力、base は元の出力です。式 → 倍率 → 加算 → 元の値との計算の順に処理します。")
        }
    }
}

struct DialEditor:View {
    @Binding var dial:ControlDial
    let time:Double
    let go:(Double)->Void
    let use:()->Void
    let remove:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                TextField("名前",text:$dial.name)
                Toggle("公開",isOn:$dial.published).toggleStyle(.checkbox)
                IconButton(symbol:"trash",name:"このスライダーと自分へのリンクを削除",action:remove)
            }
            CurveControl(label:"値",curve:$dial.curve,time:time,range:dial.limits,limits:dial.limits,
                         step:max(0.00001,(dial.limits.upperBound-dial.limits.lowerBound)/500),go:go)
            if !dial.curve.keys.isEmpty {
                ControlPlot(curve:dial.curve,limits:dial.limits,time:time,go:go)
            }
            HStack {
                DialValue(name:"下限",value:$dial.low)
                DialValue(name:"上限",value:$dial.high)
                Button("リンクに使う",action:use).buttonStyle(QuietButton())
            }
        }.padding(10).background(Ink.raised,in:RoundedRectangle(cornerRadius:8))
    }
}

private struct ControlPlot:View {
    let curve:ScalarCurve
    let limits:ClosedRange<Double>
    let time:Double
    let go:(Double)->Void
    var body:some View {
        let start = curve.keys.first?.time ?? 0
        let width = max(0.0001,(curve.keys.last?.time ?? 1)-start)
        GeometryReader { g in
            Canvas { ctx,size in
                var path = Path()
                let h = max(1,size.height-4),span = max(1e-7,limits.upperBound-limits.lowerBound)
                for i in 0...max(1,Int(size.width)) {
                    let y = curve.sample(start+width*Double(i)/max(1,size.width))
                    let pt = CGPoint(x:Double(i),y:2+h*(1-((y-limits.lowerBound)/span).clamped(to:0...1)))
                    if i == 0 { path.move(to:pt) } else { path.addLine(to:pt) }
                }
                ctx.stroke(path,with:.color(Ink.mark),lineWidth:1.3)
                ctx.fill(Path(CGRect(x:size.width*(time-start)/width,y:0,width:1,height:size.height)),with:.color(Ink.text))
            }.background(Color.black.opacity(0.3),in:RoundedRectangle(cornerRadius:5))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { p in
                    go(start+width*(p.location.x/max(1,g.size.width)).clamped(to:0...1))
                })
                .help("\(curve.keys.count) キー。横にドラッグで移動")
        }.frame(height:53)
    }
}

struct AudioKeyPanel:View {
    private enum Input:Hashable { case all,role(AudioRole),sound(UUID) }
    let job:ToolTask
    let project:Project
    let clip:Clip
    var apply:(ControlDial)->Void
    @State private var settings = AmplitudeCurve()
    @State private var source = Input.all
    @State private var sounds = [Clip]()
    @State private var roles = [AudioRole]()
    var body:some View {
        VStack(alignment:.leading,spacing:11) {
            Picker("抽出元",selection:$source) {
                Text("全体のミックス").tag(Input.all)
                ForEach(roles,id:\.self) { role in Text(role.label).tag(Input.role(role)) }
                if !sounds.isEmpty { Divider() }
                ForEach(sounds) { c in Text(Timecode.smpte(c.start,fps:project.fps)+"  "+c.name).tag(Input.sound(c.id)) }
            }
            Picker("チャンネル",selection:$settings.channel) {
                ForEach(AmplitudeCurve.Channel.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Picker("音域",selection:$settings.band) {
                ForEach(AmplitudeCurve.Band.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if settings.band == .custom {
                HStack {
                    DialValue(name:"下限 Hz",value:$settings.low)
                    DialValue(name:"上限 Hz",value:$settings.high)
                }
            }
            Picker("強さ",selection:$settings.detector) {
                ForEach(AmplitudeCurve.Detector.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Picker("変換",selection:$settings.scale) {
                ForEach(AmplitudeCurve.Scale.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            StudioSlider("下限 dB",$settings.floorDB,-100 ... -2,step:1)
            StudioSlider("立上り 秒",$settings.attack,0...0.8)
            StudioSlider("減衰 秒",$settings.release,0...2)
            Stepper("\(settings.every) フレームごと",value:$settings.every,in:1...60)
            Button("音からキーを作る") { generate() }.buttonStyle(MarkButton()).disabled(job.working || roles.isEmpty || clip.controls.dials.count >= 64)
            if roles.isEmpty { ToolHint("再生できる音のあるクリップを置いてください。",warning:true) }
            else {
                ToolHint("範囲内の音を 0〜1 に変換します。拡大率に未接続なら自動で連動します。音を編集したら作り直してください。")
            }
        }.onAppear {
            let p = project.renderTimeline
            roles = p.soundingRoles
            let ids = Set(p.media.lazy.filter(\.hasAudio).map(\.id))
            sounds = p.tracks.filter { !$0.isMuted }.flatMap(\.clips).filter { item in
                item.isEnabled && !item.audio.isMuted && item.range.overlaps(clip.range) && item.audibleTime && item.mediaID.map(ids.contains) == true
            }
        }
    }
    private func generate() {
        let cfg = settings
        var role:AudioRole?,sound:UUID?
        switch source {
        case .all:break
        case .role(let r):role = r
        case .sound(let id):sound = id
        }
        job.run("音の強さを解析中") { progress in
            var dial = ControlDial("音量・"+cfg.band.rawValue+" "+cfg.channel.rawValue)
            dial.curve = try await cfg.extract(project,target:clip,role:role,sound:sound,progress:progress)
            try Task.checkCancellation()
            guard clip.controls.dials.reduce(dial.curve.keys.count,{ $0+$1.curve.keys.count }) <= 480000 else {
                throw StudioError("キーフレーム数が多すぎます。間隔を広げてください。")
            }
            apply(dial)
            return "\(dial.curve.keys.count) 個のキーを追加しました。"
        }
    }
}


struct OverridePanel:View {
    typealias Address = InstanceValues.Address
    private struct Entry:Identifiable {
        let id:Address
        var name:String
        var title:TitleElement?
        var dial:ControlDial?
    }
    let sequence:FilmSequence
    @Binding var overrides:InstanceValues
    let rendered:Bool
    private var entries:[Entry] {
        var result = [Entry](),seen = Set<Address>()
        for row in sequence.tracks {
            for c in row.clips {
                let name = row.name+"  ›  "+c.name
                for d in c.controls.dials where d.published {
                    let key = Address(c.layerKey,d.id)
                    if seen.insert(key).inserted { result.append(.init(id:key,name:name,dial:d)) }
                }
                for t in c.title?.elements ?? [] where t.kind == .text {
                    let key = Address(c.layerKey,t.id)
                    if seen.insert(key).inserted { result.append(.init(id:key,name:name,title:t)) }
                }
            }
        }
        return result
    }
    var body:some View {
        if rendered { ToolHint("「レンダーで置換」から元の映像に戻すと差し替えられます。",warning:true) }
        else {
            let items = entries
            ToolHint("この配置だけに反映します。右上の戻る矢印で子シーケンス「\(sequence.name)」の設定に戻せます。")
            if items.isEmpty { ToolHint("子シーケンスにタイトルを置くか、スライダーを「公開」にしてください。") }
            LazyVStack(alignment:.leading,spacing:9) {
                ForEach(items) { entry in
                    let key = entry.id
                    VStack(alignment:.leading,spacing:6) {
                        HStack {
                            Text(entry.name).font(.caption).foregroundStyle(Ink.dim).lineLimit(1)
                            Spacer()
                            let active = overrides.dials[key] != nil || overrides.titles[key] != nil
                            IconButton(symbol:"arrow.counterclockwise",name:"元の値を継承",isOn:active,isEnabled:active) {
                                overrides.dials[key] = nil;overrides.titles[key] = nil
                            }
                        }
                        if let d = entry.dial {
                            let v = Binding(get:{ (overrides.dials[key] ?? d.curve.sample(0)).clamped(to:d.limits) },
                                            set:{ overrides.dials[key] = $0 })
                            StudioSlider(d.name,v,d.limits,step:max(1e-7,(d.high-d.low)/500))
                            if overrides.dials[key] == nil && !d.curve.keys.isEmpty {
                                ToolHint("元のアニメーションを継承中。動かすとこの値で固定します。")
                            }
                        }
                        if let t = entry.title {
                            TextField(t.text,text:field(key,\.text,t.text),axis:.vertical).lineLimit(1...6)
                            ColorRow(label:"文字色",value:field(key,\.color,t.color))
                            StudioSlider("サイズ",field(key,\.size,t.size),0.001...max(0.5,t.size),step:0.001)
                            if t.typography != nil { ToolHint("文字を変更した部分では、元の範囲書式が外れます。") }
                        }
                    }.padding(9).background(Ink.raised,in:RoundedRectangle(cornerRadius:8))
                }
            }
            if !overrides.empty { Button("すべて継承に戻す") { overrides = InstanceValues() }.buttonStyle(QuietButton()) }
        }
    }
    private func field<T>(_ id:Address,_ path:WritableKeyPath<InstanceValues.Title,T?>,_ base:T) -> Binding<T> {
        Binding(get:{ overrides.titles[id]?[keyPath:path] ?? base },set:{ v in
            overrides.titles[id,default:InstanceValues.Title()][keyPath:path] = v
        })
    }
}

