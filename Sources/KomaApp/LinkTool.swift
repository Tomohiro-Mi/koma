import SwiftUI
import KomaCore
import KomaRender

extension ToolFile {
    static func folder(_ message: String, create: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = create
        panel.message = message; panel.prompt = "選択"
        return panel.ask()
    }
}

struct LinkTool: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    var standalone = false
    @State private var missingOnly = true
    @State private var items: [MediaItem] = []
    @State private var links: [UUID:MediaLink] = [:]
    @State private var job = ToolTask()
    @State private var pending: MediaLink?
    @State private var candidate: MediaItem?
    @State private var confirm = false
    @State private var query = ""
    private var visible: [MediaItem] { items.filter { $0.matches(query) } }
    private var safe: [MediaLink] { visible.compactMap { links[$0.id] }.filter(\.automatic) }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                if standalone { Text("素材をつなぎ直す").font(.headline) }
                Text("\(visible.count) 件").foregroundStyle(Ink.dim)
                Spacer()
                if !standalone {
                    Toggle("見つからない素材のみ",isOn:$missingOnly).onChange(of:missingOnly) { reload() }.disabled(job.working)
                }
                TextField("素材を絞る",text:$query).frame(maxWidth:160)
                Button("再確認") { reload() }.buttonStyle(QuietButton()).disabled(job.working)
            }
            ToolHint("移動先で容量と内容を照合します。候補が複数ある場合や、以前の作品で照合情報がない場合は、パスと映像を確認して選びます。")
            if items.isEmpty {
                VStack { Image(systemName:"checkmark.circle").font(.title).foregroundStyle(Ink.mark)
                    Text("見つからない素材はありません") }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:8) {
                        ForEach(visible) { m in row(m) }
                    }
                }.disabled(job.working)
            }
            ToolStatus(job)
            HStack(spacing:8) {
                Button("フォルダーで探す…") { search() }.buttonStyle(QuietButton()).disabled(job.working || visible.isEmpty)
                if !missingOnly {
                    Button("全体の SHA-256 を記録") { sign() }.buttonStyle(QuietButton()).disabled(job.working || visible.isEmpty)
                }
                Spacer()
                if !safe.isEmpty { Button("一致した \(safe.count) 件を接続") { merge(safe) }.buttonStyle(MarkButton()).disabled(job.working) }
                if standalone { Button("閉じる") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction) }
            }
        }.onAppear { reload() }
        .alert("この素材につなぎ直しますか？",isPresented:$confirm) {
            Button("接続する") { if let pending, let candidate { merge([pending],override:candidate) } }
            Button("キャンセル",role:.cancel) {}
        } message: {
            if let pending, let candidate {
                Text("\(pending.source.path)\n↓\n\(candidate.path)\n\(pending.match?.rawValue ?? "")。内容を確認してください。異なる素材や照合情報がない場合は、以前の解析結果と外部プロキシを外します。")
            }
        }
    }
    private func reload() {
        links = [:]
        items = editor.project.media.filter { !BuiltInAudio.isBuiltIn($0.path) && (!missingOnly || $0.isMissing) }
    }
    @ViewBuilder private func row(_ m: MediaItem) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    Text(m.name).font(.system(size:13,weight:.medium)).lineLimit(1)
                    Text(m.path).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.dim).textSelection(.enabled).help(m.path)
                }
                Spacer()
                Text(m.fingerprint?.sha256 != nil ? "全体" : m.fingerprint == nil ? "未照合" : "抜粋").foregroundStyle(Ink.dim)
                Button("指定…") { choose(m) }.buttonStyle(QuietButton())
            }
            if let link = links[m.id] {
                if link.candidates.isEmpty { ToolHint("同じ仕様の候補なし。移動先でファイルを直接指定できます。") }
                else {
                    ForEach(link.candidates) { file in
                        HStack {
                            MediaThumb(item:file).frame(width:57,height:36)
                            VStack(alignment:.leading,spacing:1) {
                                Text(link.match?.rawValue ?? "").foregroundStyle(link.automatic ? Ink.mark : Ink.warn)
                                Text(file.path).lineLimit(1).truncationMode(.middle).help(file.path).textSelection(.enabled)
                            }
                            Spacer()
                            Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }.buttonStyle(QuietButton())
                            Button("接続") { pending = link; candidate = file; confirm = true }.buttonStyle(QuietButton())
                        }
                    }
                }
            }
        }.font(.system(size:11)).padding(10).background(Ink.raised,in:RoundedRectangle(cornerRadius:7))
    }
    private func choose(_ m: MediaItem) {
        let panel = NSOpenPanel(); panel.allowedContentTypes = MediaImporter.types.filter { $0 != .folder }
        guard let u = panel.ask() else { return }
        job.run("ファイルを照合中") { _ in
            let result = try await MediaLink.select(m,url:u)
            try Task.checkCancellation()
            links[m.id] = result
            return "候補を確認して「接続」を押してください。"
        }
    }
    private func search() {
        guard let dir = ToolFile.folder("移動先のフォルダーを選びます。子フォルダーも調べます。") else { return }
        let current = visible
        job.run("移動先を調べています") { progress in
            let found = try await MediaLink.search(current,in:dir,progress:progress)
            try Task.checkCancellation()
            links = Dictionary(uniqueKeysWithValues:found.map { ($0.id,$0) })
            let n = found.filter(\.automatic).count, empty = found.filter { $0.candidates.isEmpty }.count
            return "一致 \(n) 件　要確認 \(found.count-n-empty) 件　候補なし \(empty) 件"
        }
    }
    private func merge(_ list: [MediaLink],override file: MediaItem? = nil) {
        job.perform {
            try editor.apply("素材のつなぎ直し") { p in
                for link in list {
                    guard let match = file ?? link.candidates.first else { continue }
                    try link.update(match,in:&p)
                }
            }
            let ids = Set(list.map(\.id))
            editor.analyzeNew(editor.project.media.filter { ids.contains($0.id) })
            let rest = links.filter { !ids.contains($0.key) }
            reload(); links = rest
            return "\(list.count) 件をつなぎ直しました。"
        }
    }
    private func sign() {
        let current = visible.filter { !$0.isMissing }
        job.run("全体を読み取っています") { progress in
            var tags: [String:MediaFingerprint] = [:]
            for (i,m) in current.enumerated() {
                try Task.checkCancellation()
                if tags[m.path] == nil {
                    tags[m.path] = try await FileIdentity.verified(m.url) { fraction in progress((Double(i)+fraction)/Double(current.count)) }
                }
                if let a = m.fingerprint, let b = tags[m.path],
                   a.sample != b.sample || a.bytes != b.bytes || (a.sha256 != nil && a.sha256 != b.sha256) {
                    throw StudioError("「\(m.name)」は登録時と違います。「指定」で実体を確認してください。")
                }
            }
            try Task.checkCancellation()
            try editor.apply("素材の照合情報") { p in
                for i in p.media.indices { if let tag = tags[p.media[i].path] { p.media[i].fingerprint = tag } }
            }
            reload()
            return "\(tags.count) ファイルの全体を記録しました。"
        }
    }
}
