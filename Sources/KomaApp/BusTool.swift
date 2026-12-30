import SwiftUI
import KomaCore
import KomaRender
import AVFoundation

struct BusTool:View {
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var value = Submix.starting
    @State private var original = Submix.starting
    @State private var selected:UUID?
    @State private var analyzeOriginal = false
    @State private var job = ToolTask()
    @State private var report:BusReport?
    @State private var saved:URL?
    @State private var player:AVAudioPlayer?
    @State private var target = -16.0
    private var p:Project { editor.project }
    private var index:Int? { value.buses.firstIndex { $0.id == selected } }
    private var strip:Binding<ChannelStrip> {
        Binding(get:{ index.map { value.buses[$0].strip } ?? value.master },set:{ new in
            if let i = index { value.buses[i].strip = new } else { value.master = new }
        })
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Picker("出力",selection:$analyzeOriginal) {
                    Text("通常のミックス").tag(true);Text("サブミックス").tag(false)
                }.pickerStyle(.segmented).labelsHidden().frame(width:223)
                Button("全編を測定") { run(nil) }.buttonStyle(QuietButton())
                Button("WAV 出力…") {
                    if let dir = ToolFile.newDirectory(p.name+" ミックス") { run(dir) }
                }.buttonStyle(QuietButton())
                Spacer()
                Menu {
                    Button("配線を読み込む…") { read() }
                    Button("配線を保存…") { job.perform { try ToolFile.save(value.archive(),"配線","komamix") ?? "" } }
                    Button("初期配線に戻す") { value = .starting;selected = value.buses.first?.id }
                } label:{ Image(systemName:"ellipsis.circle") }.fixedSize()
                Button("配線を記憶") {
                    job.perform {
                        try value.validate()
                        editor.edit("サブミックスの配線を記憶") { $0.mix.submix = value }
                        original = value;draft.dirty = false
                        return "配線を保存しました。通常再生は従来のミックスを使います。"
                    }
                }.buttonStyle(MarkButton()).disabled(analyzeOriginal)
            }.disabled(job.working)
            if let r = report { graph(r) }
            if !analyzeOriginal {
                HStack(alignment:.top,spacing:13) {
                    sourcePanel.frame(minWidth:240,idealWidth:280,maxWidth:321)
                    Divider()
                    ScrollView { BusControls(strip:strip,frame:editor.playhead,fps:p.fps).padding(.trailing,6) }
                        .id(selected)
                }.disabled(job.working)
            } else if report == nil {
                ToolHint("「全編を測定」で、今のタイムラインのラウドネス、True Peak、音量の推移を表示します。")
                Spacer()
            } else { SoundTransport();Spacer() }
            if job.working || !job.status.isEmpty || !job.failure.isEmpty { ToolStatus(job) }
            else { ToolHint("配線はこのツールの納品用です。役割ごとの音をまとめてから音質を調整し、各バスとマスターを 48 kHz・24 ビットで保存します。") }
        }.onAppear {
            draft.label = "サブミックス";original = p.mix.submix ?? .starting
            value = original;selected = value.buses.first?.id;draft.dirty = false
        }.onChange(of:value) { draft.dirty = value != original;reset() }
            .onChange(of:analyzeOriginal) { reset() }
            .onDisappear { player?.stop();job.cancel() }
    }
    private func reset() { report = nil;player?.stop();saved = nil;job.status = "";job.failure = "" }
    private var sourcePanel:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Picker("バス",selection:$selected) {
                    ForEach(Array(value.buses.enumerated()),id:\.element.id) { i,b in
                        Text("\(i+1)  "+b.name).tag(Optional(b.id))
                    }
                    Text("マスター").tag(Optional<UUID>.none)
                }.labelsHidden()
                Button {
                    let bus = Submix.Bus("バス \(value.buses.count+1)")
                    value.buses.append(bus);selected = bus.id
                } label:{ Image(systemName:"plus") }.disabled(value.buses.count>=16)
                Button {
                    if let id = selected { selected = nil;value.remove(id) }
                } label:{ Image(systemName:"minus") }.disabled(index == nil || value.buses.count<=1)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:8) {
                    if let i = index {
                        let bus = value.buses[i]
                        TextField("バス名",text:Binding(get:{ value.buses.first { $0.id == bus.id }?.name ?? "" },set:{ name in
                            if let n = value.buses.firstIndex(where:{ $0.id == bus.id }) { value.buses[n].name = name }
                        }))
                        Toggle("マスターへ送る",isOn:$value.buses[i].main).toggleStyle(.checkbox)
                        HStack {
                            Toggle("ミュート",isOn:strip.mute)
                            Toggle("ソロ",isOn:strip.solo)
                        }.toggleStyle(.button)
                        Divider()
                        Text("入力と送り量  dB").font(.headline)
                        ForEach(AudioRole.allCases,id:\.self) { send($0.rawValue,$0.label) }
                        ForEach(Array(value.buses.prefix(i))) { send($0.key,$0.name) }
                        ToolHint("役割の処理後の音と、前の段のバスを入力できます。同じ音を複数経路で送ると加算されます。")
                    } else {
                        Text("マスターに届くバス").font(.headline)
                        ForEach(value.buses) { b in
                            if (value.buses.contains { $0.strip.solo } ? b.strip.solo:b.main) && !b.strip.mute { Text(b.name) }
                        }
                        ToolHint("ソロを使うと、選んだバスだけをマスターへ送ります。個別の WAV には各バスの音が残ります。")
                    }
                }.padding(.trailing,4)
            }
        }
    }
    private func send(_ k:String,_ name:String)->some View {
        let db = Binding<Double>(get:{ index.flatMap { value.buses[$0].inputs[k] } ?? 0 },set:{ n in
            if let i = index { value.buses[i].inputs[k] = n }
        })
        let enabled = Binding<Bool>(get:{ index.flatMap { value.buses[$0].inputs[k] } != nil },set:{ on in
            if let i = index { value.buses[i].inputs[k] = on ? 0:nil }
        })
        return HStack {
            Toggle(name,isOn:enabled).toggleStyle(.checkbox).lineLimit(1)
            Spacer(minLength:1)
            if enabled.wrappedValue {
                Slider(value:db,in:-60...12,step:0.5).controlSize(.small).frame(width:70)
                Text(String(format:"%.1f",db.wrappedValue)).monospacedDigit().frame(width:42)
            }
        }
    }
    private func graph(_ r:BusReport)->some View {
        func number(_ v:Double?)->String { v.map { String(format:"%.1f",$0) } ?? "—" }
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("全体 \(number(r.lufs)) LUFS　幅 \(number(r.range)) LU　ピーク \(number(r.peak)) dBTP").monospacedDigit()
                Spacer()
                Picker("目標",selection:$target) {
                    ForEach([-14.0,-16,-18,-23,-24],id:\.self) { Text(String(Int($0))).tag($0) }
                }.frame(width:106)
                Button("CSV…") { job.perform { try ToolFile.save(r.csv,"ラウドネス","csv") ?? "" } }
            }
            LevelHistory(report:r,fps:p.fps,frame:editor.playhead,target:target) { f in
                editor.playback.pause();editor.playback.seek(f.clamped(to:0...max(0,p.duration-1)))
            }.frame(height:analyzeOriginal ? 212:81)
            HStack {
                Text("橙 400 ms　水色 3 秒　点線 目標　クリックで移動").font(.caption).foregroundStyle(Ink.dim)
                Spacer()
                if let url = saved {
                    Button("マスターを試聴") {
                        job.perform {
                            editor.playback.pause();player?.stop()
                            let audio = try AVAudioPlayer(contentsOf:url)
                            audio.currentTime = Double(editor.playhead)/Double(p.fps)
                            guard audio.play() else { throw StudioError("再生できません。") }
                            player = audio;return "試聴中"
                        }
                    }
                    Button("停止") { player?.stop();job.status = "" }
                }
            }
        }
    }
    private func run(_ dir:URL?) {
        let p = self.p,desk = analyzeOriginal ? nil:value
        reset()
        job.run("全編の音を処理しています…") { progress in
            let r = try await AudioDelivery.submix(p,desk:desk,to:dir,progress:progress)
            try Task.checkCancellation()
            report = r;saved = dir?.appendingPathComponent("Master.wav")
            return (dir == nil ? "測定完了":"WAV \(r.files.count) 件を保存")+"　マスター上限超過 \(r.clipped) サンプル"
        }
    }
    private func read() {
        job.perform {
            guard let url = ToolFile.choose(["komamix"]) else { return "" }
            value = try Submix.read(Data(contentsOf:url));selected = value.buses.first?.id;analyzeOriginal = false
            return "配線を読み込みました。"
        }
    }
}

