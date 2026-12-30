import SwiftUI
import KomaCore
import KomaRender

struct MediaDesk: View {
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var search = MediaQuery()
    @State private var advanced = false
    @State private var job = ToolTask()
    @State private var selected: UUID?
    @State private var log = MediaLog()
    @State private var field = ""
    @State private var name = ""
    @State private var bin = ""
    @State private var favorite = false
    @State private var tab = 0
    @State private var info: SourceInfo?
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var label = ""
    @State private var rangeNote = ""
    @State private var tag = ""
    @State private var rating = 0
    @State private var confirm = false
    @State private var batch = false
    private var p: Project { editor.project }
    private var current: MediaItem? { selected.flatMap { p.media($0) } }
    private var media: [MediaItem] {
        let ids = search.used == nil ? Set<UUID>() : p.allUsedMedia
        return p.media.filter { !BuiltInAudio.isBuiltIn($0.path) && search.accepts($0,used:ids) }
    }
    private var dirty: Bool {
        guard let m = current else { return false }
        return log != (m.log ?? MediaLog()) || name != m.name || bin != (m.bin ?? "") || favorite != m.isFavorite
    }
    var body: some View {
        let filtered = media
        VStack(alignment:.leading,spacing:10) {
            HStack {
                TextField("名前・シーン・キーワード",text:$search.query).textFieldStyle(.roundedBorder)
                Button("条件…") { advanced = true }.buttonStyle(QuietButton())
                    .popover(isPresented:$advanced) { SmartBins(query:$search).environment(editor) }
                Menu {
                    Button("すべて") { search = MediaQuery() }
                    ForEach(p.smartBins ?? []) { q in Button(q.name) { search = q } }
                } label: { Label(search.name.isEmpty ? "スマート分類" : search.name,systemImage:"folder.badge.gearshape").lineLimit(1) }.frame(maxWidth:165)
                Text("\(filtered.count) 件").monospacedDigit().foregroundStyle(Ink.dim)
                files(filtered).disabled(job.working || dirty)
            }
            HStack(alignment:.top,spacing:14) {
                VStack(spacing:6) {
                    ScrollView {
                        LazyVStack(spacing:3) {
                            ForEach(filtered) { m in cell(m) }
                        }
                    }
                    Button("表示中の素材を一括変更…") { batch = true }.buttonStyle(QuietButton())
                        .disabled(filtered.isEmpty || dirty || job.working)
                        .popover(isPresented:$batch) { bulk(filtered) }
                }.frame(width:226)
                Divider()
                if let m = current {
                    VStack(alignment:.leading,spacing:10) {
                        Picker("記録",selection:$tab) {
                            Text("台帳").tag(0); Text("区間").tag(1); Text("仕様・使用箇所").tag(2)
                        }.pickerStyle(.segmented).labelsHidden()
                        ScrollView {
                            VStack(alignment:.leading,spacing:9) {
                                if tab == 0 { logging(m) }
                                if tab == 1 { ranges(m) }
                                if tab == 2 { technical(m) }
                            }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,6)
                        }
                        HStack {
                            Text(dirty ? "未保存の変更" : m.url.lastPathComponent).foregroundStyle(dirty ? Ink.mark : Ink.dim).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if dirty { Button("戻す") { select(m) }.buttonStyle(QuietButton()) }
                            Button("台帳に反映") { save(m) }.buttonStyle(MarkButton()).disabled(!dirty || job.working)
                        }
                    }.disabled(job.working)
                } else { ToolHint("左で素材を選びます。表示中の一覧は CSV または ALE に書き出せます。") }
            }
            ToolStatus(job)
        }.onAppear {
            if let m = (editor.loggingID ?? editor.single?.mediaID).flatMap({ p.media($0) }) ?? media.first { select(m) }
            editor.loggingID = nil
        }.onChange(of:dirty,initial:true) { draft.label = "素材台帳"; draft.dirty = dirty }
    }
    private func cell(_ m: MediaItem) -> some View {
        Button { draft.proceed { select(m) } } label: {
            HStack(spacing:8) {
                MediaThumb(item:m).frame(width:50,height:40).clipShape(RoundedRectangle(cornerRadius:4))
                VStack(alignment:.leading,spacing:3) {
                    Text(m.name).lineLimit(1).truncationMode(.middle)
                    HStack(spacing:5) {
                        if let x = m.log {
                            if x.color != .none { Circle().fill(x.color.swatch).frame(width:8,height:8) }
                            if x.rating > 0 { Text("★\(x.rating)").foregroundStyle(Ink.mark) }
                            if x.status != .unrated { Text(x.status.title).foregroundStyle(x.status == .reject ? Ink.warn : Ink.dim) }
                        }
                        Text(m.kind == .photo ? "写真" : Timecode.short(seconds:m.duration)).monospacedDigit()
                    }.foregroundStyle(Ink.dim).font(.system(size:11))
                }
                Spacer(minLength:2)
                if m.isFavorite { Image(systemName:"heart.fill").foregroundStyle(Ink.mark) }
            }.padding(6).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                .background(selected == m.id ? Ink.mark.opacity(0.15) : Ink.panel,in:RoundedRectangle(cornerRadius:5))
        }.buttonStyle(.plain)
    }
    @ViewBuilder private func logging(_ m: MediaItem) -> some View {
        HStack { TextField("表示名",text:$name); Toggle("お気に入り",isOn:$favorite) }
        HStack {
            HStack(spacing:3) {
                ForEach(1...5,id:\.self) { n in
                    Button { log.rating = log.rating == n ? 0 : n } label: {
                        Image(systemName:n <= log.rating ? "star.fill" : "star").foregroundStyle(n <= log.rating ? Ink.mark : Ink.dim)
                    }.buttonStyle(.plain).accessibilityLabel("\(n) つ星")
                }
            }
            Picker("採否",selection:$log.status) { ForEach(TakeRating.allCases) { Text($0.title).tag($0) } }.labelsHidden()
            Picker("色",selection:$log.color) { ForEach(LogLabel.allCases) { Text($0.title).tag($0) } }.labelsHidden()
        }
        line("分類",$bin,"リール",$log.reel)
        line("カメラ",$log.camera,"レンズ",$log.lens)
        line("シーン",$log.scene,"ショット",$log.shot)
        HStack { title("テイク"); TextField("テイク番号",text:$log.take) }
        HStack { title("タグ"); TextField("カンマ区切りで入力",text:$log.keywords) }
        DisclosureGroup("追加の列　\(log.columns.count)") {
            ForEach(log.columns.keys.sorted(),id:\.self) { key in
                HStack {
                    Text(key).frame(width:98,alignment:.leading).lineLimit(1).help(key)
                    TextField(key,text:Binding(get:{ log.columns[key] ?? "" },set:{ log.columns[key] = $0 }))
                    Button { log.columns[key] = nil } label:{ Image(systemName:"minus.circle") }.buttonStyle(.plain)
                }
            }
            HStack {
                TextField("例　撮影場所",text:$field)
                Menu("既存の列") {
                    ForEach(Set(p.media.flatMap { Array(($0.log?.columns ?? [:]).keys) }).sorted(),id:\.self) { name in
                        Button(name) { field = name }
                    }
                }.fixedSize()
                Button("追加") { log.columns[field] = "";field = "" }
                    .disabled(!MediaLog.validColumn(field) || log.columns[field] != nil || log.columns.count>=64)
            }
            ToolHint("列名=値 で検索できます。台帳 CSV の Koma. で始まる列を使ってまとめて更新できます。")
        }
        Text("メモ").foregroundStyle(Ink.dim)
        TextEditor(text:$log.note).font(.body).scrollContentBackground(.hidden).padding(6).frame(minHeight:72)
            .background(Ink.panel,in:RoundedRectangle(cornerRadius:5))
    }
    private func title(_ label: String) -> some View { Text(label).frame(width:54,alignment:.leading).foregroundStyle(Ink.dim) }
    private func line(_ a:String,_ one:Binding<String>,_ b:String,_ two:Binding<String>) -> some View {
        HStack { title(a); TextField(a,text:one); title(b); TextField(b,text:two) }
    }
    @ViewBuilder private func ranges(_ m: MediaItem) -> some View {
        if m.kind == .photo { ToolHint("動画と音声には複数の区間を記録できます。") }
        else {
            HStack {
                MediaThumb(item:m,time:start).frame(width:108,height:64)
                VStack(alignment:.leading) {
                    time("開始",$start,m.duration); time("終了",$end,m.duration)
                }
            }
            HStack {
                TextField("例　カット 3・2 回目",text:$label)
                Button("下見の範囲") { start = m.useRange.lowerBound; end = m.useRange.upperBound }.buttonStyle(QuietButton())
            }
            HStack {
                TextField("区間のメモ",text:$rangeNote)
                Button("区間を残す") {
                    log.ranges.append(.init(label,start:start,end:end,note:rangeNote))
                    log.ranges.sort { $0.start < $1.start }; label = ""; rangeNote = ""
                }.buttonStyle(QuietButton()).disabled(label.isEmpty || start < 0 || start >= end || end > m.duration)
            }
            ToolHint("秒で指定します。台帳に反映したあと、同じファイルからサブクリップを作れます。")
            ForEach(log.ranges) { r in
                HStack {
                    VStack(alignment:.leading) {
                        Text(r.name).fontWeight(.medium)
                        Text(String(format:"%.3f  –  %.3f   %@",r.start,r.end,r.note)).font(.caption).foregroundStyle(Ink.dim)
                    }
                    Spacer()
                    Button("サブクリップ") {
                        job.perform {
                            var copy = try m.subclip(r)
                            copy.bin = "サブクリップ"
                            editor.edit("区間を素材に登録") { $0.media.append(copy) }
                            return "「\(copy.name)」を素材棚に追加しました。"
                        }
                    }.buttonStyle(QuietButton()).disabled(dirty)
                    Button { log.ranges.removeAll { $0.id == r.id } } label: { Image(systemName:"minus.circle") }.buttonStyle(.plain).help("区間を外す")
                }.padding(8).background(Ink.panel,in:RoundedRectangle(cornerRadius:5))
            }
        }
    }
    private func time(_ name:String,_ v:Binding<Double>,_ duration:Double) -> some View {
        HStack {
            Text(name)
            Slider(value:v,in:0...max(duration,0.001))
            TextField(name,value:v,format:.number.precision(.fractionLength(3))).frame(width:80)
        }
    }
    @ViewBuilder private func technical(_ m: MediaItem) -> some View {
        ToolHint(m.path)
        HStack(alignment:.top) {
            MediaThumb(item:m).frame(width:126,height:78)
            VStack(alignment:.leading) {
                if m.isMissing { Text("見つかりません").foregroundStyle(Ink.warn) }
                if let info { ForEach(Array(info.rows.enumerated()),id:\.offset) { Text($0.element).textSelection(.enabled) } }
                else { ProgressView().controlSize(.small) }
            }.font(.system(size:12))
        }.task(id:m.id) {
            info = nil
            let result = await SourceInfo.read(m,fps:p.fps)
            if !Task.isCancelled { info = result }
        }
        if let sum = m.fingerprint?.sha256 { ToolHint("SHA-256  " + sum) }
        Divider()
        Text("この素材を使うシーケンス").fontWeight(.medium)
        let uses = usage(m)
        if uses.isEmpty { ToolHint("使われていません。") }
        else { ForEach(Array(uses.enumerated()),id:\.offset) { Text($0.element).font(.caption).textSelection(.enabled) } }
    }
    private func usage(_ m: MediaItem) -> [String] {
        var uses: [String] = []
        for seq in p.sequences { for t in seq.tracks { for c in t.clips {
            let active = c.mediaID == m.id
            if active || c.takes?.contains(where:{ $0.media == m.id }) == true {
                uses.append("\(seq.name)  /  \(t.name)  /  \(Timecode.smpte(c.start,fps:p.fps))" + (active ? "" : "　候補テイク"))
            }
        } } }
        return uses
    }
    private func select(_ m: MediaItem) {
        selected = m.id;field = ""
        name = m.name; log = m.log ?? MediaLog(); bin = m.bin ?? ""; favorite = m.isFavorite
        start = m.useRange.lowerBound; end = m.useRange.upperBound; label = ""; rangeNote = ""
        draft.dirty = false
    }
    private func save(_ m: MediaItem) {
        job.perform {
            try editor.apply("素材台帳の更新") { project in
                guard let i = project.media.firstIndex(where:{ $0.id == m.id }), !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                    throw StudioError("表示名を入力してください。")
                }
                project.media[i].name = name; project.media[i].bin = bin.isEmpty ? nil : bin
                project.media[i].log = log; project.media[i].isFavorite = favorite
                guard project.media[i].validLog else { throw StudioError("区間または入力の長さを確認してください。") }
            }
            if let item = p.media(m.id) { select(item) }
            return "台帳を更新しました。"
        }
    }
    private func bulk(_ media: [MediaItem]) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Text("表示中の \(media.count) 件に反映").font(.headline)
            TextField("追加するキーワード",text:$tag)
            Picker("評価",selection:$rating) {
                Text("変更しない").tag(0)
                ForEach(1...5,id:\.self) { Text("★ \($0)").tag($0) }
            }
            ToolHint("既存のタグに追記します。指定した評価は全件に適用します。")
            HStack {
                Button("やめる") { batch = false }.buttonStyle(QuietButton())
                Spacer()
                Button("まとめて反映") {
                    let ids = Set(media.map(\.id))
                    var next = MediaLog(); next.keywords = tag
                    batch = false
                    job.perform {
                        try editor.apply("台帳の一括編集") { p in
                            for i in p.media.indices where ids.contains(p.media[i].id) {
                                var x = p.media[i].log ?? MediaLog()
                                var words = x.tags
                                for word in next.tags where !words.contains(word) { words.append(word) }
                                if !next.tags.isEmpty { x.keywords = words.joined(separator:"、") }
                                if rating != 0 { x.rating = rating }
                                p.media[i].log = x
                                guard p.media[i].validLog else { throw StudioError("タグが長すぎます。") }
                            }
                        }
                        if let current { select(current) }
                        tag = ""; rating = 0
                        return "\(media.count) 件を更新しました。"
                    }
                }.buttonStyle(MarkButton()).disabled(tag.isEmpty && rating == 0)
            }
        }.padding(16).frame(width:310).background(Ink.panel).foregroundStyle(Ink.text)
    }
    private func files(_ list: [MediaItem]) -> some View {
        Menu("入出力") {
            Button("表示中の台帳を CSV に…") {
                job.perform { try ToolFile.save(MediaTable.csv(list),p.name+" 台帳","csv") ?? "" }
            }.disabled(list.isEmpty)
            Button("CSV から更新…") { update(false) }
            Divider()
            Button("動画・音声を ALE に…") {
                guard let target = ToolFile.destination(p.name+" 撮影ログ","ale") else { return }
                job.run("開始タイムコードを確認中") { progress in
                    let rows = try await SourceInfo.logRows(list,fps:p.fps,progress:progress)
                    let data = try AvidLog.data(rows,fps:p.fps)
                    try Task.checkCancellation()
                    try ExchangeFiles.write(data,to:target,extension:"ale",replace:true)
                    return "\(rows.count) 件を書き出しました。タイムコードは作品のコマ数で数え、TC のない素材は 0 から始めます。"
                }
            }.disabled(!list.contains(where:{ $0.kind != .photo }))
            Button("ALE から更新…") { update(true) }
        }.frame(width:100)
    }
    private func update(_ ale: Bool) {
        guard let f = ToolFile.choose([ale ? "ale" : "csv"],message:"既存の素材台帳を更新します。取り消しは ⌘Z です。") else { return }
        job.run("一致する素材を確認中") { progress in
            guard (try f.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max) <= 64*1024*1024 else { throw StudioError("64 MB 以内にしてください。") }
            let data = try Data(contentsOf:f,options:.mappedIfSafe)
            let list = p.media.filter { !BuiltInAudio.isBuiltIn($0.path) }
            let rows = ale ? try await SourceInfo.logRows(list,fps:p.fps,progress:progress) : []
            try Task.checkCancellation()
            var count = 0
            try editor.apply("素材台帳の読み込み") { project in
                count = ale ? try AvidLog.merge(data,rows:rows,into:&project) : try MediaTable.apply(data,to:&project)
            }
            if let current { select(current) }
            return "\(count) 件を読み込みました。"
        }
    }
}
