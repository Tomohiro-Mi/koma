import SwiftUI
import KomaCore
import KomaRender

struct IngestTool: View {
    @Environment(Editor.self) private var editor
    @State private var job = ToolTask()
    @State private var inputs: [InputMedia] = []
    @State private var current = ""
    @State private var format = InputMedia.Format.prores
    @State private var sound: Int?
    @State private var video: Int?
    @State private var captions: Int?
    @State private var cues: [SubtitleCue] = []
    @State private var atHead = false
    @State private var out: [URL] = []
    private var source: InputMedia? { inputs.first(where:{ $0.id == current }) }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if InputMedia.available {
                HStack {
                    Button("ファイルを選択…") { open() }.buttonStyle(MarkButton())
                    if !inputs.isEmpty {
                        Picker("対象",selection:$current) {
                            ForEach(inputs) { f in Text(f.url.lastPathComponent).tag(f.id) }
                        }.onChange(of:current) { reset() }
                        Text("\(inputs.count) 件").foregroundStyle(Ink.dim)
                    }
                }.disabled(job.working)
                if let s = source {
                    media(s).disabled(job.working)
                } else {
                    ToolHint("MXF・MKV・WebM・AVI・TS などを指定し、映像や音声の構成を確認します。SCC・MCC の字幕の取り込みにも使えます。")
                }
                ToolStatus(job)
                if !out.isEmpty {
                    HStack {
                        Button("出力を Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting(out) }.buttonStyle(QuietButton())
                        Button("\(out.count) 件を素材棚に追加") { editor.importMedia(out) }.buttonStyle(MarkButton()).disabled(job.working)
                    }
                }
            } else { ToolHint("変換・字幕抽出には、この Mac に FFmpeg と ffprobe が必要です。通常の読み込みからは macOS 対応素材を直接開けます。",warning:true) }
        }
    }
    private func media(_ s: InputMedia) -> some View {
        HStack(alignment:.top,spacing:14) {
            ScrollView {
                VStack(alignment:.leading,spacing:9) {
                    ToolBlock("ストリーム") {
                        ToolHint(s.url.path)
                        HStack { Text(Timecode.short(seconds:s.duration)); Spacer(); if let tc = s.timecode { Text("TC  "+tc).monospacedDigit() } }
                        ForEach(s.streams) { stream in
                            Text("#\(stream.id)   \(stream.kind)  ·  \(stream.format)  \(stream.language)").lineLimit(1).fontWeight(.medium)
                            if !stream.details.isEmpty || !stream.title.isEmpty { ToolHint(stream.details + "  " + stream.title) }
                        }
                    }
                }
            }.frame(width:252)
            ScrollView {
                VStack(alignment:.leading,spacing:9) {
                    if !s.videos.isEmpty || !s.audio.isEmpty {
                        ToolBlock("編集用ファイルを作成") {
                            Picker("形式",selection:$format) { ForEach(InputMedia.Format.allCases) { Text($0.title).tag($0) } }
                            if !format.audio && s.videos.count > 1 {
                                Picker("映像",selection:$video) {
                                    Text("先頭").tag(nil as Int?)
                                    ForEach(s.videos) { t in Text("#\(t.id)  \(t.format)").tag(t.id) }
                                }
                            }
                            if s.audio.count > 1 {
                                Picker("音声",selection:$sound) {
                                    Text(format.audio ? "先頭" : "すべて").tag(nil as Int?)
                                    ForEach(s.audio) { t in Text("#\(t.id)  \(t.language)  \(t.details)").tag(t.id) }
                                }
                            }
                            HStack {
                                Button("選択したファイルを変換…") { convert([s]) }.buttonStyle(QuietButton()).disabled(format.audio ? s.audio.isEmpty : s.videos.isEmpty)
                                if inputs.count > 1 { Button("全件を変換…") { convert(inputs) }.buttonStyle(QuietButton()) }
                            }
                            ToolHint("一括変換は先頭の映像と全音声を使います。音声単体は先頭の音声のみ。字幕は下で別に取り込みます。")
                        }
                    }
                    ToolBlock("埋め込み字幕の取り出し") {
                        Picker("対象",selection:$captions) {
                            ForEach(s.captions) { stream in
                                Text("#\(stream.id)  \(stream.language)  \(stream.format)").tag(stream.id).disabled(!stream.text)
                            }
                            Text("映像中の CC を検査").tag(nil as Int?)
                        }.onChange(of:captions) { cues = [] }
                        Button("文字を取り出す") { extract(s) }.buttonStyle(QuietButton())
                        if !cues.isEmpty {
                            ToolHint("\(cues.count) 件　" + String(cues[0].text.prefix(100)))
                            Toggle("再生位置から配置",isOn:$atHead)
                            HStack {
                                Button("SRT に保存…") { job.perform { try ToolFile.save(CaptionFormat.srt.write(cues),s.url.deletingPathExtension().lastPathComponent,"srt") ?? "" } }.buttonStyle(QuietButton())
                                Button("字幕トラックに追加") {
                                    let language = s.captions.first(where:{ $0.id == captions })?.language ?? "und"
                                    editor.edit("埋め込み字幕") { $0.addSubtitles(cues,preset:"caption",offset:atHead ? editor.playhead : 0,language:language) }
                                    job.status = "字幕を \(cues.count) 件追加しました。"
                                }.buttonStyle(MarkButton())
                            }
                        }
                    }
                }.padding(.trailing,6)
            }
        }
    }
    private func reset() {
        sound = nil; video = nil; captions = source?.captions.first(where:\.text)?.id
        cues = []
        if source?.videos.isEmpty == true && source?.audio.isEmpty == false { format = .pcm }
    }
    private func open() {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = true
        let list = panel.askAll()
        guard !list.isEmpty else { return }
        job.run("収録形式を確認中") { progress in
            var result = [InputMedia](), bad = [String]()
            for (i,url) in list.enumerated() {
                try Task.checkCancellation()
                do { result.append(try await InputMedia.inspect(url)) }
                catch is CancellationError { throw CancellationError() }
                catch { bad.append(url.lastPathComponent) }
                progress(Double(i+1)/Double(list.count))
            }
            try Task.checkCancellation()
            inputs = result; current = result.first?.id ?? ""; reset(); out = []
            return bad.isEmpty ? "" : "判別できないファイルが \(bad.count) 件あります（\(bad.prefix(3).joined(separator:"、"))）。"
        }
    }
    private func extract(_ s: InputMedia) {
        let stream = s.captions.first(where:{ $0.id == captions })
        cues = []
        job.run("字幕を取り出しています") { _ in
            let all = try await s.extract(stream)
            try Task.checkCancellation(); cues = all
            return "字幕を確認して保存または追加してください。"
        }
    }
    private func convert(_ list:[InputMedia]) {
        guard let root = ToolFile.folder("出力先を選びます。同名のファイルは上書きしません。",create:true) else { return }
        out = []
        job.run("編集用ファイルに変換中") { progress in
            var errors = [String]()
            for (i,source) in list.enumerated() {
                try Task.checkCancellation()
                let name = String(source.url.deletingPathExtension().lastPathComponent.prefix(90))
                let stem = name + "-" + format.rawValue
                var file = root.appendingPathComponent(stem+"."+format.suffix), n = 1
                while FileManager.default.fileExists(atPath:file.path) {
                    n += 1; file = root.appendingPathComponent(stem+"-\(n)."+format.suffix)
                }
                do {
                    _ = try await source.transcode(to:file,format:format,video:list.count == 1 ? video : nil,sound:list.count == 1 ? sound : nil) { f in
                        progress((Double(i)+f)/Double(list.count))
                    }
                    out.append(file)
                } catch is CancellationError { throw CancellationError() }
                catch { errors.append("\(name)  \(error.localizedDescription)") }
            }
            if let error = errors.first { throw StudioError("\(out.count) 件完了、\(errors.count) 件失敗。"+error) }
            return "\(out.count) 件を変換しました。"
        }
    }
}
