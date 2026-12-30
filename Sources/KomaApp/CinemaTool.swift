import SwiftUI
import KomaCore
import KomaRender

/// 映画館用の DCP と、配信会社用の IMF
struct CinemaTool:View {
    @Environment(Editor.self) private var editor
    @State private var spec = CinemaPackage()
    @State private var selection = false
    @State private var detail = false
    @State private var job = ToolTask()
    @State private var done:URL?
    private var p:Project { editor.project }
    private var ready:CinemaPackage { var s = spec;s.range = selection ? editor.cutRange : nil;return s }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                Picker("納品先",selection:$spec.kind) { ForEach(CinemaPackage.Kind.allCases,id:\.self) { Text($0.label).tag($0) } }.pickerStyle(.segmented).labelsHidden()
                ToolBlock("作品") {
                    HStack {
                        TextField("題名",text:$spec.title)
                        Picker("種類",selection:$spec.content) { ForEach(CinemaPackage.Content.allCases,id:\.self) { Text($0.label).tag($0) } }.frame(width:150)
                    }
                    HStack {
                        TextField("制作者",text:$spec.issuer)
                        TextField("言語",text:$spec.language).frame(width:70).help("音声の言語。日本語は ja、英語は en")
                        TextField("地域",text:$spec.territory).frame(width:70).help("公開する国。日本は JP")
                    }
                }
                ToolBlock("映像") {
                    if spec.kind == .dcp {
                        Picker("画面",selection:$spec.frame) { ForEach(CinemaPackage.Frame.allCases,id:\.self) { Text($0.label).tag($0) } }.pickerStyle(.segmented)
                    } else {
                        Picker("信号",selection:$spec.signal) { Text("SDR · Rec.709 10 bit").tag(VideoSignal.rec709);Text("HDR · BT.2100 PQ 12 bit").tag(VideoSignal.pq) }.pickerStyle(.segmented)
                    }
                    HStack {
                        Picker("合わせ方",selection:$spec.fit) { ForEach(CinemaPackage.Fit.allCases,id:\.self) { Text($0.label).tag($0) } }
                        Toggle("4K",isOn:$spec.fourK).toggleStyle(.checkbox)
                        if spec.kind == .dcp { Toggle("P3 の色を残す",isOn:$spec.wide).toggleStyle(.checkbox).help("P3 の素材や ACES の作品で、Rec.709 を超える色を映画館まで残します") }
                    }
                    DisclosureGroup("詳しい設定",isExpanded:$detail) {
                        VStack(alignment:.leading,spacing:8) {
                            if spec.kind == .dcp {
                                Picker("色を決めた部屋",selection:$spec.gamma) { Text("暗い部屋 · ガンマ 2.4").tag(2.4);Text("明るい部屋 · ガンマ 2.2").tag(2.2);Text("Mac の画面のまま · 1.96").tag(1.961) }
                                TextField("映倫などの区分（任意）",text:$spec.rating).frame(maxWidth:220)
                            } else {
                                Stepper("映像 \(spec.megabits == 0 ? "標準" : "\(spec.megabits) Mbit/s")",value:$spec.megabits,in:0...800,step:50)
                            }
                        }.padding(.top,6)
                    }
                    ToolHint(spec.summary(p))
                }
                HStack {
                    if editor.cutRange != nil { Toggle("I / O の区間だけ",isOn:$selection).toggleStyle(.checkbox) }
                    Text("最大 "+ByteCountFormatter.string(fromByteCount:Int64(ready.estimatedBytes(p)),countStyle:.file)).foregroundStyle(Ink.dim)
                    Spacer()
                    if let done { Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([done]) }.buttonStyle(QuietButton()) }
                    Button(spec.kind == .dcp ? "DCP を作る…" : "IMF を作る…") { write() }.buttonStyle(MarkButton()).disabled(p.duration == 0 || !CinemaPackage.isAvailable)
                }.disabled(job.working)
                ToolStatus(job)
                if !CinemaPackage.isAvailable { ToolHint("この書き出しに使う部品が見つかりません。配布版の Koma を使ってください。",warning:true) }
                else if spec.kind == .dcp { ToolHint("音は 5.1 で入ります。左右や中央への割り当ては「WAV・サラウンド」で決めます。暗号化（KDM）はしません。公開前に必ず映画館で試写してください。") }
                else { ToolHint("SMPTE ST 2067-21 の JPEG 2000 マスターです。配信会社ごとの仕様（色域・音声構成・字幕の別添え）を確認してください。") }
            }.padding(18)
        }.onAppear { if spec.title.isEmpty { spec.title = p.name } }
    }
    private func write() {
        let s = ready,snapshot = p
        guard let url = ToolFile.newDirectory(s.title+(s.kind == .dcp ? " DCP" : " IMF")) else { return }
        done = nil
        let state = job
        job.run("準備しています") { progress in
            let r = try await s.write(snapshot,to:url,note:{ text in Task { @MainActor in if state.working,!text.isEmpty { state.status = text } } },progress:progress)
            done = url
            return "\(r.frames) コマを書き出しました。\(r.title)"+(r.clipped > 0 ? "　音が \(r.clipped) サンプル上限を超えています。音量を下げて作り直してください。" : "")
        }
    }
}
