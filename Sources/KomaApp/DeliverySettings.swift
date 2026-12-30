import SwiftUI
import KomaCore
import KomaRender

struct DeliverySettings:View {
    @Environment(Editor.self) private var editor
    @Binding var spec:OutputRecipe
    let job:ToolTask
    @State private var pane=0
    private var p:Project { editor.project }
    private var f:OutputRecipe.Format { spec.format }
    private var ntsc:Bool { [.dnxhr,.dnxhrmov,.xdcam,.av1,.webm].contains(f) && [24,30,60].contains(spec.settings.fps==0 ? p.fps : spec.settings.fps) }
    private var target:Binding<LoudnessTarget> { Binding(get:{spec.settings.loudnessTarget ?? .init()},set:{spec.settings.loudnessTarget=$0}) }
    private var overlay:Binding<ReviewStamp> { Binding(get:{spec.settings.stamp ?? .init()},set:{spec.settings.stamp=$0}) }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Picker("出力",selection:$spec.format) {
                    Section("映像") { ForEach(OutputRecipe.Format.allCases.filter { !$0.sound },id:\.self) { Text($0.label).tag($0) } }
                    Section("音声") { ForEach(OutputRecipe.Format.allCases.filter(\.sound),id:\.self) { Text($0.label).tag($0) } }
                }.frame(maxWidth:315)
                TextField("ジョブ名（省略可）",text:$spec.name)
                presets
            }
            HStack {
                Picker("設定",selection:$pane) {
                    Text("形式・画質").tag(0)
                    Text("音・字幕").tag(1)
                    if !f.sound { Text("確認用の印字").tag(2) }
                }.labelsHidden().pickerStyle(.segmented).frame(width:328)
                Spacer()
                Toggle("検査表を同梱",isOn:$spec.qc).help("作品を検査して出力も読み戻します。フォルダに JSON と CSV が付きます。")
            }
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    if pane==0 { video }
                    else if pane==1 || f.sound { sound }
                    else { StampPanel(enabled:Binding(get:{spec.settings.stamp != nil},set:{spec.settings.stamp=$0 ? .init() : nil}),stamp:overlay,job:job) }
                    if spec.needsBridge {
                        ToolHint(OutputRecipe.hasBridge ? "この出力ではローカルの FFmpeg を使います。中間ファイル用の空き容量が必要です。" : "FFmpeg が見つかりません。FFmpeg をインストールするか、標準の MP4 や ProRes を選びます。",warning:!OutputRecipe.hasBridge)
                    }
                    if spec.directory && spec.qc {
                        ToolHint("新しいフォルダを作り、選んだ出力をまとめて保存します。検査結果の数値は QC-output.json で確認できます。")
                    }
                }
            }
        }.onChange(of:f) { _,format in
            if !format.supportsWide { spec.settings.signal = .standard }
            if format.sound { spec.sidecars=false;spec.captions = .clean;spec.settings.stamp=nil;pane=0 }
            if !format.hasText && !format.isMXF { spec.metadata=false }
            if !format.hasText && spec.captions == .embed { spec.captions = .clean }
            if [.opus,.mp3].contains(format) { spec.waveLayout = .stereo }
            if !ntsc { spec.ntsc=false }
            if format == .xdcam { spec.settings.aspect = .landscape;spec.settings.shortSide=1080;spec.settings.fps=30 }
            if format == .images { spec.settings.fps=0 }
            if format == .gif { spec.settings.shortSide=480;spec.settings.fps=15 }
            else if spec.settings.fps==15 { spec.settings.fps=0;spec.settings.shortSide=1080 }
        }
        .onChange(of:spec.settings.fps) { if !ntsc { spec.ntsc=false } }
        .onChange(of:spec.settings.proRes) { if !spec.settings.proRes.supportsAlpha { spec.settings.transparent=false } }
    }
    private var presets:some View {
        Menu("プリセット") {
            Button("Web　1080p H.264") { spec=OutputRecipe() }
            Button("縦動画　9:16") { spec=OutputRecipe();spec.settings.aspect = .portrait;spec.settings.layout = .crop }
            Button("マスター　ProRes 422 HQ") { spec=OutputRecipe();spec.format = .prores;spec.settings.proRes = .hq;spec.settings.shortSide=0;spec.settings.evensLoudness=false;spec.settings.signal = .rec709 }
            Button("透過素材　ProRes 4444") { spec=OutputRecipe();spec.format = .prores;spec.settings.proRes = .rgba;spec.settings.transparent=true;spec.settings.shortSide=0 }
            Button("試写用　時刻と作品名") {
                spec=OutputRecipe();spec.settings.shortSide=720;spec.settings.quality = .light
                var mark=ReviewStamp();mark.title=true;spec.settings.stamp=mark
            }
            Divider()
            Button("設定をファイルに保存…") {
                job.perform {
                    var copy=spec;copy.settings.range=nil
                    return try ToolFile.save(JSONEncoder().encode(copy),spec.name.isEmpty ? f.label : spec.name,"komadelivery") ?? ""
                }
            }
            Button("設定を読み込む…") {
                guard let url=ToolFile.choose(["komadelivery"]) else { return }
                job.perform {
                    let data=try Data(contentsOf:url,options:.mappedIfSafe)
                    guard data.count<=24*1024*1024 else { throw StudioError("設定ファイルが大きすぎます。") }
                    var decoded=try JSONDecoder().decode(OutputRecipe.self,from:data)
                    decoded.settings.range=nil
                    guard decoded.native.validity==nil else { throw StudioError("形式・出力設定を確認してください。") }
                    spec=decoded;return ""
                }
            }
        }.fixedSize()
    }
    @ViewBuilder private var video:some View {
        if f.sound {
            audioLevels
        } else {
            ToolBlock("画面とフレームレート") {
                HStack {
                    Picker("画面比",selection:$spec.settings.aspect) {
                        Text("作品と同じ").tag(nil as AspectPreset?)
                        ForEach(AspectPreset.allCases) { Text($0.label).tag(Optional($0)) }
                    }
                    Picker("構図",selection:$spec.settings.layout) {
                        ForEach(DeliveryLayout.allCases,id:\.self) { Text($0.label) }
                    }.disabled(spec.settings.aspect==nil)
                }
                HStack {
                    Picker("短辺",selection:$spec.settings.shortSide) {
                        Text("元の解像度").tag(0)
                        ForEach(f == .gif ? [270,360,480,540] : [360,480,540,720,1080,1440,2160,4320],id:\.self) { Text("\($0) px") }
                    }
                    Picker("コマ / 秒",selection:$spec.settings.fps) {
                        Text("作品と同じ (\(p.fps.description))").tag(FrameRate(0))
                        ForEach(f == .gif ? [10,15,20,25] : FrameRate.choices+[100,120],id:\.self) { Text($0.description).tag($0) }
                    }.disabled(f == .images)
                    if ntsc { Toggle("× 1000/1001",isOn:$spec.ntsc) }
                }
                if spec.ntsc { ToolHint("実時間を維持し、23.976 / 29.97 / 59.94 fps にフレームを変換します。29.97 / 59.94 はドロップフレーム表記です。") }
                if f.supportsWide {
                    Picker("色",selection:$spec.settings.signal) { ForEach(VideoSignal.allCases,id:\.self) { Text($0.label) } }
                }
            }
            codec
        }
    }
    @ViewBuilder private var codec:some View {
        if [.h264,.hevc,.alpha,.av1,.webm].contains(f) {
            ToolBlock("圧縮") {
                Picker("画質",selection:$spec.settings.quality) { ForEach(ExportSettings.Quality.allCases,id:\.self) { Text($0.label) } }.pickerStyle(.segmented)
                if [.h264,.hevc,.alpha].contains(f) {
                    HStack {
                        Toggle("ビットレートを指定",isOn:Binding(get:{spec.settings.kilobits != nil},set:{spec.settings.kilobits=$0 ? 16000 : nil}))
                        if spec.settings.kilobits != nil {
                            TextField("kbps",value:Binding(get:{spec.settings.kilobits ?? 16000},set:{spec.settings.kilobits=$0.clamped(to:64...600000)}),format:.number).frame(width:88)
                            Text("kbps")
                        }
                        Spacer()
                        Picker("キーフレーム間隔",selection:Binding(get:{spec.settings.keySeconds ?? 2},set:{spec.settings.keySeconds=$0})) {
                            ForEach([0.5,1,2,4,6,10],id:\.self) { Text($0,format:.number) }
                        }.frame(width:180);Text("秒")
                    }
                }
            }
        } else if f == .prores {
            HStack {
                Picker("ProRes",selection:$spec.settings.proRes) { ForEach(ProResFlavor.allCases,id:\.self) { Text($0.label) } }
                if spec.settings.proRes.supportsAlpha { Toggle("背景を透明に",isOn:$spec.settings.transparent) }
            }
        } else if f == .dnxhr || f == .dnxhrmov {
            Picker("DNxHR",selection:$spec.profile) { ForEach(OutputRecipe.Profile.allCases,id:\.self) { Text($0.label) } }.pickerStyle(.segmented)
        } else if f == .images {
            HStack {
                Picker("画像",selection:$spec.series.kind) { ForEach(ImageSeries.Kind.allCases,id:\.self) { Text($0.title) } }
                Toggle("透過",isOn:$spec.series.alpha).disabled(spec.series.kind == .jpeg)
                Toggle("音声を添付",isOn:$spec.series.audio)
            }
            HStack {
                TextField("接頭辞",text:$spec.series.prefix)
                Text("開始番号");TextField("先頭",value:$spec.series.first,format:.number).frame(width:70)
                Stepper("\(spec.series.digits) 桁",value:$spec.series.digits,in:1...12)
            }
        } else if f == .hls { ToolHint("360p・720p・1080p と指定解像度のうち、短辺以下のものを選び、4 秒ごとに分割します。上限は 2160p です。") }
    }

    @ViewBuilder private var sound:some View {
        if !f.sound {
            ToolBlock("字幕とチャプター") {
                Picker("動画の字幕",selection:$spec.captions) {
                    ForEach(OutputRecipe.CaptionMode.allCases.filter { $0 != .embed || f.hasText },id:\.self) { Text($0.rawValue) }
                }
                Toggle("字幕ファイルを同梱　SRT・WebVTT・TTML・iTT",isOn:$spec.sidecars)
                if spec.captions == .embed || spec.sidecars {
                    Toggle("非表示の言語も含める",isOn:$spec.includeHiddenCaptions)
                    let tracks=CaptionSet.collect(p,range:spec.settings.range,hidden:spec.includeHiddenCaptions)
                    ToolHint(tracks.isEmpty ? "この範囲に書き出せる字幕はありません。" : tracks.map { "\($0.name)  ·  \($0.iso)  \($0.cues.count) 件" }.joined(separator:"　"),warning:tracks.isEmpty)
                }
                if f.hasText || f.isMXF {
                    Toggle(f.isMXF ? "開始タイムコード" : (f.suffix == "mov" ? "作品名・章・開始タイムコードを追加" : "作品名・章を追加"),isOn:$spec.metadata).disabled(f.isMXF).onAppear { if f.isMXF { spec.metadata=true } }
                    if f.isMXF { ToolHint("MXF は常に開始タイムコードを記録します。字幕は同梱または焼き込みを選んでください。") }
                }
            }
        }
        if f != .gif && f != .images { audioLevels }
    }
    @ViewBuilder private var audioLevels:some View {
        if f.sound && f != .aac {
            ToolBlock("音声だけを書き出す") {
                HStack {
                    Picker("配線",selection:$spec.waveLayout) {
                        ForEach(WaveLayout.allCases,id:\.self) { Text($0.label) }
                    }.disabled([.opus,.mp3].contains(f))
                    if [.aiff,.flac,.wav].contains(f) {
                        Picker("深度",selection:$spec.bits) { Text("16 bit").tag(16);Text("24 bit").tag(24) }.pickerStyle(.segmented)
                    } else {
                        Picker("圧縮",selection:$spec.settings.quality) { ForEach(ExportSettings.Quality.allCases,id:\.self) { Text($0.label) } }
                    }
                }
                StudioSlider("出力レベル dB",$spec.trim,-60...18,step:0.1)
                ToolHint("48 kHz。ミックスの音量に指定した dB を加えます。バス別の配線は「WAV・サラウンド」で編集できます。")
            }
        } else {
            ToolBlock("音量") {
                Toggle("全体のラウドネスをそろえる",isOn:$spec.settings.evensLoudness)
                if spec.settings.evensLoudness || spec.qc {
                    HStack {
                        StudioSlider("目標 LUFS",target.lufs,-36 ... -8,step:0.5)
                        StudioSlider("上限 dBTP",target.ceiling,-12...0,step:0.1)
                    }
                    ToolHint("圧縮後のピークを確認する場合は「検査表を同梱」を選びます。")
                }
            }
        }
    }
}

