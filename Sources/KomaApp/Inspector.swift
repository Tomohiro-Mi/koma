import KomaCore
import KomaRender
import SwiftUI

struct InspectorView: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        SteadyScroll {
            VStack(spacing: 0) {
                if let t = editor.pickedTransition { TransitionInspector(id: t) }
                else if editor.selection.isEmpty { ProjectInspector() }
                else { ClipInspector() }
            }.padding(.bottom, 24)
        }.background(Ink.panel).id(editor.pickedTransition?.uuidString ?? (editor.selection.count == 1 ? (editor.selection.first?.uuidString ?? "") : "\(editor.selection.count)"))
    }
}

struct PanelHead: View {
    let title: String
    var note: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .bold)).lineLimit(1)
            if let note { Text(note).font(.system(size: 11)).foregroundStyle(Ink.dim) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
            .overlay(alignment: .bottom) { Rectangle().fill(Ink.canvas).frame(height: 1) }
    }
}

// MARK: 全体の設定

struct ProjectInspector: View {
    @Environment(Editor.self) private var editor
    @State private var name = ""
    var body: some View {
        let p = editor.project
        PanelHead(title: "動画の設定", note: "\(Timecode.short(seconds: p.seconds(p.duration)))、\(p.settings.width) × \(p.settings.height)、毎秒 \(p.fps) コマ")
        Group2("基本") {
            VStack(alignment: .leading, spacing: 8) {
                TextField("名前", text: $name).textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 26).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 4)).onSubmit { editor.rename(name) }.onAppear { name = p.name }.onChange(of: p.name) { name = p.name }
                Text("縦横").font(.system(size: 12)).foregroundStyle(Ink.dim)
                Chips(options: AspectPreset.allCases.map { ($0, $0.label) }, selected: AspectPreset.matching(p.settings)) { a in if let a { set(a) } }
                PickRow(label: "コマ数", value: Binding(get: { p.fps }, set: { v in editor.edit("コマ数") { $0.setFPS(v) } }), options: FrameRate.choices.map { ($0, "毎秒 \($0)") })
                ValueRow(label: "全体の音量", value: Binding(get: { p.masterVolume }, set: { v in editor.edit("全体の音量", merging: true) { $0.masterVolume = v } }), range: 0...2, initial: 1)
            }
        }
        Group2("背景") { BackgroundEditor(spec: Binding(get: { p.settings.background }, set: { v in editor.edit("背景", merging: true) { $0.settings.background = v } })) }
        Group2("まとめて整える") { QuickTools() }
    }
    private func set(_ a: AspectPreset) { let s = a.size; editor.edit("縦横の変更") { $0.settings.width = s.0; $0.settings.height = s.1 } }
}
extension Chips where T == AspectPreset? {
    init(options: [(AspectPreset, String)], selected: AspectPreset?, pick: @escaping (AspectPreset?) -> Void) { self.options = options.map { (Optional($0.0), $0.1) }; self.selected = selected; self.pick = pick }
}

struct BackgroundEditor: View {
    @Binding var spec: BackgroundSpec
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chips(options: BackgroundSpec.Style.allCases.map { ($0, $0.label) }, selected: spec.style) { spec.style = $0 }
            ColorRow(label: "色", value: $spec.colorA)
            if spec.style != .solid { ColorRow(label: "もう1色", value: $spec.colorB) }
            if [.linear, .stripes, .rays].contains(spec.style) { ValueRow(label: "向き", value: $spec.angle, range: 0...360, initial: 90, style: .degrees) }
        }
    }
}

/// よく使う手直しを一押しで
struct QuickTools: View {
    @Environment(Editor.self) private var editor
    @State private var transition = "dissolve"
    @State private var seconds = 2.5
    var body: some View {
        let ids = editor.selection
        VStack(alignment: .leading, spacing: 8) {
            Text(ids.isEmpty ? "メイントラック全体にかけます。" : "選んだ \(ids.count) 個のクリップにかけます。").font(.system(size: 11)).foregroundStyle(Ink.dim)
            row("切れ目を拍に合わせる", "metronome") { snap(ids) }
            HStack(spacing: 6) {
                row("色のばらつきをそろえる", "circle.lefthalf.filled") { editor.matchColors(ids) }
                if editor.hasMatch(ids) { Button("外す") { editor.removeMatch(ids) }.buttonStyle(QuietButton()) }
            }
            row("写真に寄り引きをつける", "arrow.up.left.and.arrow.down.right") { editor.edit("動きをまとめて") { $0.applyMotion(ids: ids) } }
            HStack(spacing: 6) {
                Picker("", selection: $transition) { ForEach(Catalog.transitions) { Text($0.label).tag($0.id) } }.labelsHidden().controlSize(.small)
                Button("全部の切れ目に") { editor.edit("切り替えをまとめて") { $0.applyTransitions([transition], ids: ids) } }.buttonStyle(QuietButton())
            }
            HStack(spacing: 6) {
                row("おまかせで切り替え", "shuffle") { editor.edit("切り替えをまとめて") { $0.applyTransitions(["dissolve", "pushLeft", "zoomIn", "wipeDiagonal", "circleOpen", "whipLeft"], ids: ids) } }
                Button("全部消す") { editor.edit("切り替えの削除") { $0.removeTransitions(ids: ids) } }.buttonStyle(QuietButton())
            }
            HStack(spacing: 6) {
                NumberField(value: $seconds, digits: 1, suffix: "秒", range: 0.2...30).frame(width: 58)
                Button("写真の長さをそろえる") { editor.edit("写真の長さ") { $0.setPhotoDuration(seconds: seconds, ids: ids) } }.buttonStyle(QuietButton(wide: true))
            }
            if ids.isEmpty {
                row("撮影日順に並べる", "calendar") { editor.edit("日付順") { $0.sortMainByDate() } }
                row("月の題字を入れる", "textformat") { editor.edit("月の題字") { $0.addMonthTitles(preset: "monthLine") } }
                row("BGM を映像の長さに合わせる", "music.note") { editor.edit("BGM の長さ") { $0.fitMusicToVideo() } }
            }
            row("撮影日を入れる", "calendar.badge.plus") { editor.edit("撮影日") { $0.addDateCaptions(preset: "dateMinimal", ids: ids) } }
            HStack(spacing: 6) {
                row("音量差をそろえる", "speaker.wave.2") { editor.matchLevels(ids) }
                if leveled { Button("外す") { editor.edit("音量差の調整を外す") { p in p.update(ids.isEmpty ? Set(p.tracks.flatMap(\.clips).map(\.id)) : ids) { $0.audio.level = nil } } }.buttonStyle(QuietButton()) }
            }
            row("話し声を字幕にする", "captions.bubble") { editor.transcribe() }
        }
    }
    private var leveled: Bool { (editor.selection.isEmpty ? editor.project.tracks.flatMap(\.clips) : editor.selectedClips).contains { $0.audio.level != nil } }
    private func row(_ t: String, _ symbol: String, _ a: @escaping () -> Void) -> some View { Button(action: a) { HStack { Image(systemName: symbol).frame(width: 16); Text(t); Spacer() } }.buttonStyle(QuietButton(wide: true)) }
    private func snap(_ ids: Set<UUID>) {
        var p = editor.project
        if p.beatFrames.isEmpty, let m = p.audioTracks.flatMap(\.clips).first(where: { $0.audio.role == .music }) { p.setBeatMarkers(from: m.id) }
        guard !p.beatFrames.isEmpty else { editor.toast = "拍がわかる BGM がありません。「音」から BGM を足すか、曲を読み込んでください"; return }
        let beats = p.beatFrames; p.snapCutsToBeats(beats, ids: ids)
        editor.edit("拍に合わせる") { $0 = p }
    }
}

