import SwiftUI
import KomaCore
import AppKit

struct ReviewTool: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @AppStorage("reviewer") private var author = "自分"
    @State private var note = ""
    @State private var reply = ""
    @State private var active:UUID?
    @State private var hideDone = true
    @State private var compare = false
    @State private var choice:UUID?
    @State private var failure = ""
    @State private var notice = ""
    private var p:Project { editor.project }
    private var threads:[ReviewLog.Thread] { (p.review?.threads(in:p) ?? []).filter { !hideDone || !$0.done } }

    var body: some View {
        Picker("表示",selection:$compare) {
            Text("時刻付きコメント").tag(false)
            Text("別シーケンスとの差分").tag(true)
        }.pickerStyle(.segmented).labelsHidden()
        if compare { differences } else { comments }
        ToolHint(failure,warning:true)
        ToolHint(notice)
    }
    private var differences: some View {
        VStack(alignment:.leading,spacing:12) {
            let versions = p.sequenceBank ?? []
            if let s = versions.first(where: { $0.id == choice }) ?? versions.first {
                let diff = p.compareSequence(s)
                HStack {
                    Text(p.activeSequence.name); Image(systemName:"arrow.right")
                    Picker("比較先",selection:Binding(get:{ s.id },set:{ choice = $0 })) {
                        ForEach(versions) { v in Text(v.name).tag(v.id) }
                    }.labelsHidden()
                    Text("\(diff.count) 件")
                }
                if diff.isEmpty { ToolHint("クリップとマーカーに変更はありません。") }
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:8) {
                        ForEach(diff.indices,id:\.self) { i in
                            Text(diff[i]).monospacedDigit().textSelection(.enabled); Divider()
                        }
                    }
                }
                ToolHint("同じトラック番号とクリップ ID を照合します。比較元を複製して別案を作ると、同じカットへの変更が分かります。")
            } else { ToolHint("「シーケンスと複合」で編集中の作品を複製し、別案を編集してから比較できます。"); Spacer() }
        }
    }
    private var comments: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                TextField("名前",text:$author).frame(width:126)
                Text(Timecode.smpte(editor.playhead,fps:p.fps)).monospacedDigit().foregroundStyle(Ink.mark)
                TextField("この位置へのコメント",text:$note).onSubmit { post(.comment) }
                Button("追加") { post(.comment) }.buttonStyle(MarkButton()).disabled(note.isEmpty)
            }
            HStack {
                Text("「\(p.activeSequence.name)」の指摘　\(threads.count) 件").lineLimit(1)
                Spacer(); Toggle("未解決のみ",isOn:$hideDone)
            }
            HStack(spacing:14) {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:5) {
                        ForEach(threads) { t in
                            Button { active = t.id; reply = "" } label: {
                                VStack(alignment:.leading,spacing:5) {
                                    HStack {
                                        Text(Timecode.smpte(t.position(in:p),fps:p.fps)).monospacedDigit()
                                        Spacer()
                                        Text(t.initial.author).lineLimit(1)
                                        Image(systemName:t.done ? "checkmark.circle" : "circle")
                                    }.foregroundStyle(Ink.dim).font(.caption)
                                    Text(t.initial.note).lineLimit(2)
                                }.padding(9).frame(maxWidth:.infinity,alignment:.leading).background(t.id == (active ?? threads.first?.id) ? Ink.raised : Ink.panel,in:RoundedRectangle(cornerRadius:6))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width:250)
                if let t = threads.first(where: { $0.id == active }) ?? threads.first {
                    VStack(alignment:.leading) {
                        ScrollView {
                            VStack(alignment:.leading,spacing:8) {
                                ForEach([t.initial]+t.replies) { e in
                                    HStack {
                                        Text(e.author).fontWeight(.medium)
                                        Spacer()
                                        Text(Date(timeIntervalSince1970:e.at),style:.date).font(.caption).foregroundStyle(Ink.dim)
                                    }
                                    Text(e.action == .resolve ? "解決済みにしました" : e.action == .reopen ? "再開しました" : e.note)
                                        .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                                    Divider()
                                }
                            }
                        }
                        HStack {
                            TextField("返信",text:$reply).onSubmit { post(.reply,t.id) }
                            Button("返信") { post(.reply,t.id) }.buttonStyle(QuietButton()).disabled(reply.isEmpty)
                        }
                        HStack {
                            Button(t.done ? "再開" : "解決済みにする") { post(t.done ? .reopen : .resolve,t.id) }.buttonStyle(QuietButton())
                            Spacer()
                            Button("編集位置へ") {
                                editor.playback.seek(t.position(in:p))
                                if let key = t.initial.anchor,p.clip(key) != nil { editor.selection = [key] }
                                dismiss()
                            }.buttonStyle(MarkButton())
                        }
                    }.padding(12).background(Ink.panel,in:RoundedRectangle(cornerRadius:7))
                } else { ToolHint("再生位置に指摘を追加すると、ここで返信や解決の管理ができます。").frame(maxWidth:.infinity,maxHeight:.infinity) }
            }
            HStack {
                Button("コメントの控えを保存…") { store(false) }
                Button("共有ファイルと同期…") { store(true) }
            }.buttonStyle(QuietButton())
            ToolHint("同じ作品のコピー間で使用できます。同期すると両方のコメントを合わせ、選んだファイルも更新します。映像や素材の場所は含みません。")
        }
    }
    private func post(_ action:ReviewLog.Entry.Action,_ key:UUID? = nil) {
        failure = ""; notice = ""
        do {
            let text = action == .comment ? note : action == .reply ? reply : ""
            var id:UUID?
            try editor.apply("コメントの変更") { project in
                id = try project.comment(text,author:author,at:editor.playhead,anchor:editor.single?.id,action:action,thread:key)
            }
            if action == .comment { note = ""; active = id } else { reply = "" }
        } catch { failure = error.localizedDescription }
    }
    private func store(_ sync:Bool) {
        failure = ""; notice = ""
        guard let file = sync ? ToolFile.choose(["komareview"],message:"両方のコメントを合わせてこのファイルを更新します。") : ToolFile.destination(p.name,"komareview") else { return }
        do {
            let log = p.review ?? ReviewLog(p)
            if !sync { try JSONEncoder().encode(log).write(to:file,options:.withoutOverwriting); notice = "控えを保存しました。"; return }
            let combined = try log.synchronize(file)
            editor.edit("コメントを同期") { q in q.review = combined; if q.sequenceKey == nil { q.sequenceKey = q.id } }
            notice = "合計 \(combined.entries.count) 件のコメント・返信・状態を同期しました。"
        } catch { failure = error.localizedDescription }
    }
}