private struct StampPanel:View {
    @Environment(Editor.self) private var editor
    @Binding var enabled:Bool
    @Binding var stamp:ReviewStamp
    let job:ToolTask
    @State private var version=0
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Toggle("確認用の文字やロゴを映像に入れる",isOn:$enabled)
            if enabled {
                HStack(alignment:.top,spacing:12) {
                    ToolStill(project:editor.project,frame:editor.playhead,pixels:624,version:version,stamp:stamp)
                        .frame(width:293,height:164)
                    VStack(alignment:.leading,spacing:7) {
                        TextField("任意の文字列",text:$stamp.text)
                        HStack { Toggle("作品名",isOn:$stamp.title);Toggle("タイムコード",isOn:$stamp.timecode);Toggle("コマ番号",isOn:$stamp.number) }
                        HStack { Toggle("メインの素材名",isOn:$stamp.sourceName);Toggle("素材内の時刻",isOn:$stamp.sourceTime) }
                        HStack { position($stamp.corner);Toggle("文字の背景",isOn:$stamp.background) }
                        StudioSlider("高さ",$stamp.height,0.01...0.18,percent:true)
                        StudioSlider("濃さ",$stamp.opacity,0...1,percent:true)
                    }
                }
                HStack {
                    Button("ロゴ画像を選ぶ…") {
                        guard let file=ToolFile.choose(["png","jpg","jpeg","heic","tiff"]) else { return }
                        job.perform { try stamp.loadLogo(file);return "" }
                    }.buttonStyle(QuietButton())
                    if stamp.logo != nil {
                        position($stamp.logoCorner)
                        Button("ロゴを外す") { stamp.logo=nil }.buttonStyle(QuietButton())
                    }
                }
                if stamp.logo != nil {
                    HStack {
                        StudioSlider("ロゴの高さ",$stamp.logoHeight,0.02...0.8,percent:true)
                        StudioSlider("濃さ",$stamp.logoOpacity,0...1,percent:true)
                    }
                }
                ToolHint("プレビューは再生位置を作品の画面比で表示します。印字は納品時の画面比に合わせて配置します。")
            } else {
                ToolHint("試写用の透かし、再生位置、シーン名を重ねられます。編集用の作品には残りません。")
            }
        }.onChange(of:stamp) { version+=1 }
    }
    private func position(_ value:Binding<ReviewStamp.Corner>) -> some View {
        Picker("位置",selection:value) { ForEach(ReviewStamp.Corner.allCases,id:\.self) { Text($0.rawValue) } }.frame(width:144)
    }
}
