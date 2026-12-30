import AVFoundation
import SwiftUI
import KomaCore
import KomaRender

struct SpectrumTool:View {
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @Environment(\.dismiss) private var dismiss
    @State private var job = ToolTask()
    @State private var player = BakePlayer()
    @State private var source:URL?
    @State private var length = 1.0
    @State private var selection = SpectralRepair()
    @State private var from = 0.0
    @State private var seconds = 1.0
    @State private var upper = 24000.0
    @State private var audition = 0
    private var target:Clip? {
        guard let c=editor.single,let l=editor.project.locate(c.id),c.isEnabled,!c.isFrozen,!c.isReversed,
              editor.project.mediaItem(for:c)?.hasAudio == true,!editor.project.tracks[l.track].isLocked else { return nil }
        return c
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if let c = target {
                if let source {
                    HStack(spacing:10) {
                        Text(editor.project.mediaItem(for:c)?.name ?? c.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Picker("チャンネル",selection:$selection.channel) {
                            ForEach(SpectralRepair.Channel.allCases,id:\.self) { Text($0.rawValue) }
                        }.labelsHidden().frame(width:72)
                        Picker("上限",selection:$upper) {
                            ForEach([400.0,2000,8000,24000],id:\.self) { Text("\(Int($0)) Hz") }
                        }.frame(width:133)
                        Button("選択を拡大") {
                            let width = min(length,max(0.12,(selection.end-selection.start)*1.3))
                            seconds=width;from = ((selection.end+selection.start-width)*0.5).clamped(to:0...(length-width))
                        }.buttonStyle(QuietButton())
                        Button("全体") { seconds=length;from=0;upper=24000 }.buttonStyle(QuietButton())
                    }
                    SpectralPlot(file:source,from:from,to:from+seconds,upper:upper,selection:$selection)
                        .frame(minHeight:140,maxHeight:.infinity)
                    HStack {
                        Text("表示位置")
                        Slider(value:$from,in:0...max(0.001,length-seconds)).disabled(seconds>=length)
                        Button("全時間") { selection.start=0;selection.end=length }.buttonStyle(QuietButton())
                        Button("全周波数") { selection.low=0;selection.high=24000 }.buttonStyle(QuietButton())
                    }
                    HStack {
                        Text("時間")
                        number($selection.start,"開始位置",limit:0...max(0,selection.end-0.001))
                        Text("–")
                        number($selection.end,"終了位置",limit:min(length,selection.start+0.001)...length)
                        Text("秒").foregroundStyle(Ink.dim)
                        Spacer()
                        Text("周波数")
                        number($selection.low,"下限周波数",limit:0...max(0,selection.high-1))
                        Text("–")
                        number($selection.high,"上限周波数",limit:min(24000,selection.low+1)...24000)
                        Text("Hz").foregroundStyle(Ink.dim)
                    }.monospacedDigit()
                    adjustment
                    HStack {
                        Picker("試聴",selection:$audition) {
                            Text("原音").tag(0);Text("処理後").tag(1);Text("差分").tag(2)
                        }.pickerStyle(.segmented).frame(width:254)
                        Button(player.active ? "停止" : "試聴 8 秒") {
                            if player.active { player.stop() } else { run(c,source,true) }
                        }.buttonStyle(QuietButton(isOn:player.active))
                        Spacer()
                        Button("WAV にして置く") { run(c,source,false) }.buttonStyle(MarkButton())
                    }.disabled(job.working)
                } else {
                    Spacer()
                    ToolHint("時間と周波数をドラッグで指定し、選んだ部分だけを処理します。原音はいつでも戻せます。")
                    if !job.working { Button("音の分布を表示") { open(c) }.buttonStyle(MarkButton()) }
                    Spacer()
                }
            } else {
                ToolHint("音声を含む動画かオーディオを 1 つ選びます。ロック、逆再生、静止中の素材は対象外です。")
                Spacer()
            }
            ToolStatus(job)
        }
        .onAppear {
            draft.label = "音の修復設定"
            if let c = target { open(c) }
        }.onDisappear {
            player.stop();job.cancel()
            if let source { try? FileManager.default.removeItem(at:source) }
        }
    }
    private var adjustment:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Picker("処理",selection:$selection.mode) {
                    ForEach(SpectralRepair.Mode.allCases,id:\.self) { Text($0.rawValue) }
                }.frame(width:186)
                StudioSlider("低減 dB",$selection.amount,0...84,step:1)
                StudioSlider("境界 秒",$selection.feather,0...0.3,step:0.001)
            }
            switch selection.mode {
            case .noise:
                HStack {
                    Button("雑音を記憶") {
                        selection.printStart=selection.start;selection.printEnd=selection.end
                        selection.start=0;selection.end=length;selection.low=0;selection.high=24000
                        draft.dirty=true
                    }.buttonStyle(QuietButton()).disabled(selection.end-selection.start<0.086)
                    Text(String(format:"%.3f – %.3f 秒",selection.printStart,selection.printEnd)).monospacedDigit().foregroundStyle(Ink.dim)
                    Spacer()
                    StudioSlider("感度",$selection.floor,0.1...8,step:0.1).frame(width:237)
                }
                ToolHint("雑音だけの部分を 0.09 秒以上選んで記憶すると処理範囲は全体に戻ります。必要ならもう一度範囲を選びます。")
            case .hum:
                HStack {
                    Picker("電源周波数",selection:$selection.humHz) { Text("50 Hz").tag(50.0);Text("60 Hz").tag(60.0) }
                        .pickerStyle(.segmented).frame(width:220)
                    ToolHint("周波数の選択を無視し、選んだ時間の基本波と 10 倍までの倍音を弱めます。")
                }
            case .harmonics: ToolHint("矩形の中心周波数を基本に、その整数倍の帯域も合わせて 16 倍まで弱めます。")
            case .keep: ToolHint("ドラッグで範囲を選ぶと、その時間内で帯域の外を弱めます。試聴は選択の 0.5 秒手前からです。")
            case .reduce: ToolHint("明るいほど強い音です。ドラッグで範囲を選んでください。「差分」では弱めた音だけを確認できます。")
            }
        }.disabled(job.working)
    }
    private func number(_ value:Binding<Double>,_ label:String,limit:ClosedRange<Double>) -> some View {
        TextField(label,value:Binding(get:{ value.wrappedValue },set:{ if $0.isFinite { value.wrappedValue=$0.clamped(to:limit) } }),
                  format:.number.precision(.fractionLength(0...3)).grouping(.never)).frame(width:82)
    }
    private func open(_ clip:Clip) {
        let p=editor.project
        job.run("音声を作業用に展開しています") { progress in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
            do {
                try await AudioBake.source(p,id:clip.id,to:url,progress:progress)
                let file=try AVAudioFile(forReading:url)
                try Task.checkCancellation()
                length=Double(file.length)/file.processingFormat.sampleRate
                seconds=length;selection.end=length;selection.printEnd=min(length,0.35)
                source=url
            } catch { try? FileManager.default.removeItem(at:url);throw error }
            return ""
        }
    }
    private func run(_ clip:Clip,_ file:URL,_ play:Bool) {
        player.stop()
        var options = selection
        let delta = play && audition == 2
        if play && audition == 0 { options = SpectralRepair();options.amount=0 }
        let start=max(0,selection.start-0.5)
        let span = play ? start..<min(length,start+8) : nil
        job.run(play ? "試聴の準備中" : "音を処理しています") { progress in
            let fm=FileManager.default
            let dir = play ? fm.temporaryDirectory : Editor.folder.appendingPathComponent("音声処理",isDirectory:true)
            try fm.createDirectory(at:dir,withIntermediateDirectories:true)
            let out=dir.appendingPathComponent("修復 \(UUID().uuidString.prefix(12)).wav")
            try await options.apply(source:file,destination:out,preview:span,difference:delta,progress:progress)
            var placed = false
            defer { if !placed { try? fm.removeItem(at:out) } }
            try Task.checkCancellation()
            if play { try player.play(out);placed = true;return "" }
            guard let item = await MediaImporter.item(out) else { throw StudioError("WAV を開けません。") }
            try Task.checkCancellation()
            var id:UUID?
            try editor.apply("周波数を選んで修復") { id = try AudioBake.place(item,in:&$0,original:clip.id) }
            if let id { placed=true;editor.selection=[id];editor.playback.seek(clip.start);draft.dirty=false;dismiss() }
            return ""
        }
    }
}

