import KomaCore
import KomaRender
import SwiftUI

struct WaveTool:View {
    @Environment(Editor.self) private var editor
    @State private var layout = WaveLayout.five
    @State private var chosen = AudioRole.original
    @State private var trim = 0.0
    @State private var bits = 24
    @State private var mark = ""
    @State private var selection = true
    @State private var job = ToolTask()
    @State private var report:WaveReport?
    private var p:Project { editor.project }
    private var range:Range<Int>? { selection ? editor.cutRange : nil }
    private var selected:SpeakerSend { p.mix.send(chosen) }
    private var roles:[AudioRole] { p.renderTimeline.soundingRoles }
    private func bind(_ key:WritableKeyPath<SpeakerSend,Double>) -> Binding<Double> {
        Binding(get:{ selected[keyPath:key] },set:{ v in
            var s = selected; s[keyPath:key] = v
            editor.edit("サラウンド出力",merging:true) { $0.mix[chosen].speakers = s }
        })
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                ToolBlock("Broadcast Wave  ·  48 kHz") {
                    Picker("出力",selection:$layout) {
                        ForEach(WaveLayout.allCases,id:\.self) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Picker("PCM",selection:$bits) { Text("16 bit").tag(16); Text("24 bit").tag(24) }.frame(width:136)
                        Text("開始 TC")
                        TextField("00:00:00:00",text:$mark).monospacedDigit().frame(width:108)
                        if editor.cutRange != nil { Toggle("I / O のみ",isOn:$selection).onChange(of:selection) { _,_ in setTC() } }
                        Spacer()
                        Button("WAV に保存…") { write() }.buttonStyle(MarkButton()).disabled(roles.isEmpty)
                    }
                    StudioSlider("出力 dB",$trim,-36...12,step:0.1)
                    ToolHint("順序　" + layout.names(roles).joined(separator:"   /   "))
                    if roles.isEmpty { ToolHint("ミュートされていない音声が必要です。",warning:true) }
                }.disabled(job.working)
                if layout == .five || layout == .seven {
                    ToolBlock("役割ごとの送り先") {
                        Picker("役割",selection:$chosen) {
                            ForEach(AudioRole.allCases,id:\.self) { role in
                                Text(role.label+(roles.contains(role) ? "" : "  ·  無音")).tag(role)
                            }
                        }.pickerStyle(.segmented)
                        HStack(alignment:.center,spacing:20) {
                            field.frame(width:175,height:144)
                            VStack {
                                StudioSlider("正面 L / R",bind(\.front),0...2,percent:true)
                                StudioSlider("中央 C",bind(\.center),0...2,percent:true)
                                StudioSlider("低音 LFE",bind(\.lfe),0...2,percent:true)
                                StudioSlider("後方",bind(\.rear),0...2,percent:true)
                                if layout == .seven {
                                    StudioSlider("側面",bind(\.side),0...2,percent:true)
                                    StudioSlider("天井",Binding(get:{ selected.height ?? 0 },set:{ v in var s = selected;s.height = v;editor.edit("サラウンド出力",merging:true) { $0.mix[chosen].speakers = s } }),0...2,percent:true).help("立体音響（7.1.2）のベッドだけで使います")
                                }
                            }
                        }
                        HStack {
                            ToolHint("LFE は 120 Hz のローパスを通します。編集画面の再生はステレオです。")
                            Button("この役割を戻す") { editor.edit("送り先を初期化") { $0.mix[chosen].speakers = nil } }.buttonStyle(QuietButton())
                        }
                    }.disabled(job.working)
                    RoomListener(format:layout == .five ? .five : .seven)
                } else {
                    ToolHint(layout == .stems ? "役割ごとに 2 チャンネルを分けて記録します。読み込み側で前後左右に割り当て直す用途に使えます。" : "通常のミックスを 2 チャンネルで記録します。")
                }
                ToolStatus(job)
                if let r = report {
                    let peak = r.peak.map { String(format:"%.2f dBFS",$0) } ?? "無音"
                    ToolHint("ピーク \(peak)  ·  上限超過 \(r.clipped) サンプル"+(r.clipped > 0 ? "。出力 dB を下げて書き出し直してください。" : ""),warning:r.clipped > 0)
                }
            }.padding(18)
        }.onAppear { chosen = roles.first ?? .original; setTC() }
    }
    private var field:some View {
        ZStack {
            RoundedRectangle(cornerRadius:10).fill(Ink.canvas)
            VStack {
                HStack { badge("L",selected.front); Spacer(); badge("C",selected.center); Spacer(); badge("R",selected.front) }
                Spacer()
                HStack {
                    if layout == .seven { badge("Ls",selected.side) }
                    Spacer(); badge("LFE",selected.lfe); Spacer()
                    if layout == .seven { badge("Rs",selected.side) }
                }
                Spacer()
                HStack { badge("Lb",selected.rear); Spacer(); badge("Rb",selected.rear) }
            }.padding(9)
        }
    }
    private func badge(_ name:String,_ value:Double) -> some View {
        Text(name).font(.system(size:11,weight:.semibold)).frame(width:34,height:30)
            .foregroundStyle(value > 0.5 ? Ink.onMark : Ink.text)
            .background(Ink.mark.opacity(max(0.08,min(1,value))),in:RoundedRectangle(cornerRadius:7))
    }
    private func setTC() { mark = Timecode.smpte((p.settings.timecodeOffset ?? 0)+(range?.lowerBound ?? 0),fps:p.fps) }
    private func write() {
        guard let tc = Timecode.parse(mark,fps:p.fps) else { job.failure = "開始 TC を確認してください。"; return }
        guard let url = ToolFile.destination(p.name+" "+layout.label,"wav") else { return }
        let snapshot = p
        report = nil
        job.run("音声を保存しています") { progress in
            report = try await AudioDelivery.wave(snapshot,to:url,layout:layout,bits:bits,range:range,origin:tc,trim:trim,replace:true,progress:progress)
            return "「\(url.lastPathComponent)」を保存しました。"
        }
    }
}