// MARK: 切り替え

struct TransitionInspector: View {
    let id: UUID
    @Environment(Editor.self) private var editor
    var body: some View {
        if let t = editor.project.clip(id)?.transition {
            PanelHead(title: Catalog.transition(t.type)?.label ?? "切り替え", note: "左の「切り替え」から選ぶと入れ替わります")
            Group2("長さ") {
                VStack(spacing: 8) {
                    ValueRow(label: "長さ", value: Binding(get: { editor.project.seconds(t.duration) }, set: { v in editor.edit("切り替えの長さ", merging: true) { p in let d = max(2, p.frames(v)); p.update(id) { $0.transition?.duration = d } } }), range: 0.1...4, initial: Catalog.transition(t.type)?.value ?? 0.5, style: .seconds)
                    Button("すべての切れ目に同じものを入れる") { editor.edit("切り替えをまとめて") { $0.applyTransitions([t.type], seconds: $0.seconds(t.duration)) } }.buttonStyle(QuietButton(wide: true))
                    Button("この切り替えを消す") { editor.deleteSelection() }.buttonStyle(QuietButton(wide: true))
                }
            }
        }
    }
}

// MARK: クリップ

struct ClipInspector: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        let clips = editor.selectedClips
        if let c = clips.first {
            let item = editor.project.mediaItem(for: c)
            let isAudio = editor.isAudioSelected
            let many = clips.count > 1
            let hasPicture = clips.contains { $0.mediaID != nil || $0.isPlaceholder }
            let panels = isAudio ? [] : ClipPanel.allCases.filter { p in switch p { case .place: true; case .color: !c.isTitle; case .effect: true; case .sound: clips.contains { editor.project.mediaItem(for: $0)?.hasAudio ?? false } } }
            let panel = panels.contains(editor.panel) ? editor.panel : .place
            PanelHead(title: many ? "\(clips.count) 個のクリップ" : (c.name.isEmpty ? "クリップ" : c.name), note: many ? "変更は全部にかかります" : "\(String(format: "%.2f", editor.project.seconds(c.duration))) 秒")
            if !many, let m = item, m.isMissing { MissingNote(item: m) }
            if isAudio {
                AudioSection(c: c)
                if !many { KeyframeGraph(clip: c, audioOnly: true) }
                TimeSection(c: c)
            } else {
                HStack(spacing: 2) {
                    ForEach(panels) { p in
                        Button { editor.panel = p } label: {
                            Text(p.label).font(.system(size: 12, weight: p == panel ? .semibold : .regular)).foregroundStyle(p == panel ? Ink.text : Ink.dim).frame(maxWidth: .infinity).frame(height: 24)
                                .background(p == panel ? Ink.line : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(p == panel ? .isSelected : [])
                    }
                }.padding(2).background(Ink.canvas.opacity(0.7), in: RoundedRectangle(cornerRadius: 7)).padding(.horizontal, 12).padding(.vertical, 8)
                    .overlay(alignment: .bottom) { Rectangle().fill(Ink.canvas).frame(height: 1) }
                switch panel {
                case .place:
                    if !many, c.sequenceID != nil {
                        HStack {
                            Button("中を編集") { editor.intoSequence(c) }.buttonStyle(MarkButton())
                            Button("シーケンス一覧…") { editor.tools(.sequence) }.buttonStyle(QuietButton())
                        }.padding(.horizontal,12)
                    }
                    if !many, c.isTitle { TitleSection(clip: c) }
                    if !many, let g = c.graphic { GraphicInspector(g: g) }
                    if !many, let scene = c.scene { SceneInspector(clip: c, scene: scene) }
                    if !many, case .overlay(let o) = c.content { OverlaySection(spec: o) }
                    if !many, case .background(let b) = c.content { Group2("背景") { BackgroundEditor(spec: Binding(get: { b }, set: { v in editor.change("背景") { $0.content = .background(v) } })) } }
                    if case .adjustment = c.content {} else {
                        PlaceSection(c: c)
                        if !many { KeyframeGraph(clip: c, audioOnly: false) }
                    }
                    let isTimed = clips.contains { (editor.project.mediaItem(for: $0)?.kind ?? .photo) != .photo }
                    if isTimed { TimeSection(c: c) }
                    if hasPicture { FrameSection(c: c); MotionSection(c: c) }
                    AnimationSection(isTitle: c.isTitle)
                    if !isTimed, clips.contains(where: { $0.mediaID != nil }) { TimeSection(c: c) } else if !isTimed, !many { LengthSection() }
                    if many { Group2("まとめて整える") { QuickTools() } }
                case .color: ColorSection(c: c)
                case .effect:
                    EffectSection()
                    StabilizeSection(c: c)
                    if hasPicture { CutoutSection(c: c) }
                case .sound: AudioSection(c: c)
                }
            }
        }
    }
}

struct MissingNote: View {
    let item: MediaItem
    @Environment(Editor.self) private var editor
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ファイルが見つかりません").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.warn)
            Text(item.path).font(.system(size: 10)).foregroundStyle(Ink.dim).textSelection(.enabled)
            Button("フォルダーを選んで探す") { editor.sheet = .missing }.buttonStyle(QuietButton())
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
    }
}

struct TitleSection: View {
    let clip: Clip
    @Environment(Editor.self) private var editor
    @FocusState private var focused: Int?
    @State private var which = 0
    private var spec: TitleSpec { clip.title ?? TitleSpec(elements: []) }
    private var texts: [Int] { spec.elements.indices.filter { spec.elements[$0].kind == .text } }
    private func bind<T>(_ i: Int, _ path: WritableKeyPath<TitleElement, T>) -> Binding<T> {
        Binding(get: { let e = editor.project.clip(clip.id)?.title?.elements ?? spec.elements; return e[min(i, e.count - 1)][keyPath: path] }, set: { v in editor.edit("題字", merging: true) { $0.update(clip.id) { c in if var t = c.title, t.elements.indices.contains(i) { t.elements[i][keyPath: path] = v; c.title = t } } } })
    }
    /// 全部の文字に同じ変更をかける
    private func all(_ body: @escaping (inout TitleElement) -> Void) { editor.edit("題字", merging: true) { $0.update(clip.id) { c in if var t = c.title { for i in t.elements.indices where t.elements[i].kind == .text { body(&t.elements[i]) }; c.title = t } } } }

