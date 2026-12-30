import SwiftUI
import KomaCore
import KomaRender

struct ReplacementTool: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var job = ToolTask()
    @State private var name = ""
    @State private var signal:VideoSignal = .standard
    @State private var xq = false
    @State private var last:URL?
    var ref:Clip? { editor.single.flatMap { $0.sequenceID == nil ? nil : $0 } }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            ToolBlock("映像を固定して再生を軽くする") {
                ToolHint("選択した映像を複合クリップにまとめ、透明部分を含む ProRes 4444 に置き換えます。音声は元のシーケンスから再生され、ミキサーとトラックはそのまま使えます。")
                if let c = ref {
                    HStack {
                        Label(c.name,systemImage:"rectangle.stack")
                        Spacer()
                        Button("中を編集") { editor.intoSequence(c);dismiss() }.buttonStyle(QuietButton())
                    }
                    if let id = c.renderedVideo {
                        Text(editor.project.media(id)?.name ?? "固定映像が未接続です").lineLimit(1).foregroundStyle(Ink.mark)
                        ToolHint("中を編集しても固定映像は自動で変わりません。更新するか固定を解除して、変更を反映します。解除してもファイルは残ります。")
                        HStack {
                            Button("固定を解除") { restore(c,expand:false) }.buttonStyle(QuietButton())
                            Button("解除して元のレイヤーを展開…") { confirm = true }.buttonStyle(QuietButton())
                        }
                    }
                } else if editor.selection.isEmpty {
                    ToolHint("タイムラインでクリップを選んでから開いてください。複数レイヤーを重ねた状態でも選択できます。",warning:true)
                } else {
                    HStack {
                        Text("\(editor.selection.count) 件を選択")
                        TextField("複合クリップの名前",text:$name)
                    }
                    ToolHint("下の絵に作用する調整レイヤーや描画モードを使う場合は、背景も一緒に選んでください。")
                }
                HStack {
                    Picker("色",selection:$signal) {
                        ForEach(VideoSignal.allCases,id:\.self) { x in Text(x.label).tag(x) }
                    }.frame(maxWidth:276)
                    Toggle("4444 XQ",isOn:$xq)
                    Spacer()
                    Button(ref?.renderedVideo == nil ? "レンダーして置換…" : "新しい映像に更新…") { start() }
                        .buttonStyle(MarkButton()).disabled(editor.selection.isEmpty)
                }
            }.disabled(job.working)
            ToolStatus(job)
            if let url = last { Button("固定映像を Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(QuietButton()) }
        }
        .confirmationDialog("複合クリップの外側の効果や配置は引き継ぎません。展開しますか？",isPresented:$confirm,titleVisibility:.visible) {
            Button("解除して展開") { if let ref { restore(ref,expand:true) } }
            Button("キャンセル",role:.cancel) {}
        }
    }
    @State private var confirm = false
    func restore(_ c:Clip,expand:Bool) {
        job.perform {
            var selected = Set([c.id])
            try editor.apply("映像の固定を解除") {
                try $0.setRenderedPicture(c.id,source:nil)
                if expand { selected = try $0.unpackSequence(c.id) }
            }
            editor.selection = selected
            return "元の映像に戻しました。"
        }
    }
    func start() {
        let p = editor.project, selection = editor.selection, rev = editor.revision
        job.perform {
            let plan = try RenderReplacement(p,selection:selection,name:name,signal:signal,xq:xq)
            guard let url = ToolFile.destination(plan.name+"・固定","mov") else { return "" }
            last = nil
            let size = ByteCountFormatter.string(fromByteCount:Int64(plan.estimate),countStyle:.file)
            job.run("\(plan.frames) コマを固定中 ・ 目安 \(size)") { progress in
                let out = try await plan.render(to:url,progress:progress)
                last = url
                guard p.id == editor.project.id, editor.revision == rev else { throw StudioError("編集中に変更がありました。ファイルだけを保存しました。") }
                editor.edit("レンダーして置換") { $0 = out }
                editor.selection = [plan.container]
                return "「\(plan.name)」を固定しました。"
            }
            return "\(plan.frames) コマを固定中 ・ 目安 \(size)"
        }
    }
}

