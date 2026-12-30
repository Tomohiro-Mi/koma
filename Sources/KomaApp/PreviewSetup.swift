import KomaCore
import KomaRender
import SwiftUI

/// 長い素材の変換中も編集は続けられる。完成したファイルは中止時にも再利用できる。
@MainActor @Observable final class PreviewJob {
    private(set) var task: Task<Void,Never>?
    private(set) var progress = 0.0
    private(set) var label = ""
    private var id: UUID?

    private var queued: [(UUID,[MediaItem],PreviewFiles.Preset,ProxyOptions)] = []
    func make(_ items: [MediaItem], preset:PreviewFiles.Preset = .standard, options:ProxyOptions = .init(), editor: Editor) {
        guard !items.isEmpty else { return }
        if task != nil { queued.append((editor.project.id,items,preset,options)); return }
        let token = UUID()
        id = token; progress = 0
        task = Task {
            var made = 0, errors = [String]()
            let total = items.reduce(0.0) { $0+$1.duration }
            var seconds = 0.0
            for (i,m) in items.enumerated() {
                guard !Task.isCancelled else { break }
                let offset = seconds
                label = "軽量化 \(i+1)/\(items.count)　\(m.name)"
                do {
                    _ = try await PreviewFiles.create(m,preset:preset,options:options) { value in
                        Task { @MainActor in
                            if self.id == token { self.progress = max(self.progress, (offset+m.duration*value)/total) }
                        }
                    }
                    made += 1
                } catch is CancellationError { break }
                catch { errors.append(m.name) }
                seconds += m.duration
            }
            if editor.isOpen { editor.playback.reloadProxies() }
            if Task.isCancelled { editor.toast = "軽量化を中止しました。完成した \(made) 本は使えます" }
            else if errors.isEmpty {
                let note = editor.playback.quality == .full || !editor.playback.prefersProxies ? "。画質メニューで軽量ファイルを有効にできます" : ""
                editor.toast = "\(made) 本の軽量ファイルを作りました" + note
            } else {
                editor.toast = "\(made) 本が完了。「\(errors[0])」など \(errors.count) 本は作成できず、元の映像を使います"
            }
            id = nil; task = nil
            if Task.isCancelled { queued.removeAll() }
            while task == nil && !queued.isEmpty {
                let next = queued.removeFirst()
                if editor.isOpen && next.0 == editor.project.id { make(next.1,preset:next.2,options:next.3,editor:editor) }
            }
        }
    }
}

extension Editor {
    func offerProxies(_ items: [MediaItem]) {
        guard sheet == nil, busy == nil, isOpen else { return }
        guard previewJob.task == nil else { toast = "ほかの動画を軽量化しています"; return }
        let files = items.filter { PreviewFiles.Preset.compact.applies($0) && !$0.isMissing }
        guard !files.isEmpty else { toast = "長辺が \(PreviewFiles.Preset.compact.rawValue) px を超える動画が対象です"; return }
        sheet = .proxies(files)
    }
}

struct PreviewProgress: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        let job = editor.previewJob
        if let task = job.task {
            HStack(spacing: 3) {
                Image(systemName: "bolt.fill").foregroundStyle(Ink.mark)
                Text("\(Int(100*job.progress))%").monospacedDigit()
                IconButton(symbol: "xmark", name: "軽量ファイルの作成を中止", size: 10) { task.cancel() }
            }.font(.system(size: 11)).foregroundStyle(Ink.dim).help(job.label)
        }
    }
}

struct PreviewSetup: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    let items: [MediaItem]
    @State private var needed: [MediaItem]?
    @AppStorage("proxyNotice") private var notice = true
    @State private var options = ProxyOptions()
    private var preset:PreviewFiles.Preset { PreviewFiles.Preset(rawValue:options.longEdge) ?? .standard }
    private var eligible:[MediaItem] { items.filter(preset.applies) }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("再生用の軽量ファイル").font(.system(size:18,weight:.bold))
            Text("編集とマルチカム用のコピーです。書き出しには元の素材が必要です。").fixedSize(horizontal:false,vertical:true)
            PreviewControls(options:$options)
            Toggle("使用時にプレビューへ PROXY と表示",isOn:$notice)
            if eligible.isEmpty { Text("このサイズを超える動画がありません。長辺を小さくしてください。").foregroundStyle(Ink.warn) }
            if let needed {
                let bytes = ByteCountFormatter.string(fromByteCount:PreviewFiles.estimatedBytes(needed,preset:preset,options:options),countStyle:.file)
                Text("作成  \(needed.count) 本（約 \(bytes)）　・　作成済み  \(eligible.count-needed.count) 本").fontWeight(.semibold)
            } else { ProgressView().controlSize(.small) }
            HStack {
                Spacer()
                Button("閉じる") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                Button("設定のみ保存") { editor.setProxy(options); dismiss() }.buttonStyle(QuietButton())
                if let needed,!needed.isEmpty {
                    Button("作成を始める") {
                        editor.setProxy(options)
                        editor.previewJob.make(needed,preset:preset,options:options,editor:editor)
                        dismiss()
                    }.buttonStyle(MarkButton()).keyboardShortcut(.defaultAction)
                }
            }
        }.font(.system(size:13)).foregroundStyle(Ink.text).padding(20).frame(width:502).background(Ink.panel)
            .onAppear { options = editor.proxyOptions }
            .task(id:options) {
                needed = nil
                let files = await PreviewFiles.find(eligible,preset:preset,options:options,useAttached:false)
                guard !Task.isCancelled else { return }
                needed = eligible.filter { !files.contains($0) }
            }
    }
}

struct ProxyNotice: View {
    let playback:Playback
    @AppStorage("proxyNotice") private var show = true
    var body:some View {
        let offline = playback.offlineProxyOnScreen
        if offline || (show && playback.proxyOnScreen) {
            Text(offline ? "PROXY ・ 原本オフライン" : "PROXY").font(.system(size:10,weight:.bold,design:.monospaced))
                .padding(.horizontal,7).padding(.vertical,4)
                .foregroundStyle(.white).background(.black.opacity(0.68),in:RoundedRectangle(cornerRadius:4))
                .padding(8).allowsHitTesting(false)
        }
    }
}