    var body: some View {
        Group2("文字") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(texts.enumerated()), id: \.element) { n, i in
                    TextField("文字", text: bind(i, \.text), axis: .vertical).textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...6).focused($focused, equals: n)
                        .padding(.horizontal, 8).padding(.vertical, 6).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(which == n && texts.count > 1 ? Ink.mark.opacity(0.7) : .clear))
                }
                Text("改行は Option + Return").font(.system(size: 10)).foregroundStyle(Ink.faint)
                Button("文字の動きと部分書式…") { editor.tools(.typography) }.buttonStyle(QuietButton(wide:true))
            }
        }
        .onChange(of: focused) { if let f = focused { which = f } }
        .onChange(of: editor.focusText, initial: false) { focused = 0 }
        if let i = texts.indices.contains(which) ? texts[which] : texts.first {
            let e = spec.elements[i]
            Group2("書体と色") {
                VStack(alignment: .leading, spacing: 6) {
                    if texts.count > 1 { Text("上で選んだ文字「\(e.text.prefix(12))」に効きます").font(.system(size: 11)).foregroundStyle(Ink.faint) }
                    HStack(spacing: 6) {
                        Text("書体").font(.system(size: 12)).foregroundStyle(Ink.dim).frame(width: 74, alignment: .leading)
                        FontMenu(value: bind(i, \.font))
                    }
                    ValueRow(label: "大きさ", value: bind(i, \.size), range: 0.02...0.6, initial: 0.1)
                    ColorRow(label: "色", value: bind(i, \.color))
                    Toggle("2色のグラデーション", isOn: Binding(get: { e.color2 != nil }, set: { bind(i, \.color2).wrappedValue = $0 ? RGBA(hex: "#FF7FAE") : nil })).toggleStyle(.checkbox).font(.system(size: 12))
                    if e.color2 != nil { ColorRow(label: "もう1色", value: Binding(get: { e.color2 ?? .white }, set: { bind(i, \.color2).wrappedValue = $0 })) }
                    ValueRow(label: "字間", value: bind(i, \.tracking), range: -0.1...1)
                    ValueRow(label: "行間", value: bind(i, \.lineSpacing), range: 0...1.5, initial: 0.25)
                    ValueRow(label: "傾き", value: bind(i, \.rotation), range: -45...45, style: .degrees)
                    HStack {
                        Toggle("縦書き", isOn: bind(i, \.isVertical)).toggleStyle(.checkbox).font(.system(size: 12))
                        Spacer()
                        Picker("", selection: bind(i, \.align)) { Image(systemName: "text.alignleft").tag(TitleElement.Align.left); Image(systemName: "text.aligncenter").tag(TitleElement.Align.center); Image(systemName: "text.alignright").tag(TitleElement.Align.right) }.pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 96).accessibilityLabel("文字のそろえ")
                    }
                    if texts.count > 1 { Button("書体と色を全部の文字にそろえる") { all { $0.font = e.font; $0.color = e.color; $0.color2 = e.color2; $0.strokes = e.strokes } }.buttonStyle(QuietButton(wide: true)) }
                }
            }
            Group2("ふち・影・座布団", open: false) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("ふち \(e.strokes.count) 重").font(.system(size: 12)).foregroundStyle(Ink.dim); Spacer()
                        Button("減らす") { bind(i, \.strokes).wrappedValue.removeLast() }.buttonStyle(QuietButton()).disabled(e.strokes.isEmpty)
                        Button("増やす") { bind(i, \.strokes).wrappedValue.append(TextStroke(e.strokes.isEmpty ? .black : .white, (e.strokes.map(\.width).max() ?? 0) + 0.08)) }.buttonStyle(QuietButton()).disabled(e.strokes.count >= 4)
                    }
                    ForEach(e.strokes.indices, id: \.self) { k in
                        ColorRow(label: "ふち \(k + 1)", value: Binding(get: { k < e.strokes.count ? e.strokes[k].color : .black }, set: { bind(i, \.strokes).wrappedValue[k].color = $0 }))
                        ValueRow(label: "太さ", value: Binding(get: { k < e.strokes.count ? e.strokes[k].width : 0 }, set: { bind(i, \.strokes).wrappedValue[k].width = $0 }), range: 0...0.5)
                    }
                    ValueRow(label: "影の濃さ", value: bind(i, \.shadowColor.a), range: 0...1)
                    ValueRow(label: "影のぼけ", value: bind(i, \.shadowBlur), range: 0...1)
                    Toggle("座布団を敷く", isOn: Binding(get: { e.plate != nil }, set: { bind(i, \.plate).wrappedValue = $0 ? RGBA(hex: "#17181B", alpha: 0.85) : nil })).toggleStyle(.checkbox).font(.system(size: 12))
                    if e.plate != nil {
                        ColorRow(label: "座布団の色", value: Binding(get: { e.plate ?? .black }, set: { bind(i, \.plate).wrappedValue = $0 }))
                        ValueRow(label: "左右の余白", value: bind(i, \.platePadX), range: 0...1.5, initial: 0.35)
                        ValueRow(label: "上下の余白", value: bind(i, \.platePadY), range: 0...1, initial: 0.18)
                        ValueRow(label: "角の丸み", value: bind(i, \.plateRadius), range: 0...1)
                    }
                }
            }
            Group2("文字の動き", open: false) {
                VStack(alignment: .leading, spacing: 6) {
                    anim("出てくる", Catalog.textAnim, bind(i, \.animIn))
                    anim("消える", Catalog.animIn, bind(i, \.animOut))
                    anim("繰り返し", Catalog.animLoop, bind(i, \.animLoop))
                    ValueRow(label: "出る遅れ", value: bind(i, \.delay), range: 0...3, style: .seconds)
                    if texts.count > 1 { Button("同じ動きを全部の文字に") { all { $0.animIn = e.animIn; $0.animOut = e.animOut; $0.animLoop = e.animLoop } }.buttonStyle(QuietButton(wide: true)) }
                }
            }
        }
        if !spec.elements.filter({ $0.kind != .text }).isEmpty {
            Group2("図形の色", open: false) { VStack { ForEach(spec.elements.indices.filter { spec.elements[$0].kind != .text }, id: \.self) { i in ColorRow(label: shapeName(spec.elements[i].kind), value: bind(i, \.color)) } } }
        }
        Group2("見本から選び直す", open: false) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(TitlePresets.all.filter { $0.category == TitlePresets.preset(spec.presetID)?.category }) { t in
                    Button { restyle(t) } label: {
                        LiveTile(key: "title/\(t.id)", still: t.seconds * 0.7, length: t.seconds) { PreviewRenderer.title(t.spec, time: $0, duration: t.seconds, size: CGSize(width: 224, height: 126)) }.clipShape(RoundedRectangle(cornerRadius: 3))
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(t.id == spec.presetID ? Ink.mark : .clear, lineWidth: 2))
                    }.buttonStyle(.plain).help(t.label).accessibilityLabel(t.label)
                }
            }
        }
    }
    private func shapeName(_ k: TitleElement.Kind) -> String { switch k { case .rectangle: "四角"; case .ellipse: "丸"; case .line: "線"; case .frame: "枠"; case .bracket: "かぎ"; case .text: "文字" } }
    /// 打ち込んだ文字を保ったまま、形だけ替える
    private func restyle(_ t: TitlePreset) {
        let old = spec.texts, defaults = TitlePresets.preset(spec.presetID)?.spec.texts ?? []
        var new = t.spec, texts = new.texts
        for (i, s) in old.enumerated() where i < texts.count && (i >= defaults.count || s != defaults[i]) { texts[i] = s }
        new.texts = texts
        editor.edit("題字の形") { $0.update(clip.id) { $0.title = new; $0.name = t.label } }
    }
    private func anim(_ label: String, _ list: [CatalogEntry], _ v: Binding<LayerAnimation?>) -> some View { AnimationRow(label: label, list: list, value: v) }
}

