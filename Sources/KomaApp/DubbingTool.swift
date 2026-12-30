import AVFoundation
import KomaCore
import KomaRender
import SwiftUI

struct DubbingTool: View {
    @Environment(Editor.self) private var editor
    @State private var voices:[SpokenTrack.Voice] = []
    @State private var voice = ""
    @State private var overrides:[String:String] = [:]
    @State private var language = "ja-JP"
    @State private var chosen:UUID?
    @State private var fit = true
    @State private var speed = 1.0
    @State private var active:UUID?
    @State private var text = ""
    @State private var type = false
    @State private var player = AVSpeechSynthesizer()
    @State private var job = ToolTask()

    private var tracks:[Track] { editor.project.captionTracks }
    private var track:Track? { tracks.first(where:{ $0.id == chosen }) ?? tracks.first }
    private var rows:[Dialogue] {
        if type {
            let t = text.trimmingCharacters(in:.whitespacesAndNewlines)
            return t.isEmpty ? [] : [Dialogue(text:t,range:editor.playhead..<(editor.playhead+1))]
        }
        return track.map { editor.project.dialogue(on:$0.id) } ?? []
    }
    private var names:[String] { Set(rows.map(\.speaker).filter { !$0.isEmpty }).sorted() }
    private var languages:[String] { Set(voices.map(\.locale)).sorted() }
    var body: some View {
        HStack(alignment:.top,spacing:14) {
            VStack(alignment:.leading,spacing:12) {
                Picker("原稿",selection:$type) {
                    Text("字幕に合わせる").tag(false)
                    Text("原稿を入力").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                if type {
                    TextEditor(text:$text).font(.system(size:15)).padding(9).background(Ink.panel,in:RoundedRectangle(cornerRadius:7))
                    Text("配置位置　" + Timecode.smpte(editor.playhead,fps:editor.project.fps)).monospacedDigit()
                } else {
                    Picker("字幕",selection:Binding(get:{track?.id},set:{ chosen = $0; overrides = [:]; chooseLanguage() })) {
                        ForEach(tracks) { t in Text(t.name + "　" + (t.captionLanguage ?? "")).tag(Optional(t.id)) }
                    }.disabled(tracks.isEmpty)
                    ScrollView {
                        LazyVStack(spacing:4) {
                            ForEach(rows) { row in
                                Button { active = row.id; listen(row) } label:{
                                    HStack(alignment:.top) {
                                        Image(systemName:"speaker.wave.2.fill")
                                        VStack(alignment:.leading,spacing:4) {
                                            Text(Timecode.smpte(row.range.lowerBound,fps:editor.project.fps)+"　"+row.speaker).font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
                                            Text(row.text).lineLimit(3).multilineTextAlignment(.leading)
                                        }
                                        Spacer(minLength:1)
                                    }.padding(8).background(active == row.id ? Ink.raised : Ink.panel,in:RoundedRectangle(cornerRadius:5))
                                }.buttonStyle(.plain)
                            }
                        }
                    }.overlay { if rows.isEmpty { ToolHint("「字幕と言語」で原文や翻訳字幕を作るか、「原稿を入力」で直接書くこともできます。") } }
                }
                HStack {
                    Button("試聴") { if let row = rows.first { listen(row) } }.buttonStyle(QuietButton()).disabled(rows.isEmpty || voice.isEmpty)
                    Button("停止") { player.stopSpeaking(at:.immediate); active = nil }.buttonStyle(QuietButton())
                    Spacer()
                    if !type { Text("\(rows.count) 行").monospacedDigit() }
                }
            }
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ToolBlock("読み上げに使う声") {
                        Picker("言語",selection:$language) {
                            ForEach(languages,id:\.self) { loc in
                                Text(Locale(identifier:"ja-JP").localizedString(forIdentifier:loc) ?? loc).tag(loc)
                            }
                        }.onChange(of:language) { if let v = voices.first(where:{ $0.locale == language }) { voice = SpokenTrack.defaultVoice(for:language) ?? v.id }; overrides = [:] }
                        voiceMenu("基本",choice:$voice,allowDefault:false)
                        HStack {
                            Text("速さ")
                            Slider(value:$speed,in:0.6...1.6,step:0.05)
                            Text(String(format:"%.2f×",speed)).monospacedDigit()
                        }
                        if !type { Toggle("長い音声を字幕の尺に収める",isOn:$fit) }
                        ToolHint("声は Mac のシステム音声です。試聴では、字幕の尺に合わせる前の読み方を確認できます。")
                    }
                    if !names.isEmpty {
                        ToolBlock("話者ごとの指定") {
                            ForEach(names,id:\.self) { name in
                                voiceMenu(name,choice:Binding(get:{overrides[name] ?? ""},set:{overrides[name] = $0.isEmpty ? nil : $0}),allowDefault:true)
                            }
                        }
                    }
                    ToolHint("1 行ずつ WAV を録音フォルダーに保存し、独立した音声トラックに置きます。元の音はそのまま残ります。")
                }
            }.frame(width:302)
        }.disabled(job.working).onAppear {
            voices = SpokenTrack.voices; chosen = tracks.first?.id
            type = tracks.isEmpty; chooseLanguage()
        }.onDisappear { player.stopSpeaking(at:.immediate) }
        HStack {
            ToolStatus(job)
            Spacer()
            Button(type ? "再生位置に追加" : "吹き替えトラックを作る") { make() }.buttonStyle(MarkButton()).disabled(voice.isEmpty || job.working || rows.isEmpty)
        }
    }
    private func voiceMenu(_ label:String,choice:Binding<String>,allowDefault:Bool) -> some View {
        Picker(label,selection:choice) {
            if allowDefault { Text("基本の声").tag("") }
            ForEach(voices.filter { $0.locale == language }) { v in Text(v.name).tag(v.id) }
        }
    }
    private func chooseLanguage() {
        let locale = track?.captionLanguage ?? "ja"
        let wanted = String(locale.prefix(2)).lowercased()
        language = languages.first(where: { $0 == locale }) ?? languages.first(where:{ $0.lowercased().hasPrefix(wanted) }) ?? (languages.contains("ja-JP") ? "ja-JP" : languages.first ?? "")
        voice = SpokenTrack.defaultVoice(for:language) ?? voices.first(where:{ $0.locale == language })?.id ?? ""
        if voices.isEmpty { job.failure = "システム設定で、使いたい言語の音声を追加してください。" }
    }
    private func listen(_ row:Dialogue) {
        player.stopSpeaking(at:.immediate)
        let utterance = AVSpeechUtterance(string:row.text)
        utterance.voice = AVSpeechSynthesisVoice(identifier:overrides[row.speaker] ?? voice)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate*Float(speed)
        player.speak(utterance)
    }
    private func make() {
        player.stopSpeaking(at:.immediate)
        let lines = rows
        job.run("音声を作成中") { progress in
            let takes = try await SpokenTrack.render(lines,voice:voice,overrides:overrides,speed:speed,to:Narrator.folder(),progress:progress)
            try Task.checkCancellation()
            var over = 0
            editor.edit("吹き替えを追加") { over = SpokenTrack.place(takes,in:&$0,fit:fit && !type) }
            return "\(takes.count) 本を追加しました。" + (type || over == 0 ? "" : "字幕より長い音声が \(over) 本あります。重なる部分を確認してください。")
        }
    }
}
