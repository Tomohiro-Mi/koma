import SwiftUI
import KomaCore
import KomaRender

struct AuditTool:View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var options=QualityAudit.Options()
    @State private var marked=false
    @State private var detailed=false
    @State private var file=false
    @State private var job=ToolTask()
    @State private var decoded:DeliveryReadback?
    @State private var selected:QualityAudit.Finding.Kind?
    @State private var cursor=0
    @State private var focus:QualityAudit.Finding?
    private var p:Project { editor.project }
    private var audit:QualityAudit? {
        if let saved=editor.renders.lastAudit,saved.0==p.id,saved.1==editor.revision { return saved.2 }
        return nil
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Picker("対象",selection:$file) { Text("タイムライン").tag(false);Text("完成ファイル").tag(true) }
                    .labelsHidden().pickerStyle(.segmented).frame(width:230)
                Spacer()
                if !file && editor.cutRange != nil { Toggle("I / O のみ",isOn:$marked) }
                if !file {
                    Button(detailed ? "設定を閉じる" : "検査設定") { detailed.toggle() }.buttonStyle(QuietButton(isOn:detailed))
                }
                Button(file ? "選んで検査…" : "検査を開始") { if file { read() } else { run() } }.buttonStyle(MarkButton())
                    .disabled(!file && (p.duration<=0 || (!options.sound && !options.picture && !options.text)))
            }.disabled(job.working)
            if file { media }
            else if detailed || audit==nil { settings }
            else if let report=audit { results(report) }
            ToolStatus(job)
        }.onAppear {
            cursor=editor.playhead
            if let prior=audit { options=prior.options;marked=prior.frames != 0..<p.duration }
        }
    }
    private var settings:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:9) {
                ToolBlock("映像と字幕") {
                    HStack(spacing:18) {
                        Toggle("映像",isOn:$options.picture)
                        Toggle("元の解像度で描画",isOn:$options.fullResolution).disabled(!options.picture)
                        Toggle("字幕と空き枠",isOn:$options.text)
                    }
                    HStack {
                        StudioSlider("黒・白 秒",$options.blackSeconds,0...5,step:0.01)
                        StudioSlider("静止 秒",$options.freezeSeconds,0.1...15,step:0.1)
                    }.disabled(!options.picture)
                    ToolHint("各コマの明るさと前のコマとの差を縮小画像で比較します。明滅・静止は目視の手がかりです。写真や暗転も候補に含まれます。")
                }
                ToolBlock("音") {
                    Toggle("ステレオミックスと無音・逆相を検査",isOn:$options.sound)
                    HStack {
                        StudioSlider("無音 秒",$options.silenceSeconds,0.05...20,step:0.05)
                        StudioSlider("無音 dBFS",$options.silenceDB,-100 ... -20,step:1)
                    }.disabled(!options.sound)
                    HStack {
                        StudioSlider("LUFS",$options.target.lufs,-36 ... -8,step:0.5)
                        StudioSlider("dBTP",$options.target.ceiling,-12...0,step:0.1)
                    }.disabled(!options.sound)
                    ToolHint("タイムラインの検査値は全体の音量調整と圧縮の前です。配信するファイルの数値は「完成ファイル」で測定できます。")
                }
            }
        }.disabled(job.working)
    }
    private func label(_ x:Double?,_ unit:String) -> String { (x.map { String(format:"%.2f",$0) } ?? "—")+" "+unit }
    @ViewBuilder private var media:some View {
        if let r=decoded {
            ToolBlock(r.item) {
                HStack {
                    Text(r.check);Spacer()
                    if let s=r.size,s.count==2 { Text("\(s[0]) × \(s[1])") }
                    if let n=r.frames { Text("\(n) コマ") }
                    if let t=r.seconds { Text(String(format:"%.3f 秒",t)) }
                }
                if let rate=r.audioRate {
                    Text("\(r.audioChannels ?? 0) ch　\(String(rate)) Hz　"+label(r.lufs,"LUFS")+"　"+label(r.truePeak,"dBTP")).monospacedDigit()
                }
                if let n=r.subtitleTracks { Text("字幕 \(n) トラック") }
                ForEach(r.messages,id:\.self) { ToolHint($0) }
                Button("JSON を保存…") { job.perform { try ToolFile.save(r.json,r.item+" QC","json") ?? "" } }.buttonStyle(QuietButton())
            }
        }
        ToolHint("完成した MOV、MP4、MXF、WebM、GIF または音声ファイルからコマ数・長さや音を読み取ります。形式により FFmpeg と ffprobe が必要です。")
        Spacer()
    }
    @ViewBuilder private func results(_ r:QualityAudit) -> some View {
        HStack {
            Picker("絞り込み",selection:$selected) {
                Text("すべて（\(r.identified)）").tag(nil as QualityAudit.Finding.Kind?)
                ForEach(QualityAudit.Finding.Kind.allCases.filter { kind in r.findings.contains { $0.kind==kind } },id:\.self) {
                    Text($0.rawValue).tag(Optional($0))
                }
            }.frame(width:200)
            Spacer()
            Text("\(r.pictureFrames) コマ　"+label(r.lufs,"LUFS")+"　"+label(r.truePeak,"dBTP")+"　"+label(r.dynamicRange,"LU LRA"))
                .font(.caption.monospacedDigit()).lineLimit(1)
        }
        HStack(alignment:.top,spacing:10) {
            ScrollView {
                let filtered=r.findings.filter { selected == nil || $0.kind==selected }
                LazyVStack(alignment:.leading,spacing:5) {
                    if filtered.isEmpty { ToolHint("この条件の確認候補はありません。") }
                    ForEach(filtered) { issue in
                        Button {
                            focus=issue;cursor=issue.first
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                HStack {
                                    Text(issue.kind.rawValue).fontWeight(.medium)
                                    Spacer()
                                    Text(r.stamp(issue.first)).monospacedDigit()
                                }
                                Text(issue.note).lineLimit(3).font(.caption).multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                            }.padding(4).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                        }.buttonStyle(QuietButton(isOn:issue.id==focus?.id))
                    }
                }
            }
            VStack(alignment:.leading,spacing:9) {
                ToolStill(project:p,frame:cursor,pixels:600).frame(height:155)
                HStack {
                    Slider(value:Binding(get:{Double(cursor)},set:{cursor=Int($0)}),in:0...Double(max(1,p.duration-1)),step:1)
                    Text(r.stamp(cursor)).font(.caption.monospacedDigit())
                }
                HStack {
                    Button("ここへ移動") { editor.playback.seek(cursor);dismiss() }.buttonStyle(QuietButton())
                    if let item=focus {
                        Button("範囲を I / O に") {
                            editor.markedTime.set(item.first..<item.last)
                            editor.playback.seek(item.first);dismiss()
                        }.buttonStyle(QuietButton())
                    }
                }
                ToolHint(r.truncated ? "件数が 1 万件を超えました。区間を絞って確認できます。" : "意図した演出も表示されます。必要な候補だけ絞り込んでください。")
            }.frame(width:279)
        }
        HStack {
            Button("CSV…") { job.perform { try ToolFile.save(r.csv,p.name+" 検査結果","csv") ?? "" } }.buttonStyle(QuietButton())
            Button("JSON…") { job.perform { try ToolFile.save(r.json,p.name+" 検査結果","json") ?? "" } }.buttonStyle(QuietButton())
            Spacer()
            Button("表示中の候補にマーカーを付ける") {
                var added=0
                let types=selected.map { Set([$0]) } ?? Set(QualityAudit.Finding.Kind.allCases)
                editor.edit("検査結果にマーカーを追加") { added=r.mark(&$0,kinds:types) }
                editor.renders.lastAudit=(p.id,editor.revision,r)
                job.status="マーカーを \(added) 件追加しました。"
            }.buttonStyle(QuietButton()).disabled(r.findings.isEmpty)
        }.disabled(job.working)
    }
    private func run() {
        let snapshot=p,rev=editor.revision,config=options
        var settings=ExportSettings();settings.shortSide=0;settings.range=marked ? editor.cutRange : nil
        job.run("作品を検査しています") { progress in
            let r=try await QualityAudit.run(snapshot,settings:settings,options:config,progress:progress)
            try Task.checkCancellation()
            selected=nil;focus=r.findings.first;cursor=focus?.first ?? r.frames.lowerBound
            editor.renders.lastAudit=(snapshot.id,rev,r);detailed=false
            return ""
        }
    }
    private func read() {
        guard let url=ToolFile.choose(["mov","mp4","mxf","webm","m4v","gif","m4a","wav","mp3","flac","aiff","opus"]) else { return }
        decoded=nil
        job.run("ファイルを読み戻しています") { progress in
            let r=try await DeliveryReadback.read(url,progress:progress)
            try Task.checkCancellation();decoded=r;return ""
        }
    }
}