struct FontMenu: View {
    @Binding var value: String
    @State private var isOpen = false
    @State private var query = ""
    private static let installed: [String] = NSFontManager.shared.availableFonts.filter { !$0.hasPrefix(".") }.sorted()
    var body: some View {
        Button { isOpen = true } label: { HStack { Text(FontCatalog.label(value)).lineLimit(1); Spacer(); Image(systemName: "chevron.up.chevron.down").font(.system(size: 8)) } }.buttonStyle(QuietButton(wide: true))
            .popover(isPresented: $isOpen, arrowEdge: .leading) {
                VStack(spacing: 8) {
                    SearchField(text: $query, prompt: "書体を探す")
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            let picks = FontCatalog.all.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query) }
                            ForEach(picks) { f in row(f.id, f.label) }
                            if !query.isEmpty { ForEach(Self.installed.filter { n in n.localizedCaseInsensitiveContains(query) && !picks.contains { $0.id == n } }.prefix(60), id: \.self) { row($0, $0) } }
                            else { Text("名前で探すと、この Mac に入っている書体もすべて使えます。").font(.system(size: 11)).foregroundStyle(Ink.dim).padding(8) }
                        }
                    }
                }.padding(10).frame(width: 260, height: 380).background(Ink.panel)
            }
    }
    private func row(_ id: String, _ label: String) -> some View {
        Button { value = id; isOpen = false } label: { Text(label).font(.custom(id, size: 15)).foregroundStyle(id == value ? Ink.mark : Ink.text).lineLimit(1).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(.horizontal, 8).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}

struct AnimationRow: View {
    let label: String
    let list: [CatalogEntry]
    @Binding var value: LayerAnimation?
    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 12)).foregroundStyle(Ink.dim).frame(width: 74, alignment: .leading)
            Picker("", selection: Binding(get: { value?.type ?? "" }, set: { value = $0.isEmpty ? nil : LayerAnimation($0, value?.duration ?? 0.6) })) {
                Text("なし").tag("")
                ForEach(Catalog.grouped(list), id: \.category) { g in Section(g.category) { ForEach(g.entries) { Text($0.label).tag($0.id) } } }
            }.labelsHidden().controlSize(.small).accessibilityLabel(label)
            if value != nil { NumberField(value: Binding(get: { value?.duration ?? 0.6 }, set: { value?.duration = $0 }), digits: 1, suffix: "秒", range: 0.1...10).frame(width: 48) }
        }.frame(height: 24)
    }
}

struct OverlaySection: View {
    let spec: OverlaySpec
    @Environment(Editor.self) private var editor
    private func bind<T>(_ p: WritableKeyPath<OverlaySpec, T>) -> Binding<T> { Binding(get: { spec[keyPath: p] }, set: { v in editor.change("飾り") { if case .overlay(var o) = $0.content { o[keyPath: p] = v; $0.content = .overlay(o) } } }) }
    var body: some View {
        Group2("飾り") {
            VStack(spacing: 6) {
                ValueRow(label: "強さ", value: bind(\.amount), range: 0...1, initial: Catalog.overlay(spec.type)?.value ?? 0.6)
                ValueRow(label: "速さ", value: bind(\.speed), range: 0...1, initial: 0.5)
                ColorRow(label: "色", value: bind(\.color))
                if spec.type == "instant" { TextField("余白に書く文字", text: bind(\.text)).textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 26).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 4)) }
            }
        }
    }
}

struct PlaceSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    var body: some View {
        Group2("位置と大きさ", isChanged: c.transform != Transform2D() || c.opacity != 1 || c.blend != .normal || c.blurAmount != nil, reset: { editor.change("位置を戻す", merging: false) { $0.transform = Transform2D(); $0.opacity = 1; $0.blend = .normal; $0.blurAmount = nil; for k in [AnimProperty.x, .y, .scale, .rotation, .opacity, .blur] { $0.keyframes[k.rawValue] = nil } } }) {
            VStack(spacing: 4) {
                ValueRow(label: "大きさ", value: editor.bind(.scale), range: 0.05...4, initial: 1, key: editor.keyState(.scale))
                ValueRow(label: "横", value: editor.bind(.x), range: -1...1, style: .signed, key: editor.keyState(.x))
                ValueRow(label: "縦", value: editor.bind(.y), range: -1...1, style: .signed, key: editor.keyState(.y))
                ValueRow(label: "回転", value: editor.bind(.rotation), range: -180...180, style: .degrees, key: editor.keyState(.rotation))
                ValueRow(label: "不透明度", value: editor.bind(.opacity), range: 0...1, initial: 1, key: editor.keyState(.opacity))
                ValueRow(label: "ぼかし", value: editor.bind(.blur), range: 0...1, key: editor.keyState(.blur))
                PickRow(label: "重ね方", value: editor.bind("重ね方", \.blend, .normal), options: BlendMode.allCases.map { ($0, $0.label) })
                if let one = editor.single, !one.keyframes.isEmpty {
                    HStack(spacing: 6) {
                        Button("前のキー") { editor.jumpKeyframe(-1) }.buttonStyle(QuietButton())
                        Button("次のキー") { editor.jumpKeyframe(1) }.buttonStyle(QuietButton())
                        Menu("動き方") { ForEach(Easing.allCases, id: \.self) { e in Button(e.label) { editor.change("動き方", merging: false) { c in for k in c.keyframes.keys { for i in c.keyframes[k]!.indices { c.keyframes[k]![i].easing = e; c.keyframes[k]![i].bezier = nil; c.keyframes[k]![i].section = nil } } } } } }.menuStyle(.borderlessButton).font(.system(size: 12))
                        Button("全部消す") { editor.change("キーフレームを消す", merging: false) { $0.keyframes = [:] } }.buttonStyle(QuietButton())
                    }
                }
            }
        }
    }
}

