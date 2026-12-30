import AppKit
import KomaCore
import KomaRender
import SwiftUI
import Translation

struct CaptionTool: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @Environment(ToolDraft.self) private var changes
    @State private var chosen:UUID?
    private var pending:Bool {
        guard let id = active,let c = p.clip(id) else { return false }
        return changed(c)
    }
    @State private var active:UUID?
    @State private var page = 0
    @State private var language = "ja"
    @State private var target = "en"
    @State private var style = ""
    @State private var shift = 0
    @State private var name = ""
    @State private var from = ""
    @State private var to = ""
    @State private var text = ""
    @State private var query = ""
    @State private var split = 1
    @State private var failure = ""
    @State private var notice = ""
    @State private var format = CaptionFormat.srt
    @State private var job:Task<Void,Never>?
    private var p:Project { editor.project }
    private var tracks:[Track] { p.captionTracks }
    private var track:Track? { tracks.first { $0.id == chosen } ?? tracks.first }
    private var clips:[Clip] { track.map { p.captionClips($0.id) } ?? [] }
    private var langs:[String:String] { ["ja":"日本語","en":"英語","zh-Hans":"中国語（簡体）","zh-Hant":"中国語（繁体）","ko":"韓国語","es":"スペイン語","fr":"フランス語","de":"ドイツ語","it":"イタリア語","pt":"ポルトガル語","th":"タイ語","vi":"ベトナム語","id":"インドネシア語","ar":"アラビア語","ru":"ロシア語","und":"未指定"] }
    private var isEditing:Bool { job != nil }
    var body: some View {
        HStack {
            Picker("トラック",selection:Binding(get:{ track?.id },set:{ id in changes.proceed { select(id) } })) {
                if tracks.isEmpty { Text("字幕なし").tag(UUID?.none) }
                ForEach(tracks) { t in Text(t.name + (t.isHidden ? "（非表示）" : "")).tag(Optional(t.id)) }
            }
            Button("読み込む…") { changes.proceed { run { try load() } } }.buttonStyle(QuietButton())
            Menu("SubCap") {
                Button("Avid DS を読み込む…") { changes.proceed { run { try load(avid:true) } } }
                Button("Avid DS を保存…") { run { try save(avid:true) } }.disabled(tracks.isEmpty || pending)
            }.fixedSize()
            Spacer()
            Picker("形式",selection:$format) { ForEach(CaptionFormat.allCases) { f in Text(f.label).tag(f) } }.labelsHidden().frame(width:142)
            Button("保存…") { run { try save() } }.buttonStyle(MarkButton()).disabled(tracks.isEmpty || pending).help("編集中の字幕は変更を適用してから保存します")
        }.disabled(isEditing)
        if let track {
            Picker("表示",selection:$page) {
                Text("字幕と話者を直す").tag(0); Text("表示・一括調整").tag(1); Text("別の言語にする").tag(2)
            }.pickerStyle(.segmented).labelsHidden().disabled(isEditing || pending)
            if page == 0 { list(track) }
            else if page == 1 { adjustment(track) }
            else { translate(track) }
        } else {
            ToolHint("SRT、WebVTT、TTML、iTT を読み込むか、動画の「話し声を字幕にする」を使ってください。")
            Spacer()
        }
        ToolHint(failure,warning:true)
        ToolHint(notice)
        .onAppear { if chosen == nil { select(tracks.first(where: { !$0.isHidden })?.id ?? tracks.first?.id) } }
        .onChange(of:pending,initial:true) {
            changes.label = "字幕";changes.dirty = pending
        }
        .onDisappear { job?.cancel() }
    }

    private func list(_ track:Track) -> some View {
        HStack(alignment:.top,spacing:14) {
            VStack(alignment:.leading) {
                TextField("発言・話者を検索",text:$query)
                ScrollView {
                    LazyVStack(spacing:4) {
                        ForEach(clips.filter { query.isEmpty || ($0.name + " " + ($0.speaker ?? "")).localizedCaseInsensitiveContains(query) }) { c in
                            Button { if c.id != active { changes.proceed { choose(c) } } } label: {
                                VStack(alignment:.leading,spacing:4) {
                                    HStack {
                                        Text(Timecode.smpte(c.start,fps:p.fps)).monospacedDigit()
                                        Text(c.speaker ?? "").lineLimit(1); Spacer()
                                        if Double(c.name.count)/p.seconds(c.duration) > (language == "ja" ? 8 : 20) { Image(systemName:"hare").help("読む時間が短い可能性があります") }
                                    }.font(.caption).foregroundStyle(c.id == active ? Ink.mark : Ink.dim)
                                    Text(c.title?.texts.first ?? "").lineLimit(2).multilineTextAlignment(.leading)
                                }.padding(8).frame(maxWidth:.infinity,alignment:.leading).background(c.id == active ? Ink.raised : Ink.panel,in:RoundedRectangle(cornerRadius:6))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.frame(width:272)
            if let c = clips.first(where: { $0.id == active }) {
                ScrollView {
                    ToolBlock("発言を調整") {
                        TextField("話者（任意）",text:$name)
                        HStack {
                            TextField("開始",text:$from); Text("〜"); TextField("終了",text:$to)
                        }.monospacedDigit()
                        TextEditor(text:$text).font(.system(size:14)).frame(minHeight:78,maxHeight:100)
                        HStack {
                            Button("この位置を開く") { changes.proceed { editor.selection = [c.id]; editor.playback.seek(c.start); dismiss() } }.buttonStyle(QuietButton())
                            Spacer()
                            Button("変更を適用") { run { try saveEdit(c) } }.buttonStyle(MarkButton()).disabled(track.isLocked)
                        }
                    }
                    ToolBlock("分割と結合") {
                        Stepper("\(split) 文字目の後で分割", value:$split, in:1...max(1,text.count-1))
                        ToolHint(String(text.prefix(split)) + "  ｜  " + String(text.dropFirst(split)))
                        HStack {
                            Button("分ける") { run { try cut(c) } }.disabled(text.count < 2 || c.duration < 2)
                            Button("次の発言と結合") { run { try join(c) } }
                        }.buttonStyle(QuietButton()).disabled(track.isLocked || changed(c))
                        if changed(c) { ToolHint("分割・結合の前に変更を適用してください。") }
                    }
                }
            } else { ToolHint("左側から発言を選んでください。") }
        }
    }
    private func adjustment(_ track:Track) -> some View {
        VStack(alignment:.leading,spacing:12) {
            ToolBlock("動画に表示する字幕") {
                HStack {
                    Button("この字幕だけ表示") { run { try editor.apply("字幕を切り替え") { try $0.showCaptions(only:track.id) } } }
                    Button("字幕をすべて隠す") { run { try editor.apply("字幕を隠す") { try $0.showCaptions(only:nil) } } }
                }.buttonStyle(QuietButton())
                ToolHint("表示中の字幕を映像に焼き込みます。別ファイルだけが必要なら、非表示にして上の「保存…」を使います。")
            }
            ToolBlock("トラック全体に適用") {
                languageMenu("言語",$language)
                Picker("見た目",selection:$style) {
                    Text("変更しない").tag(""); Text("標準").tag("caption"); Text("帯つき").tag("captionPlate")
                    Text("カラオケ").tag("karaoke"); Text("短編用の太字").tag("shortsBold"); Text("小さなテロップ").tag("telopWhisper")
                }
                HStack {
                    Text("時刻をずらす"); TextField("0",value:$shift,format:.number).frame(width:84); Text("フレーム")
                    Spacer()
                    Button("\(clips.count) 件に適用") { run {
                        try editor.apply("字幕を一括調整") { try $0.styleCaptions(on:track.id,preset:style,language:language,shift:shift) }
                        shift = 0; style = ""; select(track.id); notice = "字幕を更新しました。"
                    } }.buttonStyle(MarkButton()).disabled(track.isLocked)
                }
            }
            Spacer()
        }
    }
    private func translate(_ track:Track) -> some View {
        VStack(alignment:.leading) {
            ToolBlock("タイミングを保って新しい字幕を作る") {
                languageMenu("元の言語",$language); languageMenu("新しい言語",$target)
                HStack {
                    Button("言語別に複製") { run { try duplicate(track,clips.compactMap { $0.title?.texts.first }) } }.buttonStyle(QuietButton())
                    Button("この Mac で翻訳") { translateLocal(track) }.buttonStyle(MarkButton()).disabled(language == target || language == "und" || target == "und")
                }
                ToolHint("macOS にインストール済みの翻訳言語のみ使用します。翻訳後は固有名詞、改行と表示時間を確認してください。話者・時刻・元の字幕は残ります。")
            }.disabled(isEditing)
            if isEditing { HStack { ProgressView().controlSize(.small); Text("翻訳しています…"); Button("中止") { job?.cancel() } } }
            Spacer()
        }
    }
    private func languageMenu(_ label:String,_ v:Binding<String>) -> some View {
        Picker(label,selection:v) {
            ForEach(langs.keys.sorted(),id:\.self) { key in Text(langs[key] ?? key).tag(key) }
        }
    }
    private func select(_ id:UUID?) {
        chosen = id;active = nil
        let lang = track?.captionLanguage ?? "und"
        language = langs[lang] != nil && lang != "und" ? lang : "ja"
        target = language == "ja" ? "en" : "ja"
        if let c = clips.first(where: { $0.range.contains(editor.playhead) }) ?? clips.first { choose(c) }
    }
    private func choose(_ c:Clip) {
        active = c.id; name = c.speaker ?? ""; text = c.title?.texts.first ?? c.name
        split = max(1,text.count/2); from = Timecode.smpte(c.start,fps:p.fps); to = Timecode.smpte(c.end,fps:p.fps)
    }
    private func changed(_ c:Clip) -> Bool {
        name != (c.speaker ?? "") || text != (c.title?.texts.first ?? c.name) || from != Timecode.smpte(c.start,fps:p.fps) || to != Timecode.smpte(c.end,fps:p.fps)
    }
    private func run(_ action:() throws -> Void) {
        failure = ""; notice = ""
        do { try action() } catch { failure = error.localizedDescription }
    }
    private func load(avid:Bool = false) throws {
        guard let url = ToolFile.choose(avid ? ["txt"]:CaptionFormat.allCases.map(\.rawValue)) else { return }
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        let cues:[SubtitleCue]
        if avid { cues = try SubCap.read(data,fps:p.fps,origin:p.settings.timecodeOffset ?? 0) }
        else if let f = CaptionFormat(rawValue:url.pathExtension.lowercased()) { cues = try f.read(data) }
        else { throw StudioError("字幕のファイル形式を確認してください。") }
        let hidden = p.captionTracks.contains { !$0.isHidden }
        let ids = Set(p.tracks.map(\.id))
        editor.edit("字幕を追加") { next in
            next.addSubtitles(cues,preset:"caption")
            if hidden { for i in next.tracks.indices where !ids.contains(next.tracks[i].id) { next.tracks[i].isHidden = true } }
        }
        select(p.captionTracks.first(where:{ !ids.contains($0.id) })?.id)
        notice = "\(cues.count) 件の字幕を追加しました。" + (hidden ? "「表示・一括調整」で切り替えられます。" : "")
    }
    private func save(avid:Bool = false) throws {
        guard let t = track else { return }
        if avid {
            let data = try SubCap.write(p.captions(on:t.id,includeHidden:true),fps:p.fps,origin:p.settings.timecodeOffset ?? 0)
            notice = try ToolFile.save(data,p.name+" SubCap","txt") ?? ""
            return
        }
        let data = try format.write(p.captions(on:t.id,includeHidden:true),language:t.captionLanguage ?? "und",fps:p.fps)
        notice = try ToolFile.save(data,p.name + " " + (t.captionLanguage ?? ""),format.rawValue) ?? ""
    }
    private func saveEdit(_ c:Clip) throws {
        guard let a = Timecode.parse(from,fps:p.fps),let b = Timecode.parse(to,fps:p.fps) else { throw StudioError("時刻は 00:00:00:00 またはフレーム番号で指定します。") }
        try editor.apply("発言を調整") { try $0.editCaption(id:c.id,text:text,speaker:name,start:a,end:b) }
        if let c = p.clip(c.id) { choose(c) }
    }
    private func cut(_ c:Clip) throws {
        let offset = max(1,min(c.duration-1,Int((Double(c.duration)*Double(split)/Double(max(1,text.count))).rounded())))
        try editor.apply("字幕を分割") { try $0.splitCaption(c.id,frame:c.start+offset,character:split) }
        if let c = p.clip(c.id) { choose(c) }
    }
    private func join(_ c:Clip) throws {
        try editor.apply("字幕を結合") { try $0.joinCaption(c.id) }
        if let c = p.clip(c.id) { choose(c) }
    }
    private func duplicate(_ track:Track,_ values:[String]) throws {
        var id:UUID?
        try editor.apply("別の言語の字幕を作成") { id = try $0.duplicateCaptions(on:track.id,language:target,translations:values) }
        select(id); notice = "新しい字幕を作りました。"; page = 0
    }
    private func translateLocal(_ t:Track) {
        failure = ""; notice = ""
        let source = Locale.Language(identifier:language), dest = Locale.Language(identifier:target)
        let requests = clips.map { TranslationSession.Request(sourceText:$0.title?.texts.first ?? $0.name) }
        job = Task {
            defer { job = nil }
            do {
                guard await LanguageAvailability().status(from:source,to:dest) == .installed else {
                    throw StudioError("この言語の組が利用できません。システム設定の「言語と地域」で翻訳言語を追加してからお試しください。")
                }
                try Task.checkCancellation()
                let session = TranslationSession(installedSource:source,target:dest)
                var translations = [String]()
                for i in stride(from:0,to:requests.count,by:64) {
                    try Task.checkCancellation()
                    let batch = Array(requests[i..<min(i+64,requests.count)])
                    let result = try await session.translations(from:batch)
                    translations += result.map(\.targetText)
                }
                try Task.checkCancellation()
                try duplicate(t,translations)
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
    }
}