private struct SpectralPlot:View {
    let file:URL
    let from:Double
    let to:Double
    let upper:Double
    @Binding var selection:SpectralRepair
    @State private var image:CGImage?
    @State private var processing = false
    @State private var note = ""
    var body:some View {
        HStack(spacing:4) {
            VStack(alignment:.trailing,spacing:1) {
                ForEach((0...4).reversed(),id:\.self) { tick in
                    Text("\(Int(SpectralRepair.frequency(Double(tick)/4,upper:upper).rounded()))")
                    if tick>0 { Spacer(minLength:0) }
                }
            }.frame(width:44).padding(.bottom,17)
            VStack(spacing:3) {
                GeometryReader { geo in
                    let size=geo.size
                    let x = ((selection.start-from)/(to-from)).clamped(to:0...1)
                    let x1 = ((selection.end-from)/(to-from)).clamped(to:0...1)
                    let top = 1-SpectralRepair.ordinate(selection.high,upper:upper)
                    let bottom = 1-SpectralRepair.ordinate(selection.low,upper:upper)
                    ZStack(alignment:.topLeading) {
                        Color.black
                        if let image { Image(decorative:image,scale:1).resizable().frame(width:size.width,height:size.height) }
                        if top<bottom && x1>x {
                            Rectangle().fill(Ink.mark.opacity(0.15)).overlay { Rectangle().strokeBorder(Ink.mark,lineWidth:1.4) }
                                .frame(width:max(1,(x1-x)*size.width),height:max(1,(bottom-top)*size.height))
                                .offset(x:x*size.width,y:top*size.height)
                        }
                        if processing { ProgressView().controlSize(.small).padding(8) }
                        if !note.isEmpty { Text(note).foregroundStyle(Ink.warn).padding(8) }
                    }.clipped().contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance:2).onChanged { value in
                            let a = value.startLocation,b = value.location
                            let left = (min(a.x,b.x)/max(1,size.width)).clamped(to:0...1)
                            let right = (max(a.x,b.x)/max(1,size.width)).clamped(to:0...1)
                            let p = SpectralRepair.frequency(1-max(a.y,b.y)/max(1,size.height),upper:upper)
                            let q = SpectralRepair.frequency(1-min(a.y,b.y)/max(1,size.height),upper:upper)
                            selection.start = min(to-0.001,from+left*(to-from))
                            selection.end = min(to,max(selection.start+0.001,from+right*(to-from)))
                            selection.low = min(upper-1,p)
                            selection.high = min(upper,max(q,selection.low+1))
                        })
                }
                HStack {
                    ForEach(0...4,id:\.self) { tick in
                        Text(String(format:"%.2f",from+(to-from)*Double(tick)/4))
                        if tick<4 { Spacer(minLength:0) }
                    }
                }
            }
        }.font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
        .task(id:"\(file)-\(from)-\(to)-\(upper)-\(selection.channel)") {
            do {
                note="";processing=true
                try await Task.sleep(for:.milliseconds(95))
                let map=try await SpectralRepair.display(file,from:from,to:to,upper:upper,channel:selection.channel)
                try Task.checkCancellation()
                self.image=map;processing=false
            } catch {
                if !Task.isCancelled { note=error.localizedDescription;processing=false }
            }
        }
    }
}