struct FrameSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    private static let cells: [(String, UnitRect)] = [
        ("全体", .full), ("左半分", UnitRect(0, 0, 0.5, 1)), ("右半分", UnitRect(0.5, 0, 0.5, 1)), ("上半分", UnitRect(0, 0, 1, 0.5)), ("下半分", UnitRect(0, 0.5, 1, 0.5)),
        ("左1/3", UnitRect(0, 0, 1 / 3, 1)), ("中1/3", UnitRect(1 / 3, 0, 1 / 3, 1)), ("右1/3", UnitRect(2 / 3, 0, 1 / 3, 1)),
        ("左上", UnitRect(0, 0, 0.5, 0.5)), ("右上", UnitRect(0.5, 0, 0.5, 0.5)), ("左下", UnitRect(0, 0.5, 0.5, 0.5)), ("右下", UnitRect(0.5, 0.5, 0.5, 0.5)), ("小窓", UnitRect(0.66, 0.62, 0.3, 0.32)),
    ]
    var body: some View {
        Group2("収め方") {
            VStack(alignment: .leading, spacing: 7) {
                Chips(options: FitMode.allCases.map { ($0, $0.label) }, selected: c.fit) { f in editor.change("収め方", merging: false) { $0.fit = f } }
                if c.fit == .fill, let m = editor.project.mediaItem(for: c), m.kind != .audio { FocusPad(item: m, time: c.sourceStart, x: c.focusX, y: c.focusY) { x, y in editor.change("見せたい所") { $0.focusX = x; $0.focusY = y } } }
                Text("画面のどこに置くか").font(.system(size: 12)).foregroundStyle(Ink.dim)
                Chips(options: Self.cells.map { ($0.1, $0.0) }, selected: c.cell) { r in editor.change("置く場所", merging: false) { $0.cell = r } }
                HStack(spacing: 6) {
                    Button("左右反転") { editor.change("左右反転", merging: false) { $0.flipH.toggle() } }.buttonStyle(QuietButton(isOn: c.flipH))
                    Button("上下反転") { editor.change("上下反転", merging: false) { $0.flipV.toggle() } }.buttonStyle(QuietButton(isOn: c.flipV))
                }
            }
        }
        Group2("切り抜き・ふち・影", open: false, isChanged: !c.crop.isZero || c.borderWidth > 0 || c.cornerRadius > 0 || c.shadow > 0, reset: { editor.change("ふちを戻す", merging: false) { $0.crop = CropInsets(); $0.borderWidth = 0; $0.cornerRadius = 0; $0.shadow = 0 } }) {
            VStack(spacing: 4) {
                ValueRow(label: "左を切る", value: editor.bind("切り抜き", \.crop.left, 0), range: 0...0.9)
                ValueRow(label: "右を切る", value: editor.bind("切り抜き", \.crop.right, 0), range: 0...0.9)
                ValueRow(label: "上を切る", value: editor.bind("切り抜き", \.crop.top, 0), range: 0...0.9)
                ValueRow(label: "下を切る", value: editor.bind("切り抜き", \.crop.bottom, 0), range: 0...0.9)
                ValueRow(label: "角の丸み", value: editor.bind("角の丸み", \.cornerRadius, 0), range: 0...0.5)
                ValueRow(label: "ふちの太さ", value: editor.bind("ふち", \.borderWidth, 0), range: 0...0.08)
                if c.borderWidth > 0 { ColorRow(label: "ふちの色", value: editor.bind("ふちの色", \.borderColor, .white)) }
                ValueRow(label: "影", value: editor.bind("影", \.shadow, 0), range: 0...1)
            }
        }
    }
}

/// 画面からはみ出すとき、どこを見せるかを絵の上で決める
struct FocusPad: View {
    let item: MediaItem
    let time: Double
    let x: Double, y: Double
    let set: (Double, Double) -> Void
    var body: some View {
        let ratio = min(max(item.aspect, 0.7), 2.4)
        MediaThumb(item: item, time: time).aspectRatio(ratio, contentMode: .fit).frame(maxHeight: 130)
            .overlay { GeometryReader { g in
                Circle().strokeBorder(Ink.mark, lineWidth: 2).background(Circle().fill(.black.opacity(0.25))).frame(width: 22, height: 22).position(x: x * g.size.width, y: y * g.size.height)
                Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { v in set(min(max(v.location.x / g.size.width, 0), 1), min(max(v.location.y / g.size.height, 0), 1)) })
            } }.clipShape(RoundedRectangle(cornerRadius: 4)).frame(maxWidth: .infinity).help("見せたい所をクリックします").accessibilityLabel("見せたい所")
    }
}

struct MotionSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    var body: some View {
        Group2("寄り引き") {
            VStack(alignment: .leading, spacing: 7) {
                Chips(options: MotionPreset.allCases.map { ($0, $0.label) }, selected: c.motion) { m in editor.change("寄り引き", merging: false) { $0.motion = m } }
                if c.motion != .none { ValueRow(label: "大きさ", value: editor.bind("寄り引きの大きさ", \.motionAmount, 0.5), range: 0...1, initial: 0.5) }
            }
        }
    }
}

struct AnimationSection: View {
    let isTitle: Bool
    @Environment(Editor.self) private var editor
    var body: some View {
        Group2(isTitle ? "全体の動き" : "出入りの動き", open: !isTitle) {
            VStack(spacing: 4) {
                AnimationRow(label: "出てくる", list: Catalog.animIn, value: editor.bind("出てくる動き", \.animIn, nil))
                AnimationRow(label: "消える", list: Catalog.animIn, value: editor.bind("消える動き", \.animOut, nil))
                AnimationRow(label: "繰り返し", list: Catalog.animLoop.filter { !$0.label.contains("文字") }, value: editor.bind("繰り返しの動き", \.animLoop, nil))
            }
        }
    }
}

struct LengthSection: View {
    @Environment(Editor.self) private var editor
    var body: some View { Group2("長さ") { LengthRow() } }
}
struct LengthRow: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        ValueRow(label: "長さ", value: Binding(get: { editor.project.seconds(editor.selectedClips.first?.duration ?? 1) }, set: { v in let ids = editor.selection; editor.edit("長さ", merging: true) { $0.setDuration(ids, $0.frames(v)) } }), range: 0.1...max(15, editor.project.seconds(editor.selectedClips.first?.duration ?? 1)), initial: 3, style: .seconds)
    }
}

struct TimeSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    var body: some View {
        let kinds = editor.selectedClips.map { editor.project.mediaItem(for: $0)?.kind ?? .photo }
        let isVideo = editor.project.mediaItem(for: c)?.kind == .video && !editor.isAudioSelected
        Group2("時間", isChanged: c.speed != 1 || c.hasTimeCurve || c.isReversed || c.isSmooth) {
            VStack(alignment: .leading, spacing: 7) {
                LengthRow()
                if c.isFrozen { Text("1コマを止めて映しています").font(.system(size: 11)).foregroundStyle(Ink.dim) }
                else if kinds.contains(where: { $0 != .photo }) {
                    if editor.single != nil, let m = editor.project.mediaItem(for: c), m.kind != .photo, !BuiltInAudio.isBuiltIn(m.path), m.duration > c.sourceLength(fps: editor.project.fps) + 0.05 { SlipStrip(c: c, item: m) }
                    ValueRow(label: "速さ", value: Binding(get: { c.speed }, set: { v in let ids = editor.selection; editor.edit("速さ", merging: true) { p in for id in ids { p.setSpeed(id, v) } } }), range: 0.1...8, initial: 1, style: .times)
                    Chips(options: [0.25, 0.5, 1, 1.5, 2, 4].map { ($0, String(format: "%g倍", $0)) }, selected: c.speed) { v in let ids = editor.selection; editor.edit("速さ") { p in for id in ids { p.setSpeed(id, v) } } }
                    if editor.single != nil {
                        Button(c.timeMap == nil ? "時間カーブ・音声付き逆再生…" : "時間カーブを編集…") { editor.tools(.retime) }.buttonStyle(QuietButton(wide:true))
                    }
                    Text(c.timeMap == nil ? "速さの変化":"下の設定で時間カーブを置き換えます").font(.system(size:12)).foregroundStyle(Ink.dim)
                    Chips(options:SpeedCurve.allCases.map { ($0.rawValue,$0.label) },selected:c.timeMap == nil ? c.speedCurve.rawValue:"") { v in
                        editor.change("速さの変化",merging:false) {
                            $0.timeMap = nil;$0.speedCurve = SpeedCurve(rawValue:v) ?? .constant
                        }
                    }
                    if isVideo {
                        Toggle("足りないコマを作ってなめらかに", isOn: editor.bind("なめらかなスロー", \.isSmooth, false)).toggleStyle(.checkbox).font(.system(size: 12))
                        if c.isSmooth, !Refiner.lacksFrames(c, editor.project) { Text("いまの速さではコマが足りています").font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
                        if !editor.selectedClips.contains(where:{ $0.timeMap != nil }) {
                            Toggle("逆再生（音は消えます）", isOn: editor.bind("逆再生", \.isReversed, false)).toggleStyle(.checkbox).font(.system(size: 12))
                        }
                        if editor.single != nil { Button("再生位置のコマで止める") { editor.freeze() }.buttonStyle(QuietButton(wide: true)) }
                    }
                }
            }
        }
    }
}

