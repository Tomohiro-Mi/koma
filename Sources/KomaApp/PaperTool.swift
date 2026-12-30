import SwiftUI
import KomaCore
import KomaRender

struct PaperTool: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var job = ToolTask()
    @State private var source: UUID?
    @State private var rows:[Dialogue] = []
    @State private var picked:[UUID] = []
    @State private var words = Dialogue.fillers
    @State private var gap = 0.8
    @State private var leave = 0.2
    @State private var search = ""
    @State private var locale = "ja-JP"
    @State private var individuals = 2
    @State private var order = false
    @State private var runTimes = true
    @State private var duplicate = true
    @State private var active: UUID?
    @State private var playback = Playback()
    @State private var editing:Dialogue?
    @State private var page = 0

    private var p:Project { editor.project }
    private var clip:Clip? {
        guard let c = editor.single ?? editor.visualTarget, !c.isFrozen,!c.isReversed,
              p.mediaItem(for:c)?.hasAudio == true else { return nil }
        return c
    }
    private var shown:[Dialogue] {
        rows.filter { search.isEmpty || ($0.text+" "+$0.speaker+" "+$0.kind.rawValue).localizedCaseInsensitiveContains(search) }
    }
    private var selected:[Dialogue] {
        if !order { let ids = Set(picked); return rows.filter { ids.contains($0.id) } }
        let byID = Dictionary(uniqueKeysWithValues:rows.map { ($0.id,$0) })
        return picked.compactMap { byID[$0] }
    }
    var body: some View {
        HStack(alignment:.top,spacing:14) {
            VStack(alignment:.leading,spacing:10) {
                sourceBar
                HStack {
                    TextField("発話・話者・種類を検索",text:$search)
                    Button("結果を選択") { picked = shown.map(\.id) }.buttonStyle(QuietButton())
                    Button("解除") { picked = [] }.buttonStyle(QuietButton())
                }
                dialogueList
                HStack {
                    Text("選択 \(picked.count) 件 / \(rows.count) 件").monospacedDigit()
                    Spacer()
                    let length = Dialogue.coalesced(selected.map(\.range)).reduce(0) { $0+$1.count }
                    Text(String(format:"合計 %.2f 秒",p.seconds(length))).monospacedDigit()
                }.foregroundStyle(Ink.dim)
            }.disabled(job.working)
            VStack(alignment:.leading,spacing:10) {
                ZStack {
                    Color.black
                    PlayerSurface(player:playback.player)
                    if let s = playback.status { Text(s).padding(8).background(.black.opacity(0.6),in:Capsule()) }
                    if playback.isPlaying {
                        Button("停止") { playback.pause() }.buttonStyle(QuietButton()).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing).padding(6)
                    }
                }.frame(height:128).clipShape(RoundedRectangle(cornerRadius:6))
                Picker("編集",selection:$page) {
                    Text("間・口癖").tag(0); Text("認識・話者").tag(1); Text("抜粋").tag(2)
                }.pickerStyle(.segmented).labelsHidden()
                ScrollView {
                    VStack(alignment:.leading,spacing:8) {
                        switch page {
                        case 0: trimControls
                        case 1: speechControls
                        default: quotes
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).disabled(job.working)
                }
            }.frame(width:270)
        }
        ToolStatus(job)
        .onAppear {
            source = p.captionTracks.first?.id; load()
            playback.player.isMuted = editor.playback.player.isMuted
            playback.show(p); playback.seek(editor.playhead)
            if rows.isEmpty { page = 1 }
        }
        .onDisappear { playback.dispose() }
        .sheet(item:$editing) { row in
            LineEditBox(row:row) { revised in
                if let i = rows.firstIndex(where:{ $0.id == revised.id }) { rows[i] = revised }
            }
        }
    }
    private var sourceBar:some View {
        HStack {
            Picker("字幕",selection:Binding(get:{source},set:{source = $0; load()})) {
                if source == nil { Text(rows.isEmpty ? "音声から文字起こし" : "認識結果").tag(UUID?.none) }
                ForEach(p.captionTracks) { tr in
                    Text(tr.name + "　" + (tr.captionLanguage ?? "")).tag(Optional(tr.id))
                }
            }.disabled(p.captionTracks.isEmpty)
            Button("新しい字幕に保存") {
                job.perform {
                    let language = (p.captionTracks.first { $0.id == source }?.captionLanguage) ?? locale
                    try editor.apply("発話から字幕") { try $0.insertDialogue(rows,language:language) }
                    playback.show(editor.project)
                    return "話者とテキストを新しい字幕トラックに保存しました。ほかの字幕と重なるときは「字幕と言語」で選択します。"
                }
            }.buttonStyle(QuietButton()).disabled(rows.isEmpty)
        }
    }
    private var dialogueList: some View {
        let ordered = Dictionary(uniqueKeysWithValues:picked.enumerated().map { ($1,$0+1) })
        return ScrollView {
            LazyVStack(alignment:.leading,spacing:3) {
                ForEach(shown) { r in
                    HStack(spacing:6) {
                        Button {
                            if let i = picked.firstIndex(of:r.id) { picked.remove(at:i) }
                            else { picked.append(r.id) }
                        } label: {
                            if let n = ordered[r.id] {
                                Text("\(n)").bold().foregroundStyle(Ink.onMark).frame(width:30,height:24)
                                    .background(Ink.mark,in:RoundedRectangle(cornerRadius:5))
                            } else {
                                Image(systemName:"square").foregroundStyle(Ink.dim).frame(width:30,height:24)
                            }
                        }.buttonStyle(.plain).accessibilityLabel("選択　\(r.text)")
                        Button {
                            active = r.id; playback.audition(r.range)
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                HStack {
                                    Image(systemName:"play.fill")
                                    Text(Timecode.smpte(r.range.lowerBound,fps:p.fps)).monospacedDigit()
                                    Text(r.speaker).lineLimit(1)
                                    Spacer(minLength:2)
                                    if r.kind != .speech { Text(r.kind.rawValue).foregroundStyle(Ink.mark) }
                                    Text(String(format:"%.2f 秒",p.seconds(r.range.count)))
                                }.font(.system(size:11)).foregroundStyle(Ink.dim)
                                if r.kind != .pause { Text(r.text).lineLimit(3).multilineTextAlignment(.leading) }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if r.kind != .pause {
                            IconButton(symbol:"pencil",name:"発話と話者を直す") { editing = r }
                        }
                    }.padding(7).background(active == r.id ? Ink.raised : Ink.panel,in:RoundedRectangle(cornerRadius:6))
                }
            }
        }.overlay {
            if rows.isEmpty { ToolHint("字幕のある作品を開くか、音声のあるクリップを選んで「認識・話者」から読み取ります。") }
        }
    }
    @ViewBuilder private var trimControls:some View {
        ToolBlock("削る区間の候補") {
            Stepper(String(format:"%.2f 秒以上の間",gap),value:$gap,in:0.1...12,step:0.05)
            Stepper(String(format:"%.2f 秒残す",leave),value:$leave,in:0...3,step:0.05)
            TextField("つなぎ語（カンマ区切り）",text:$words,axis:.vertical).lineLimit(2...3)
            Button("間とつなぎ語を選択") {
                classify()
                picked = rows.filter { $0.kind != .speech }.map(\.id)
            }.buttonStyle(QuietButton()).disabled(rows.isEmpty)
            ToolHint("間は字幕のない時間です。無音とは限りません。▶ で確認し、残す部分の選択を外します。")
        }
        Toggle("元を残して複製を編集",isOn:$duplicate)
        Button("選択区間を全トラックから詰める") {
            job.perform {
                let choice = selected
                var amount = 0
                try editor.apply("発話を詰める") { amount = try $0.trimDialogue(choice,duplicate:duplicate) }
                editor.selection = []; editor.playback.seek(0)
                editor.toast = String(format:"%.2f 秒詰めました",p.seconds(amount))
                dismiss(); return ""
            }
        }.buttonStyle(MarkButton()).disabled(picked.isEmpty)
    }
    @ViewBuilder private var quotes:some View {
        ToolBlock("抜粋の組み立て") {
            Toggle("選んだ順に置く",isOn:$order)
            ToolHint("発話を選び、元の映像・音声・字幕をまとめた複合クリップとして新しいシーケンスに並べます。間は除きます。")
            ForEach(Array(selected.filter { $0.kind != .pause }.prefix(12))) { row in Text(row.text).lineLimit(1) }
            Button("抜粋シーケンスを作る") {
                job.perform {
                    let items = selected
                    try editor.apply("抜粋を組み立てる") { try $0.assembleQuotes(items) }
                    editor.selection = []; editor.playback.seek(0); dismiss()
                    return ""
                }
            }.buttonStyle(MarkButton()).disabled(picked.isEmpty)
        }
    }
    @ViewBuilder private var speechControls:some View {
        ToolBlock("Mac で聞き取る") {
            Picker("言語",selection:$locale) {
                ForEach(["ja-JP","en-US","en-GB","ko-KR","zh-CN","zh-TW","fr-FR","de-DE","it-IT","es-ES","pt-BR"],id:\.self) {
                    Text(Locale(identifier:"ja-JP").localizedString(forIdentifier:$0) ?? $0).tag($0)
                }
            }
            Toggle("単語ごとの時刻を使う",isOn:$runTimes)
            Button("選んだクリップを文字起こし") { analyze() }.buttonStyle(QuietButton()).disabled(clip == nil)
            ToolHint("初回は言語データを取得することがあります。認識結果は「新しい字幕に保存」で作品に残せます。")
        }
        ToolBlock("声の特徴で仮に分ける") {
            Stepper("話者 \(individuals) 人",value:$individuals,in:2...8)
            Button("話者候補を付ける") { suggest() }.buttonStyle(QuietButton()).disabled(clip == nil || rows.isEmpty)
            ToolHint("選択クリップと重なる発話の音色や高さから推定します。重なった声や雑音に弱いため、各行の鉛筆で修正してください。")
        }
    }
    private func load() {
        rows = source.map { p.dialogue(on:$0) } ?? []
        picked = []; active = nil; classify()
    }
    private func classify() {
        rows = Dialogue.label(rows,words:words,minimum:p.frames(gap),leave:p.frames(leave))
        let valid = Set(rows.map(\.id)); picked.removeAll { !valid.contains($0) }
    }
    private func analyze() {
        guard let clip,let m = p.mediaItem(for:clip) else { return }
        job.run("音声を文字にしています") { _ in
            let result = try await Transcriber.transcribe(m,locale:Locale(identifier:locale),wordTimes:runTimes) { _ in }
            try Task.checkCancellation()
            let events = Dialogue.recognize(result,clip:clip,fps:p.fps)
            guard !events.isEmpty else { throw StudioError("この範囲に聞き取れる音声がありません。") }
            rows = events; picked = []; active = nil; source = nil; classify()
            return "\(events.count) 件を読み取りました。"
        }
    }
    private func suggest() {
        guard let clip,let m = p.mediaItem(for:clip) else { return }
        job.run("声の特徴を照合中") { progress in
            let result = try await SpeechGroups.suggest(rows,clip:clip,media:m,fps:p.fps,count:individuals,progress:progress)
            try Task.checkCancellation()
            rows = result
            return "話者の候補を付けました。誤りを直してから新しい字幕に保存してください。"
        }
    }
}

private struct LineEditBox:View {
    @Environment(\.dismiss) private var dismiss
    @State var row:Dialogue
    let apply:(Dialogue)->Void
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("話者と発話を編集").font(.headline)
            TextField("話者",text:$row.speaker)
            TextField("発話",text:$row.text,axis:.vertical).lineLimit(3...10)
            HStack {
                Button("キャンセル") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                Spacer()
                Button("行を更新") { apply(row); dismiss() }.buttonStyle(MarkButton()).disabled(row.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.frame(width:380).padding(20).background(Ink.panel)
    }
}