struct SharedBinTool: View {
    @Environment(Editor.self) private var editor
    @AppStorage("reviewer") private var author = "自分"
    @AppStorage("sharedBinBookmarks") private var bookmarks = Data()
    @State private var search = ""
    private var favorites:[String] { (try? JSONDecoder().decode([String].self,from:bookmarks)) ?? [] }
    private func toggle(_ path:String) {
        var next = favorites
        if next.contains(path) { next.removeAll { $0 == path } }
        else { next.insert(path,at:0) }
        if let value = try? JSONEncoder().encode(next) { bookmarks = value }
    }
    @State private var bin:SharedBin?
    @State private var file:URL?
    @State private var lease:SharedBin.Lease?
    @State private var filter = ""
    @State private var status = ""
    @State private var failure = ""
    private var local:[MediaItem] { editor.project.media.filter { $0.path.hasPrefix("/") && (filter.isEmpty || $0.bin == filter) } }
    private var groups:[String] { Set(editor.project.media.compactMap(\.bin)).sorted() }
    var body: some View {
        ToolBlock("共有する素材の参照") {
            HStack {
                TextField("編集者名",text:$author).frame(width:108).disabled(lease != nil)
                Picker("素材棚",selection:$filter) {
                    Text("すべての外部素材").tag("")
                    ForEach(groups,id:\.self) { g in Text(g).tag(g) }
                }
                Text("\(local.count) 件")
                Button("新しいビンを保存…") { run { try create() } }.buttonStyle(QuietButton()).disabled(local.isEmpty || lease != nil)
                Button("開く…") { run { try pick() } }.buttonStyle(MarkButton()).disabled(lease != nil)
            }
            ToolHint("ビンにはファイルの場所と選択範囲が入ります。ほかの Mac で使う素材は、同じ場所で参照できる共有フォルダーに置きます。")
        }
        HStack {
            Menu("共通ビン　\(favorites.count)") {
                ForEach(favorites,id:\.self) { path in
                    let url = URL(fileURLWithPath:path)
                    Menu(url.deletingPathExtension().lastPathComponent) {
                        Button("開く") { run { try open(url) } }.disabled(lease != nil)
                        Text(path)
                        Button("一覧から外す") { toggle(path) }
                    }
                }
            }.fixedSize().disabled(favorites.isEmpty)
            if let file {
                Button(favorites.contains(file.path) ? "共通ビンから外す":"共通ビンに固定") { toggle(file.path) }
                TextField("名前・キーワード・列名=値",text:$search)
            } else { ToolHint("ビンを開いて固定すると、ほかの作品からも呼び出せます。") }
        }
        if let bin, let file {
            let matches = search.isEmpty ? bin.items:bin.items.filter { $0.matches(search) }
            HStack {
                Text(bin.name).fontWeight(.semibold).lineLimit(1)
                Text("第 \(bin.revision) 版　\(bin.modifiedBy)").foregroundStyle(Ink.dim)
                Spacer()
                if lease != nil { Text("編集中").foregroundStyle(Ink.mark) }
                else { Text(SharedBin.owner(file).map { $0 + " が編集中" } ?? "読み取り中").foregroundStyle(Ink.dim) }
                Button("再読込") { run { self.bin = try SharedBin.read(file) } }.buttonStyle(QuietButton())
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:6) {
                    ForEach(matches) { m in
                        HStack {
                            Image(systemName:m.kind == .video ? "film" : m.kind == .photo ? "photo" : "waveform")
                            Text(m.name).lineLimit(1)
                            Spacer()
                            Text(m.url.lastPathComponent).foregroundStyle(Ink.dim).lineLimit(1)
                        }.padding(.vertical,3); Divider()
                    }
                }
            }
            HStack {
                if let lease {
                    Button("選んだ棚の参照を追加") { run { try append(lease,bin) } }.buttonStyle(QuietButton()).disabled(local.isEmpty)
                    Button("編集を終了") { run { try release() } }.buttonStyle(QuietButton())
                } else {
                    Button("編集権を取る") { run { lease = try SharedBin.lock(file,as:author); self.bin = try SharedBin.read(file) } }.buttonStyle(QuietButton())
                }
                Spacer()
                Button("表示中の \(matches.count) 件を棚に追加") {
                    var added = 0
                    var subset = bin
                    subset.items = matches
                    editor.edit("共有ビンから追加") { added = $0.include(subset) }
                    status = "\(added) 件を追加しました。"
                }.buttonStyle(MarkButton()).disabled(matches.isEmpty)
            }
        } else { Spacer() }
        ToolHint("同じビンを編集できるのは同時に 1 人です。ページを離れると編集権を解放します。")
        ToolHint(failure,warning:true)
        ToolHint(status)
        .onDisappear { try? release() }
    }
    private func run(_ f:() throws -> Void) {
        failure = ""; status = ""
        do { try f() } catch { failure = error.localizedDescription }
    }
    private func create() throws {
        let name = filter.isEmpty ? editor.project.name : filter
        guard let url = ToolFile.destination(name,"komabin") else { return }
        let b = SharedBin(name:name,items:local,author:author)
        try b.create(at:url); file = url; bin = b; search = ""
    }
    private func pick() throws {
        guard let url = ToolFile.choose(["komabin"]) else { return }
        try open(url)
    }
    private func open(_ url:URL) throws {
        guard lease == nil else { throw StudioError("編集中のビンを閉じてください。") }
        bin = try SharedBin.read(url); file = url; search = ""
    }
    private func release() throws { defer { lease = nil }; try lease?.release() }
    private func append(_ lease:SharedBin.Lease,_ bin:SharedBin) throws {
        var items = bin.items
        var ids = Set(items.map(\.id))
        for m in local where ids.insert(m.id).inserted { items.append(m) }
        guard items.count > bin.items.count else { status = "すでにすべての素材が入っています。"; return }
        self.bin = try lease.update(bin,with:items); status = "共有ビンを更新しました。"
    }
}