struct StabilizeSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    var body: some View {
        if editor.project.mediaItem(for: c)?.kind == .video {
            Group2("手ぶれ補正", isChanged: c.stabilization != nil) {
                VStack(alignment: .leading, spacing: 7) {
                    Toggle("手ぶれを抑える", isOn: Binding(get: { c.stabilization != nil }, set: { editor.setStabilized($0) })).toggleStyle(.checkbox).font(.system(size: 12))
                    if c.stabilization != nil {
                        ValueRow(label: "強さ", value: Binding(get: { editor.selectedClips.first?.stabilization?.strength ?? 0.5 }, set: { v in editor.change("手ぶれ補正の強さ") { $0.stabilization?.strength = v } }), range: 0.05...1, initial: 0.5)
                        Text("端が見えないよう、絵を少し拡大します。強くするほど大きくなります").font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

struct ColorSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    private typealias Item = (label: String, path: WritableKeyPath<ColorAdjust, Double>, low: Double)
    private static let basic: [Item] = [("明るさ", \.exposure, -1), ("コントラスト", \.contrast, -1), ("明るい所", \.highlights, -1), ("暗い所", \.shadows, -1), ("鮮やかさ", \.saturation, -1), ("自然な彩度", \.vibrance, -1), ("あたたかさ", \.temperature, -1), ("緑〜桃", \.tint, -1), ("色相", \.hue, -1)]
    private static let texture: [Item] = [("くっきり", \.sharpen, 0), ("光のにじみ", \.bloom, 0), ("色あせ", \.fade, 0), ("周辺減光", \.vignette, -1), ("粒子", \.grain, 0)]
    private static let wheels: [WritableKeyPath<ColorAdjust, Double>] = [\.liftR, \.liftG, \.liftB, \.gammaR, \.gammaG, \.gammaB, \.gainR, \.gainG, \.gainB]
    private func rows(_ list: [Item]) -> some View {
        VStack(spacing: 3) { ForEach(list, id: \.label) { i in ValueRow(label: i.label, value: editor.bind("色の調整", (\Clip.color).appending(path: i.path), 0), range: i.low...1, style: .signed) } }
    }
    private func isChanged(_ list: [WritableKeyPath<ColorAdjust, Double>]) -> Bool { list.contains { c.color[keyPath: $0] != 0 } }
    private func reset(_ list: [WritableKeyPath<ColorAdjust, Double>]) { editor.change("色を戻す", merging: false) { c in for p in list { c.color[keyPath: p] = 0 } } }
    var body: some View {
        Group2("フィルター") {
            VStack(alignment: .leading, spacing: 6) {
                Button(c.gradeGraph.map { "カラーノードを編集　\($0.nodes.count)" } ?? "カラーノード・Log 変換…") { editor.tools(.grade) }.buttonStyle(QuietButton(wide:true))
                HStack(spacing: 6) {
                    Button(Filters.preset(c.filterID)?.label ?? "選ぶ") { editor.tab = .filters; editor.showsFilms = false }.buttonStyle(QuietButton(wide: true))
                    if c.filterID != nil { Button("外す") { editor.change("フィルター", merging: false) { $0.filterID = nil } }.buttonStyle(QuietButton()) }
                }
                if c.filterID != nil {
                    ValueRow(label: "強さ", value: editor.bind("フィルターの強さ", \.filterAmount, 1), range: 0...1.5, initial: 1)
                    if editor.single != nil { Button("メイン全体に同じフィルターをかける") { editor.edit("フィルターをまとめて") { p in p.applyFilter(c.filterID); for x in p.mainTrack?.clips ?? [] { p.update(x.id) { $0.filterAmount = c.filterAmount } } } }.buttonStyle(QuietButton(wide: true)) }
                }
                if let l = c.lutPath {
                    HStack { Text("LUT \(URL(fileURLWithPath: l).deletingPathExtension().lastPathComponent)").font(.system(size: 11)).foregroundStyle(Ink.dim).lineLimit(1); Spacer(); Button("外す") { editor.change("LUT", merging: false) { $0.lutPath = nil } }.buttonStyle(QuietButton()) }
                    ValueRow(label: "LUT の強さ", value: editor.bind("LUT の強さ", \.lutAmount, 1), range: 0...1, initial: 1)
                }
            }
        }
        FilmSection(c: c)
        if editor.selectedClips.contains(where: { editor.project.mediaItem(for: $0) != nil }) { MatchSection(c: c) }
        Group2("色の調整", isChanged: isChanged(Self.basic.map(\.path)), reset: { reset(Self.basic.map(\.path)) }) { rows(Self.basic) }
        CurveSection(c: c)
        BandSection(c: c)
        Group2("質感", open: false, isChanged: isChanged(Self.texture.map(\.path)), reset: { reset(Self.texture.map(\.path)) }) { rows(Self.texture) }
        Group2("影・中間・光の色", open: false, isChanged: isChanged(Self.wheels), reset: { reset(Self.wheels) }) {
            HStack(alignment: .top, spacing: 8) {
                Wheel(label: "影", r: editor.bind("影の色", \.color.liftR, 0), g: editor.bind("影の色", \.color.liftG, 0), b: editor.bind("影の色", \.color.liftB, 0), reach: 0.25)
                Wheel(label: "中間", r: editor.bind("中間の色", \.color.gammaR, 0), g: editor.bind("中間の色", \.color.gammaG, 0), b: editor.bind("中間の色", \.color.gammaB, 0), reach: 0.4)
                Wheel(label: "光", r: editor.bind("光の色", \.color.gainR, 0), g: editor.bind("光の色", \.color.gainG, 0), b: editor.bind("光の色", \.color.gainB, 0), reach: 0.4)
            }.frame(maxWidth: .infinity)
        }
    }
}

/// 色の偏りを円の中の点で決める。中央が偏りなし。
struct Wheel: View {
    let label: String
    @Binding var r: Double
    @Binding var g: Double
    @Binding var b: Double
    let reach: Double
    private static let axes: [Double] = [90, 210, 330].map { $0 * .pi / 180 }
    /// 真上が赤で、時計回りに青、緑（axes と同じ並び）
    private static let ring: [Color] = [0, 300, 240, 180, 120, 60, 0].map { Color(hue: $0 / 360, saturation: 0.85, brightness: 0.95) }
    private var point: CGPoint { let v = [r, g, b]; return CGPoint(x: zip(v, Self.axes).reduce(0) { $0 + $1.0 * cos($1.1) } / reach * 2 / 3, y: -zip(v, Self.axes).reduce(0) { $0 + $1.0 * sin($1.1) } / reach * 2 / 3) }
    var body: some View {
        VStack(spacing: 5) {
            GeometryReader { q in
                let d = q.size.width, p = point
                Circle().fill(AngularGradient(colors: Self.ring, center: .center, startAngle: .degrees(-90), endAngle: .degrees(270))).opacity(0.5)
                    .overlay(Circle().fill(RadialGradient(colors: [Ink.panel, Ink.panel.opacity(0)], center: .center, startRadius: 0, endRadius: d * 0.5)))
                Circle().fill(.white).frame(width: 9, height: 9).position(x: d / 2 + p.x * d / 2, y: d / 2 + p.y * d / 2)
                Circle().fill(.clear).contentShape(Circle()).gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    var x = (v.location.x - d / 2) / (d / 2), y = -(v.location.y - d / 2) / (d / 2); let n = hypot(x, y); if n > 1 { x /= n; y /= n }
                    let c = Self.axes.map { (x * cos($0) + y * sin($0)) * reach }; r = c[0]; g = c[1]; b = c[2]
                }).simultaneousGesture(TapGesture(count: 2).onEnded { r = 0; g = 0; b = 0 })
            }.aspectRatio(1, contentMode: .fit)
            Text(label).font(.system(size: 11)).foregroundStyle(Ink.dim)
        }.help("ダブルクリックで戻す").accessibilityLabel("\(label)の色")
    }
}

struct EffectSection: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        let list = editor.selectedClips.first?.effects ?? []
        Group2("エフェクト", isChanged: !list.isEmpty) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(list) { e in
                    VStack(spacing: 2) {
                        HStack {
                            Toggle(Catalog.effect(e.type)?.label ?? e.type, isOn: bind(e, \.isEnabled)).toggleStyle(.checkbox).font(.system(size: 12, weight: .medium)); Spacer()
                            IconButton(symbol: "chevron.up", name: "先にかける", size: 10, isEnabled: list.first?.id != e.id) { editor.change("エフェクトの順番", merging: false) { c in if let i = c.effects.firstIndex(where: { $0.type == e.type }), i > 0 { c.effects.swapAt(i, i - 1) } } }
                            IconButton(symbol: "trash", name: "このエフェクトを外す", size: 10) { editor.change("エフェクトを外す", merging: false) { $0.effects.removeAll { $0.type == e.type } } }
                        }
                        ValueRow(label: "強さ", value: amount(e), range: 0...1, initial: Catalog.effect(e.type)?.value ?? 0.5, key: key(e))
                        ValueRow(label: "速さ・細かさ", value: bind(e, \.speed), range: 0...1, initial: 0.5)
                        HStack(spacing: 6) {
                            Text("変わり方").font(.system(size: 12)).foregroundStyle(e.isAnimated ? Ink.text : Ink.dim).frame(width: 74, alignment: .leading)
                            Menu(e.isAnimated ? "時間で変わる" : EffectShape.steady.label) {
                                ForEach(EffectShape.allCases, id: \.self) { s in Button(s.label) { shape(e, s) } }
                            }.menuStyle(.button).controlSize(.small).font(.system(size: 12)).accessibilityLabel("強さの変わり方")
                            Spacer(minLength: 0)
                        }.frame(height: 24)
                    }
                }
                Button("エフェクトを足す") { editor.tab = .effects }.buttonStyle(QuietButton(wide: true))
            }
        }
    }
    private func each(_ e: EffectInstance, _ name: String, merging: Bool, _ body: @escaping (inout EffectInstance, Clip, Int) -> Void) {
        let at = editor.playhead
        editor.change(name, merging: merging) { c in if let i = c.effects.firstIndex(where: { $0.type == e.type }) { body(&c.effects[i], c, min(max(0, at - c.start), c.duration)) } }
    }
    private var local: Int { guard let c = editor.selectedClips.first else { return 0 }; return min(max(0, editor.playhead - c.start), c.duration) }
    /// 時間で変わるときは、いまの位置の値を変える
    private func amount(_ e: EffectInstance) -> Binding<Double> {
        Binding(get: { (editor.selectedClips.first?.effects.first { $0.id == e.id } ?? e).amount(atLocal: Double(local)) },
                set: { v in each(e, "エフェクトの調整", merging: true) { x, _, l in if x.isAnimated { x.setKeyframe(at: l, value: v) } else { x.amount = v } } })
    }
    private func key(_ e: EffectInstance) -> ValueRow.KeyState? {
        guard editor.single != nil else { return nil }
        let here = e.keyframes?.contains { $0.time == local } ?? false
        return .init(isOn: e.isAnimated, isHere: here) { each(e, "キーフレーム", merging: false) { x, _, l in if here { x.removeKeyframe(at: l) } else { x.setKeyframe(at: l, value: x.amount(atLocal: Double(l))) } } }
    }
    private func shape(_ e: EffectInstance, _ s: EffectShape) {
        let fps = editor.project.fps
        each(e, "エフェクトの変わり方", merging: false) { x, c, l in x.shape(s, duration: c.duration, fps: fps, at: l) }
    }
    private func bind<T>(_ e: EffectInstance, _ p: WritableKeyPath<EffectInstance, T>) -> Binding<T> { Binding(get: { editor.selectedClips.first?.effects.first { $0.id == e.id }?[keyPath: p] ?? e[keyPath: p] }, set: { v in editor.change("エフェクトの調整") { c in if let i = c.effects.firstIndex(where: { $0.type == e.type }) { c.effects[i][keyPath: p] = v } } }) }
}

