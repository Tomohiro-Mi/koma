import SwiftUI
import KomaCore
import KomaRender

extension Editor {
    private var autoProxyKey: String { "proxyOptIn."+project.id.uuidString }
    private func approved(_ options:ProxyOptions) -> Bool {
        UserDefaults.standard.string(forKey:autoProxyKey) == PreviewFiles.storage(options).standardizedFileURL.resolvingSymlinksInPath().path
    }
    var proxyOptions: ProxyOptions {
        if var saved = project.previewOptions {
            saved.automatic = saved.automatic && approved(saved)
            return saved
        }
        var o = ProxyOptions()
        o.longEdge = PreviewFiles.Preset(rawValue:UserDefaults.standard.integer(forKey:"proxyEdge"))?.rawValue ?? 960
        return o
    }
    func setProxy(_ options: ProxyOptions) {
        let path = PreviewFiles.storage(options).standardizedFileURL.resolvingSymlinksInPath().path
        UserDefaults.standard.set(options.automatic ? path : nil,forKey:autoProxyKey)
        edit("軽量ファイルの設定") { $0.previewOptions = options }
        playback.reloadProxies()
    }
    func makeAutomaticProxies(_ items: [MediaItem]) {
        guard let o = project.previewOptions,o.automatic,approved(o),
              let preset = PreviewFiles.Preset(rawValue:o.longEdge) else { return }
        previewJob.make(items.filter(preset.applies),preset:preset,options:o,editor:self)
    }
}

struct PreviewControls: View {
    @Binding var options: ProxyOptions
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Picker("長辺",selection:$options.longEdge) {
                    ForEach(PreviewFiles.Preset.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Picker("形式",selection:$options.format) {
                    ForEach(ProxyOptions.Format.allCases) { Text($0.title).tag($0) }
                }
            }
            HStack {
                Text(options.directory ?? "この Mac のキャッシュ").lineLimit(1).truncationMode(.middle).help(PreviewFiles.storage(options).path)
                Spacer()
                if options.directory != nil { Button("既定に戻す") { options.directory = nil }.buttonStyle(.plain) }
                Button("保存先…") {
                    if let u = ToolFile.folder("選択した場所に「Koma Proxies」を作ります。",create:true) { options.directory = u.path }
                }.buttonStyle(QuietButton())
            }
            Toggle("プロキシに PROXY の文字を焼き込む",isOn:$options.burnIn)
            Toggle("音声も複製する（原本がオフラインのときに使用）",isOn:$options.includeSound)
            Toggle("この Mac では素材の読み込み時に自動で作成",isOn:$options.automatic)
            ToolHint("透明度のある動画は ProRes 4444 で保存します。作成中も編集できます。")
        }
    }
}

struct ProxyTool: View {
    @Environment(Editor.self) private var editor
    @State private var options = ProxyOptions()
    @State private var selected: UUID?
    @State private var candidate: MediaItem?
    @State private var search = ""
    @State private var job = ToolTask()
    private var items: [MediaItem] { editor.project.media.filter { $0.kind == .video && $0.matches(search) } }
    private var current: MediaItem? { selected.flatMap { editor.project.media($0) } }
    var body: some View {
        HStack(alignment:.top,spacing:16) {
            VStack(alignment:.leading,spacing:6) {
                TextField("動画を検索",text:$search)
                ScrollView {
                    LazyVStack(spacing:3) {
                        ForEach(items) { m in
                            Button { selected = m.id; candidate = nil } label:{
                                HStack {
                                    MediaThumb(item:m).frame(width:46,height:32)
                                    VStack(alignment:.leading,spacing:2) {
                                        Text(m.name).lineLimit(1)
                                        let status = m.attachedProxy != nil ? "外部を指定" : editor.playback.previews.contains(m) ? "作成済み" : "元の素材"
                                        Text(status).font(.caption).foregroundStyle(Ink.dim)
                                    }
                                    Spacer()
                                }.padding(5).contentShape(Rectangle()).background(selected == m.id ? Ink.mark.opacity(0.15) : Ink.panel,in:RoundedRectangle(cornerRadius:5))
                            }.buttonStyle(.plain)
                        }
                    }
                }.disabled(job.working)
            }.frame(width:205)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    PreviewControls(options:$options)
                    HStack {
                        Button("設定を保存") { editor.setProxy(options); job.status = "設定を保存しました。" }.buttonStyle(QuietButton())
                        Spacer()
                        if editor.previewJob.task != nil { PreviewProgress() }
                        else { Button("一覧から作成") { create(items) }.buttonStyle(MarkButton()).disabled(items.isEmpty) }
                    }
                    Divider()
                    if let m = current {
                        Text(m.name).fontWeight(.medium).lineLimit(1)
                        HStack {
                            Button("外部ファイルを指定…") { choose(m) }.buttonStyle(QuietButton())
                            if m.attachedProxy != nil {
                                Button("外す") { attach(nil,to:m) }.buttonStyle(QuietButton())
                            }
                            if let url = editor.playback.previews.location(m) {
                                Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(QuietButton())
                            }
                        }.disabled(job.working)
                        if let path = m.attachedProxy { ToolHint(path,warning:!FileManager.default.isReadableFile(atPath:path)) }
                        if let file = candidate {
                            HStack {
                                MediaThumb(item:file).frame(width:96,height:60)
                                Text(file.url.lastPathComponent).lineLimit(2)
                                Spacer()
                                Button("接続") { attach(file,to:m) }.buttonStyle(MarkButton())
                            }
                        } else {
                            ToolHint("元と同じ長さ・フレームレート・画面比の動画を指定できます。両方に開始 TC がある場合は一致を確認します。外部指定を優先し、書き出しでは原本を使います。")
                        }
                    }
                    ToolStatus(job)
                }.padding(.trailing,6)
            }
        }.onAppear { selected = editor.single?.mediaID ?? items.first?.id; options = editor.proxyOptions }
    }
    private func create(_ list:[MediaItem]) {
        let preset = PreviewFiles.Preset(rawValue:options.longEdge) ?? .standard
        let needed = list.filter { preset.applies($0) && !$0.isMissing && $0.attachedProxy == nil }
        guard !needed.isEmpty else { job.failure = "長辺が \(options.longEdge) px を超える、外部プロキシ未指定の動画がありません。"; return }
        job.failure = ""; job.status = "設定を保存し、\(needed.count) 件を確認しています。"
        editor.setProxy(options)
        editor.previewJob.make(needed,preset:preset,options:options,editor:editor)
    }
    private func choose(_ m:MediaItem) {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.movie]
        guard let file = panel.ask() else { return }
        candidate = nil
        job.run("指定された動画を確認中") { _ in
            let video = try await PreviewFiles.validateAttachment(file,for:m)
            try Task.checkCancellation()
            candidate = video
            return "映像の内容も確認してから接続してください。"
        }
    }
    private func attach(_ file:MediaItem?,to m:MediaItem) {
        editor.edit(file == nil ? "外部プロキシを外す" : "外部プロキシを接続") { p in
            for i in p.media.indices where p.media[i].path == m.path { p.media[i].attachedProxy = file?.path }
        }
        candidate = nil; editor.playback.reloadProxies()
        job.status = file == nil ? "指定を外しました。" : "同じ原本を使う素材に設定しました。"; job.failure = ""
    }
}
