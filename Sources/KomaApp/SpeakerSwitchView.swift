import SwiftUI
import KomaCore
import KomaRender

struct SpeakerSwitchView: View {
    let session:Multicam
    let apply:(Multicam)->Void
    @State private var options:SpeakerSwitch.Options
    @State private var job = ToolTask()
    @Environment(\.dismiss) private var dismiss

    init(_ session:Multicam,apply:@escaping (Multicam)->Void) {
        self.session = session; self.apply = apply
        _options = State(initialValue:SpeakerSwitch.Options(session))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            Text("話者のマイクでカメラを切り替え").font(.headline)
            ToolHint("同期済みの映像に話者ごとのマイクを割り当てます。短い音を除き、相対的に大きな声が続いた位置で切り替えます。共通のミックス音声だけでは特定できません。")
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Picker("全景",selection:$options.wide) {
                        Text("使わない").tag(Int?.none)
                        ForEach(session.cameras.indices,id:\.self) { i in Text("\(i+1)　"+session.cameras[i].name).tag(Optional(i)) }
                    }.frame(width:235)
                    Spacer()
                    Text("複数の声が重なった時と長い無音時に使用").font(.caption).foregroundStyle(Ink.dim)
                }
                HStack {
                    Text("映像").frame(width:130,alignment:.leading)
                    Text("マイク元").frame(width:144,alignment:.leading)
                    Text("音声トラック").frame(width:84)
                    Text("チャンネル").frame(width:86)
                    Text("感度補正").frame(width:96)
                }.foregroundStyle(Ink.dim).font(.caption)
                ScrollView {
                    LazyVStack(spacing:7) {
                        ForEach(session.cameras.indices,id:\.self) { index in row(index) }
                    }
                }.frame(height:min(175,CGFloat(session.cameras.count*36)))
                HStack {
                    Stepper(String(format:"最短 %.1f 秒",options.hold),value:$options.hold,in:0.4...12,step:0.1)
                    Spacer()
                    Stepper(String(format:"先行 %.2f 秒",options.lead),value:$options.lead,in:-1...1,step:0.02)
                    Spacer()
                    Stepper(String(format:"音量差 %.1f dB",options.advantage),value:$options.advantage,in:1...24,step:0.5)
                }.monospacedDigit()
                HStack {
                    Stepper(String(format:"無音判定 %.0f dB",options.threshold),value:$options.threshold,in:-90 ... -10,step:1)
                    Spacer()
                    Stepper(String(format:"全景に戻る無音 %.1f 秒",options.silence),value:$options.silence,in:0.3...10,step:0.1)
                        .disabled(options.wide == nil)
                }.monospacedDigit()
            }.disabled(job.working)
            ToolStatus(job)
            HStack {
                Text("今の切り替えを置き換えます。取り消し可。").foregroundStyle(Ink.dim)
                Spacer()
                Button("戻る") { job.cancel();dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                Button("切り替え案を作成") { start() }.buttonStyle(MarkButton()).disabled(job.working)
            }
        }.padding(20).frame(width:640).font(.system(size:12)).background(Ink.panel).foregroundStyle(Ink.text)
    }

    @ViewBuilder private func row(_ i:Int) -> some View {
        HStack {
            Text("\(i+1)　\(session.cameras[i].name)").lineLimit(1).truncationMode(.middle).frame(width:130,alignment:.leading)
            if options.wide == i {
                Text("全景").foregroundStyle(Ink.mark); Spacer()
            } else {
                Picker("マイク元",selection:Binding(get:{options.inputs[i]?.audio},set:{ v in options.inputs[i] = v.map { SpeakerSwitch.Feed($0) } })) {
                    Text("使わない").tag(Int?.none)
                    ForEach(session.cameras.indices.filter { session.cameras[$0].hasAudio },id:\.self) { k in
                        Text("\(k+1)　\(session.cameras[k].name)").tag(Optional(k))
                    }
                }.labelsHidden().frame(width:144)
                if let feed = options.inputs[i] {
                    Stepper("\(feed.stream+1)",value:Binding(get:{feed.stream},set:{ options.inputs[i]?.stream = $0 }),in:0...63)
                        .frame(width:84)
                    Picker("音の左右",selection:Binding(get:{feed.side},set:{options.inputs[i]?.side = $0})) {
                        ForEach(SpeakerSwitch.Side.allCases) { x in Text(x.rawValue).tag(x) }
                    }.labelsHidden().frame(width:86)
                    Stepper(String(format:"%+.0f dB",feed.trim),value:Binding(get:{feed.trim},set:{options.inputs[i]?.trim = $0}),in:-30...30,step:1)
                        .frame(width:96).monospacedDigit()
                }
                Spacer(minLength:0)
            }
        }.frame(height:27)
    }
    private func start() {
        let settings = options
        job.run("話者ごとの音を解析中") { progress in
            let cam = try await SpeakerSwitch.propose(session,options:settings,progress:progress)
            try Task.checkCancellation()
            apply(cam)
            dismiss()
            return ""
        }
    }
}