struct CutoutSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    var body: some View {
        Group2("くり抜き・合成", open: false, isChanged: c.mask.shape != .none || c.rig.keyer != nil || c.chromaKey.isEnabled || c.removesBackground) {
            VStack(alignment: .leading, spacing: 7) {
                Toggle("人物だけを切り抜く", isOn: editor.bind("人物の切り抜き", \.removesBackground, false)).toggleStyle(.checkbox).font(.system(size: 12))
                Text("形でくり抜く").font(.system(size: 12)).foregroundStyle(Ink.dim)
                Chips(options: MaskSpec.Shape.allCases.map { ($0, $0.label) }, selected: c.mask.shape) { s in editor.change("くり抜き", merging: false) { $0.mask.shape = s } }
                if c.mask.shape != .none {
                    ValueRow(label: "大きさ", value: editor.bind("くり抜き", \.mask.size, 0.7), range: 0.05...2, initial: 0.7)
                    ValueRow(label: "横", value: editor.bind("くり抜き", \.mask.x, 0), range: -0.6...0.6, style: .signed)
                    ValueRow(label: "縦", value: editor.bind("くり抜き", \.mask.y, 0), range: -0.6...0.6, style: .signed)
                    ValueRow(label: "回転", value: editor.bind("くり抜き", \.mask.rotation, 0), range: -180...180, style: .degrees)
                    ValueRow(label: "境目のぼけ", value: editor.bind("くり抜き", \.mask.feather, 0.05), range: 0...0.6, initial: 0.05)
                    Toggle("内と外を逆にする", isOn: editor.bind("くり抜き", \.mask.isInverted, false)).toggleStyle(.checkbox).font(.system(size: 12))
                }
                Button(c.rig.keyer == nil ? "キーイングと色かぶり…":"キーイングを調整…") { editor.tools(.keyer) }.buttonStyle(QuietButton(wide:true))
                Toggle("決まった色を透明にする（グリーンバック）", isOn: editor.bind("色を透明に", \.chromaKey.isEnabled, false)).toggleStyle(.checkbox).font(.system(size: 12))
                if c.chromaKey.isEnabled {
                    ColorRow(label: "消す色", value: editor.bind("色を透明に", \.chromaKey.color, RGBA(0, 0.85, 0.2)))
                    ValueRow(label: "範囲", value: editor.bind("色を透明に", \.chromaKey.tolerance, 0.35), range: 0...1, initial: 0.35)
                    ValueRow(label: "境目", value: editor.bind("色を透明に", \.chromaKey.softness, 0.15), range: 0...0.6, initial: 0.15)
                    ValueRow(label: "色かぶり", value: editor.bind("色を透明に", \.chromaKey.spill, 0.6), range: 0...1, initial: 0.6)
                }
            }
        }
    }
}

