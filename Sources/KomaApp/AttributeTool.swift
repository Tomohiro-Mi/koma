import SwiftUI
import KomaCore

struct AttributeTool:View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var style = AttributeTransfer()
    @State private var targets = Set<UUID>()
    @State private var filter = ""
    @State private var current:UUID?
    @State private var version = 0
    @State private var job = ToolTask()
    @State private var before = false
    @State private var loaded = false
    @State private var source:Clip?
    @State private var sourceRate:FrameRate = 30
    private var p:Project { editor.project }
    private var candidates:[Clip] {
        p.tracks.filter { !$0.isLocked }.flatMap(\.clips).filter { $0.id != source?.id }
    }
    private func project(_ c:Clip,_ s:Clip) -> Project {
        if before { return p }
        var q = p
        _ = try? q.pasteAttributes(style,from:s,sourceFPS:sourceRate,onto:[c.id])
        return q
    }
    var body:some View {
        let items = candidates
        let available = items.filter { filter.isEmpty || ($0.name+" "+($0.title?.texts.first ?? "")).localizedCaseInsensitiveContains(filter) }
        let selected = items.first(where:{ $0.id == current }) ?? items.first(where:{ targets.contains($0.id) })
        HStack(spacing:8) {
            Text("コピー元").foregroundStyle(Ink.dim)
            Text(source.map { $0.name.isEmpty ? $0.title?.texts.first ?? "クリップ":$0.name } ?? "なし").lineLimit(1).truncationMode(.middle)
            Spacer()
            Menu("選び直す") {
                if let clipboard = editor.styleBoard {
                    Button("最後にコピーした項目") { choose(clipboard,editor.styleFPS ?? p.fps) }
                }
                ForEach(p.tracks.filter { !$0.clips.isEmpty }) { t in
                    Menu(t.name) {
                        ForEach(t.clips.prefix(200)) { c in
                            Button(Timecode.smpte(c.start,fps:p.fps)+"  "+c.name) { choose(c,p.fps) }
                        }
                    }
                }
            }.fixedSize()
            Button("選択 \(targets.count) 本に反映") { save() }.buttonStyle(MarkButton())
                .disabled(source == nil || targets.isEmpty || style.attributes.isEmpty)
        }
        if let s = source {
            HStack(alignment:.top,spacing:14) {
                VStack(alignment:.leading,spacing:8) {
                    if let selected {
                        let q = project(selected,s)
                        let frame = selected.range.contains(editor.playhead) ? editor.playhead:selected.start+selected.duration/2
                        DraftPreview(project:q,frame:frame,pixels:606,version:version,range:selected.range).frame(maxHeight:168)
                        Toggle("変更前を表示",isOn:$before).toggleStyle(.checkbox).font(.caption)
                    }
                    TextField("貼り付け先の名前・文字",text:$filter)
                    HStack {
                        Button("表示中を追加") { targets.formUnion(available.map(\.id)) }
                        Button("同じ素材") {
                            if let id = s.mediaID { targets = Set(items.filter { $0.mediaID == id }.map(\.id)) }
                        }.disabled(s.mediaID == nil)
                        Button("解除") { targets.removeAll() }
                    }.buttonStyle(QuietButton())
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:4) {
                            ForEach(available) { c in
                                Toggle(isOn:Binding(get:{targets.contains(c.id)},set:{ flag in
                                    if flag { targets.insert(c.id);current = c.id }
                                    else { targets.remove(c.id);if current == c.id { current = targets.first } }
                                })) {
                                    HStack {
                                        Text(Timecode.smpte(c.start,fps:p.fps)).font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
                                        Text(c.name).truncationMode(.middle).lineLimit(1)
                                    }.frame(maxWidth:.infinity,alignment:.leading)
                                }.toggleStyle(.checkbox).font(.system(size:12)).padding(6)
                                    .background(Ink.panel,in:RoundedRectangle(cornerRadius:4))
                            }
                        }
                    }
                }.frame(maxWidth:305)
                ScrollView {
                    VStack(alignment:.leading,spacing:11) {
                        HStack {
                            Button("見た目") { style.attributes = ClipAttribute.appearance }
                            Button("動き") { style.attributes = ClipAttribute.motionSet }
                            Button("音") { style.attributes = Set(ClipAttribute.allCases.filter(\.audio)) }
                            Button("すべて") { style.attributes = Set(ClipAttribute.allCases) }
                            Button("解除") { style.attributes = [] }
                        }.buttonStyle(QuietButton())
                        Picker("キーフレーム",selection:$style.timing) {
                            ForEach(AttributeTransfer.Timing.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }
                        ToolBlock("貼り付ける項目") {
                            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],alignment:.leading,spacing:10) {
                                ForEach(ClipAttribute.allCases,id:\.self) { a in
                                    Toggle(a.rawValue,isOn:Binding(get:{style.attributes.contains(a)},set:{ on in
                                        if on { style.attributes.insert(a) } else { style.attributes.remove(a) }
                                    })).toggleStyle(.checkbox).lineLimit(1).minimumScaleFactor(0.86)
                                }
                            }
                        }.font(.system(size:12))
                        if style.attributes.contains(.effects) {
                            ToolBlock("エフェクト") {
                                Toggle("貼り付け先に追加する",isOn:$style.appendEffects).toggleStyle(.checkbox)
                                if s.effects.isEmpty { ToolHint("元にエフェクトはありません。追加をオフにして貼ると、対象のエフェクトを外します。") }
                                ForEach(s.effects) { e in
                                    Toggle(Catalog.effect(e.type)?.label ?? e.type,isOn:Binding(get:{ style.effects?.contains(e.id) ?? true },set:{ on in
                                        var list = style.effects ?? Set(s.effects.map(\.id))
                                        if on { list.insert(e.id) } else { list.remove(e.id) }
                                        style.effects = list
                                    })).toggleStyle(.checkbox)
                                }
                            }
                        }
                        if style.attributes.contains(.controls) {
                            ToolHint("公開値とクリップ内のリンクを移します。ほかのレイヤーからつないだ先は保持します。")
                        }
                        ToolHint("本文、素材の使用範囲、音声の収録トラック、同期位置、レイヤー間の参照は保ちます。ロック中の行は対象外です。「本体のキー」は位置・拡大・回転・不透明度・音量・ぼかし・描画率です。")
                    }
                }
            }
        } else {
            ToolHint("タイムラインでコピー元を 1 つ選んで ⌘C、貼り付け先を選んで ⌥⌘V を押します。上のメニューからも元を選べます。")
        }
        ToolStatus(job)
            .onAppear {
                guard !loaded else { return };loaded = true
                source = editor.styleBoard ?? editor.selectedClips.first ?? editor.visualTarget
                sourceRate = editor.styleBoard == nil ? p.fps:editor.styleFPS ?? p.fps
                targets = editor.selection.intersection(candidates.map(\.id))
                current = targets.first
            }
            .onChange(of:style) { version += 1 }
            .onChange(of:current) { version += 1 }
            .onChange(of:before) { version += 1 }
    }
    private func choose(_ c:Clip,_ rate:FrameRate) {
        source = c;sourceRate = rate;targets.remove(c.id)
        style.effects = nil;version += 1
    }
    private func save() {
        job.perform {
            guard let source else { return "" }
            var count = 0
            try editor.apply("属性を貼り付け") { copy in
                count = try copy.pasteAttributes(style,from:source,sourceFPS:sourceRate,onto:targets)
            }
            if count > 0 {
                editor.selection = targets;editor.toast = "\(count) 本に設定を貼り付けました";dismiss();return ""
            }
            return "選択した項目に変更はありませんでした。"
        }
    }
}
