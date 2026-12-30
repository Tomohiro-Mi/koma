import AppKit
import KomaCore
import KomaRender
import SwiftUI

struct AudioArchiveTool:View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var mode = AudioArchive.Mode.clips
    @State private var handles = 2.0
    @State private var job = ToolTask()
    @State private var tc = ""
    @State private var trimmed = true
    @State private var imported:AudioArchive.Imported?
    @State private var destination:URL?
    private var p:Project { editor.project }
    private var range:Range<Int>? { trimmed ? editor.cutRange : nil }
    private var help:String {
        switch mode {
        case .source: "等速カットの元の音声を前後に余裕を持たせて渡します。入力トラックを使用し、音量や音質の処理を外します。"
        case .clips: "カット単位で音量、配線、速度、音質を反映します。カットの外側に延びた残響やつなぎは切れます。"
        case .stems: "声、BGM、効果音、撮影時の音を役割ごとにまとめます。つなぎや残響も含め、ミックスを保つ場合に使います。"
        }
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if let issue = AudioArchive.unavailable { ToolHint(issue,warning:true) }
                ToolBlock("音響編集へ渡す  ·  AAF") {
                    Picker("渡し方",selection:$mode) {
                        ForEach(AudioArchive.Mode.allCases,id:\.self) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented)
                    ToolHint(help)
                    if mode == .source { StudioSlider("前後の秒数", $handles,0...10,step:0.25) }
                    HStack {
                        Text("開始 TC")
                        TextField("00:00:00:00",text:$tc).frame(width:115).monospacedDigit()
                        if editor.cutRange != nil { Toggle("I / O のみ",isOn:$trimmed).onChange(of:trimmed) { _,_ in setTC() } }
                        Spacer()
                        Button("AAF を保存…") { save() }.buttonStyle(MarkButton())
                    }
                    ToolHint("48 kHz・24 bit PCM。左右を独立したモノラルとして内蔵します。マーカーとタイムコードも記録します。23.976 や 29.97 の作品はその速度のまま渡します。")
                }.disabled(job.working || p.renderTimeline.soundingRoles.isEmpty || AudioArchive.unavailable != nil)
                ToolBlock("AAF を別の作品で開く") {
                    HStack {
                        Button("ファイルを選ぶ…") { load() }.buttonStyle(QuietButton())
                        if let i = imported {
                            Text("\(i.project.media.count) 音声  ·  \(i.project.audioTracks.count) トラック  ·  \(i.project.fps) fps")
                            Spacer()
                            Button("開く") { open(i.project) }.buttonStyle(MarkButton())
                        }
                    }
                    ToolHint("選んだフォルダに内蔵 PCM を展開します。外部リンクをたどりません。映像や他社のプラグインは読み込みません。")
                    if let i = imported { ToolHint(i.notes.joined(separator:"\n"),warning:true) }
                }.disabled(job.working || AudioArchive.unavailable != nil)
                ToolStatus(job)
            }.padding(18)
        }.onAppear { setTC() }
    }
    private func setTC() { tc = Timecode.smpte((p.settings.timecodeOffset ?? 0)+(range?.lowerBound ?? 0),fps:p.fps) }
    private func save() {
        guard let origin = Timecode.parse(tc,fps:p.fps) else { job.failure = "開始 TC を確認してください。"; return }
        guard let url = ToolFile.destination(p.name+" 音響","aaf") else { return }
        let project = p
        job.run("音声とマーカーを内蔵しています") { progress in
            let notes = try await AudioArchive.write(project,to:url,mode:mode,handles:handles,range:range,origin:origin,replace:true,progress:progress)
            return (["「\(url.lastPathComponent)」を保存しました。"]+notes).joined(separator:"\n")
        }
    }
    private func load() {
        guard let input = ToolFile.choose(["aaf"]),let dest = editor.askForFolder(startingAt:editor.newFolder) else { return }
        let folder = dest.appendingPathComponent("AAF 音声 \(UUID().uuidString.prefix(8))",isDirectory:true)
        imported = nil
        job.run("音声と編集点を読み込んでいます") { _ in
            let result = try await AudioArchive.read(input,mediaFolder:folder,fps:p.fps)
            try Task.checkCancellation()
            destination = dest; imported = result
            return "「\(folder.lastPathComponent)」に音声を保存しました。"
        }
    }
    private func open(_ project:Project) {
        guard editor.saveNow() else { job.failure = "現在の作品の保存先を確認してください。"; return }
        dismiss()
        Task { @MainActor in
            await Task.yield()
            editor.open(project,destination:destination)
        }
    }
}