struct AudioSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    private func fade(_ p: WritableKeyPath<Clip, Int>) -> Binding<Double> { Binding(get: { editor.project.seconds(editor.selectedClips.first?[keyPath: p] ?? 0) }, set: { v in let f = Int((v * Double(editor.project.fps)).rounded()); editor.change("フェード") { $0[keyPath: p] = min(f, $0.duration) } }) }
    var body: some View {
        if c.audio.role != .music, let m = editor.project.mediaItem(for: c), m.hasAudio, !BuiltInAudio.isBuiltIn(m.path) { VoiceSection(c: c) }
        Group2("音") {
            VStack(alignment: .leading, spacing: 6) {
                if editor.single != nil, let item = editor.project.mediaItem(for: c), item.path.hasPrefix("builtin:pattern/") {
                    Button("パターンを編集…") { editor.openBeat(c.id) }.buttonStyle(QuietButton(wide: true))
                }
                if editor.single != nil, let item = editor.project.mediaItem(for:c), BuiltInAudio.isScore(item.path) {
                    Button("MIDI の音符を編集…") { editor.tools(.midi) }.buttonStyle(QuietButton(wide:true))
                }
                Button("ミキサーを開く") { editor.openMixer() }.buttonStyle(QuietButton(wide: true))
                ValueRow(label: "音量", value: editor.bind(.volume), range: 0...3, initial: 1, key: editor.keyState(.volume))
                Toggle("消音", isOn: editor.bind("消音", \.audio.isMuted, false)).toggleStyle(.checkbox).font(.system(size: 12))
                ValueRow(label: "フェードイン", value: fade(\.audio.fadeIn), range: 0...8, style: .seconds)
                ValueRow(label: "フェードアウト", value: fade(\.audio.fadeOut), range: 0...8, style: .seconds)
                PickRow(label: "種類", value: editor.bind("音の種類", \.audio.role, .original), options: AudioRole.allCases.map { ($0, $0.label) })
                if c.audio.role != .music { Toggle("鳴っている間は BGM を下げる", isOn: editor.bind("BGM を下げる", \.audio.ducksMusic, false)).toggleStyle(.checkbox).font(.system(size: 12)) }
                if let m = editor.project.mediaItem(for: c), let b = m.beatMap {
                    Text("テンポ \(Int(b.bpm.rounded())) BPM").font(.system(size: 12)).foregroundStyle(Ink.dim)
                    HStack(spacing: 6) {
                        Button("拍をマーカーに") { editor.edit("拍のマーカー") { $0.setBeatMarkers(from: c.id) } }.buttonStyle(QuietButton())
                        Button("半拍ずらす") { editor.edit("半拍ずらす") { p in if let i = p.media.firstIndex(where: { $0.id == m.id }) { let h = 30 / b.bpm; p.media[i].beatMap?.beats = b.beats.map { $0 + h } }; if !p.beatFrames.isEmpty { p.setBeatMarkers(from: c.id) } } }.buttonStyle(QuietButton())
                    }
                }
                if editor.single != nil, let m = editor.project.mediaItem(for: c) {
                    if m.kind == .video { Button("音を切り離す") { editor.detachAudio() }.buttonStyle(QuietButton(wide: true)) }
                    if c.audio.role != .music { Button("無音を詰める") { editor.cutSilence() }.buttonStyle(QuietButton(wide: true)); Button("話し声を字幕にする") { editor.transcribe() }.buttonStyle(QuietButton(wide: true)) }
                }
            }
        }
    }
}

struct VoiceSection: View {
    let c: Clip
    @Environment(Editor.self) private var editor
    private func bind(_ p: WritableKeyPath<VoiceCare, Double>) -> Binding<Double> { Binding(get: { (editor.selectedClips.first?.audio.voice ?? VoiceCare())[keyPath: p] }, set: { v in editor.change("声の調整") { $0.audio.voice?[keyPath: p] = v } }) }
    var body: some View {
        Group2("声の聞き取りやすさ", isChanged: c.audio.voice != nil || c.audio.level != nil) {
            VStack(alignment: .leading, spacing: 7) {
                Toggle("声を聞き取りやすくする", isOn: Binding(get: { c.audio.voice != nil }, set: { on in editor.change("声を整える", merging: false) { $0.audio.voice = on ? $0.audio.voice ?? VoiceCare() : nil } })).toggleStyle(.checkbox).font(.system(size: 12))
                if c.audio.voice != nil {
                    ValueRow(label: "雑音を減らす", value: bind(\.noise), range: 0...1, initial: 0.8)
                    ValueRow(label: "声をはっきり", value: bind(\.clarity), range: 0...1, initial: 0.4)
                    if !c.audibleTime { note("この再生設定では、音は鳴りません") }
                    else if c.usesReverseAudio { note("逆向きの区間には声の補正前の音を使います") }
                    else if Refiner.voiceFailed(c, editor.project) { Text("この音は処理できなかったため、元の音のまま鳴らしています").font(.system(size: 11)).foregroundStyle(Ink.warn).fixedSize(horizontal: false, vertical: true) }
                    else { note("声だけを残すので、音楽や波の音も小さくなります。残したいときは「雑音を減らす」を弱めてください") }
                }
                HStack(spacing: 6) {
                    Button(editor.single == nil ? "音量差をそろえる" : "聞きやすい音量にする") { editor.matchLevels(editor.selection) }.buttonStyle(QuietButton(wide: true))
                    if let g = c.audio.level { Text(String(format: "%+.1f dB", 20 * log10(max(0.001, g)))).font(.system(size: 11).monospacedDigit()).foregroundStyle(Ink.dim); Button("外す") { editor.change("音量差の調整を外す", merging: false) { $0.audio.level = nil } }.buttonStyle(QuietButton()) }
                }
            }
        }
    }
    private func note(_ s: String) -> some View { Text(s).font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
}
