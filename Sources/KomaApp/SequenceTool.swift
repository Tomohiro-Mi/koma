import KomaCore
import SwiftUI
import AppKit

extension Editor {
    @discardableResult
    func changeSequence(_ id:UUID,frame:Int = 0) throws -> Bool {
        let changed = try apply("シーケンスを切り替え") { try $0.switchSequence(id) }
        if changed { didSwitchSequence(frame) }
        return changed
    }

    func didSwitchSequence(_ frame:Int = 0) {
        clearRange(); closePreview(); selection = []; scopeReference = nil; mixMeasurement = nil
        playback.pause(); playback.seek(max(0,min(frame,project.duration-1)))
        NotificationCenter.default.post(name:.fitTimeline,object:nil)
    }
    func intoSequence(_ c:Clip) {
        guard let id = c.sequenceID else { return }
        do { try changeSequence(id,frame:max(0,playhead-c.start+project.frames(c.sourceStart))) }
        catch { toast = error.localizedDescription }
    }
    func matchFrame() {
        let c = single ?? project.videoTracks.reversed().filter { !$0.isHidden }.compactMap { $0.clip(at:playhead) }.first { $0.mediaID != nil }
        guard let c,let m = project.mediaItem(for:c) else { toast = "元の素材があるクリップを選んでください。"; return }
        let local = min(max(0,playhead-c.start),c.duration-1)
        preview(m); guard source?.item.id == m.id else { return }; source?.pause(); source?.seek(c.sourceTime(atLocal:Double(local),fps:project.fps))
    }
}

struct SequenceTool: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var failure = ""
    @State private var remove:FilmSequence?
    @State private var unpack:Clip?
    private var p:Project { editor.project }
    private var child:Clip? { editor.single.flatMap { $0.sequenceID == nil ? nil : $0 } }
    var body: some View {
        ToolBlock("編集中　\(p.activeSequence.name)") {
            HStack {
                TextField("新しい名前",text:$name)
                Button("名前を変更") { run { try editor.apply("シーケンス名") { try $0.renameSequence(p.activeSequence.id,to:name) }; name = "" } }.buttonStyle(QuietButton()).disabled(name.isEmpty)
                Button("新規") { create(false) }.buttonStyle(QuietButton())
                Button("この編集を複製") { create(true) }.buttonStyle(QuietButton())
            }
            HStack {
                Button("選択を複合クリップに") { compound() }.buttonStyle(MarkButton()).disabled(editor.selection.isEmpty)
                if let child {
                    Button("中を編集") { editor.intoSequence(child); dismiss() }.buttonStyle(QuietButton())
                    Button("展開して独立") { unpack = child }.buttonStyle(QuietButton())
                } else { Text("\(editor.selection.count) 件選択").foregroundStyle(Ink.dim) }
            }
        }
        HStack {
            Text("この作品のシーケンス").fontWeight(.semibold)
            Spacer()
            Text("配置先　" + Timecode.smpte(editor.playhead,fps:p.fps)).monospacedDigit().foregroundStyle(Ink.dim)
        }
        ScrollView {
            LazyVStack(spacing:6) {
                ForEach(p.sequences) { entry in
                    HStack(spacing:12) {
                        Image(systemName:"rectangle.stack").foregroundStyle(entry.id == p.activeSequence.id ? Ink.mark : Ink.dim)
                        VStack(alignment:.leading,spacing:3) {
                            Text(entry.name).lineLimit(1)
                            Text("\(entry.clipCount) クリップ   /   " + Timecode.smpte(entry.duration,fps:p.fps))
                                .font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
                        }
                        Spacer()
                        if entry.id == p.activeSequence.id { Text("編集中").foregroundStyle(Ink.mark) }
                        else {
                            Button("開く") { run { try editor.changeSequence(entry.id); dismiss() } }.buttonStyle(QuietButton())
                            Button("現在の位置に配置") { run {
                                var id:UUID?
                                try editor.apply("シーケンスを配置") { id = try $0.useSequence(entry.id,at:editor.playhead) }
                                if let id { editor.selection = [id] }
                                dismiss()
                            } }.buttonStyle(QuietButton()).disabled(entry.duration == 0)
                            IconButton(symbol:"trash",name:"シーケンスを削除") { remove = entry }
                        }
                    }.padding(10).background(Ink.panel,in:RoundedRectangle(cornerRadius:7))
                }
            }
        }
        ToolHint(failure,warning:true)
        ToolHint("素材、画面設定、ミキサーは共通です。配置した中の編集は全使用箇所に反映し、親の尺は固定します。複製したシーケンスは独立して編集できます。")
        .alert("このシーケンスを外しますか？",isPresented:Binding(get:{ remove != nil },set:{ if !$0 { remove = nil } }),presenting:remove) { seq in
            Button("削除",role:.destructive) { run { try editor.apply("シーケンスを削除") { try $0.dropSequence(seq.id) } } }
            Button("キャンセル",role:.cancel) {}
        } message: { seq in Text("「\(seq.name)」のタイムラインを外します。素材ファイルは残ります。") }
        .alert("中身を独立したトラックに展開しますか？",isPresented:Binding(get:{ unpack != nil },set:{ if !$0 { unpack = nil } }),presenting:unpack) { item in
            Button("展開") { run {
                var keys = Set<UUID>()
                try editor.apply("複合クリップを展開") { keys = try $0.unpackSequence(item.id) }
                editor.selection = keys; dismiss()
            } }
            Button("キャンセル",role:.cancel) {}
        } message: { _ in Text("元のシーケンスを残して、見えている範囲をコピーします。外側に加えた位置・色・エフェクトは外れます。") }
    }
    private func run(_ block:() throws -> Void) {
        failure = ""
        do { try block() } catch { failure = error.localizedDescription }
    }
    private func create(_ copy:Bool) {
        let title = name.isEmpty ? (copy ? p.activeSequence.name + " のコピー" : "シーケンス \(p.sequences.count+1)") : name
        run {
            try editor.apply("シーケンスを作成") { try $0.createSequence(title,copy:copy) }
            editor.didSwitchSequence(); dismiss()
        }
    }
    private func compound() {
        let title = name.isEmpty ? "複合 \(p.sequences.count)" : name
        let keys = editor.selection
        run {
            var ref:UUID?
            try editor.apply("複合クリップにする") { ref = try $0.makeCompound(keys,name:title) }
            if let ref { editor.selection = [ref] }
            dismiss()
        }
    }
}
