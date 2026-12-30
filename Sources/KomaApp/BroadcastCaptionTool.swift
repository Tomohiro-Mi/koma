import SwiftUI
import KomaCore
import KomaRender

struct BroadcastCaptionTool: View {
    @Environment(Editor.self) private var editor
    @State private var lane: UUID?
    @State private var drop = false
    @State private var profile = ProResFlavor.hq
    @State private var job = ToolTask()
    private var p: Project { editor.project }
    private var selection: Track? { p.captionTracks.first(where:{ $0.id == lane }) ?? p.captionTracks.first }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if let source = selection {
                let cues = p.captions(on:source.id,includeHidden:true)
                Picker("字幕トラック",selection:Binding(get:{ source.id },set:{ lane = $0 })) {
                    ForEach(p.captionTracks) { t in Text(t.name+" ・ "+(t.captionLanguage ?? "und")).tag(t.id) }
                }
                ToolHint("CC1 のポップオン字幕を出力します。1 行 32 文字、最大 2 行の基本英字と一部のアクセント文字に対応します。日本語は「納品とキュー」の字幕埋め込み、TTML などを使ってください。")
                HStack(alignment:.top,spacing:14) {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:5) {
                            ForEach(Array(cues.enumerated()),id:\.offset) { i,cue in
                                VStack(alignment:.leading,spacing:3) {
                                    Text("\(i+1)   "+Timecode.smpte(p.frames(cue.start),fps:p.fps)).font(.caption).monospacedDigit().foregroundStyle(Ink.dim)
                                    Text(cue.text).lineLimit(4)
                                }.padding(7).frame(maxWidth:.infinity,alignment:.leading).background(Ink.panel,in:RoundedRectangle(cornerRadius:5))
                            }
                        }
                    }.frame(maxWidth:265)
                    VStack(alignment:.leading,spacing:10) {
                        ToolBlock("SCC ファイル") {
                            Toggle("29.97 fps のドロップフレーム",isOn:$drop)
                            Button("SCC を保存…") {
                                job.perform {
                                    try ToolFile.save(BroadcastCaptions(cues:cues,drop:drop).scc(),p.name+" CC","scc") ?? ""
                                }
                            }.buttonStyle(QuietButton())
                        }
                        ToolBlock("字幕を選べる MOV") {
                            Picker("映像",selection:$profile) {
                                ForEach([ProResFlavor.proxy,.lt,.standard,.hq],id:\.self) { v in Text(v.label).tag(v) }
                            }
                            ToolHint("30 fps の作品全体を使います。字幕は映像に焼き込まず、独立トラックに格納します。")
                            Button("ProRes と CC1 を書き出す…") { movie(cues) }.buttonStyle(MarkButton()).disabled(p.fps != 30)
                        }
                        Button("表示タイミングを検査") {
                            job.perform {
                                let result = try BroadcastCaptions(cues:cues,drop:drop)
                                return "\(result.count) 件が送出枠に収まります。先頭のデータは "+Timecode.smpte(result.firstFrame,fps:30,drop:drop)+" です。"
                            }
                        }.buttonStyle(QuietButton())
                    }
                }.disabled(job.working)
                ToolStatus(job)
            } else {
                ToolHint("先に「字幕と言語」で字幕を作成します。既存の SCC・MCC・埋め込み字幕は「素材の変換と字幕抽出」から取り込めます。")
            }
        }
    }
    private func movie(_ cues:[SubtitleCue]) {
        guard let file = ToolFile.destination(p.name+" CC","mov") else { return }
        job.run("字幕付き MOV を書き出しています") { progress in
            let result = try BroadcastCaptions(cues:cues)
            try await result.writeMovie(p,to:file,profile:profile,progress:progress)
            return "「\(file.lastPathComponent)」に \(result.count) 件を格納しました。"
        }
    }
}
