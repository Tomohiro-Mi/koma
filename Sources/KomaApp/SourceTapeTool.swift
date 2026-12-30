import SwiftUI
import KomaCore
import KomaRender

struct SourceTapeTool:View {
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var job = ToolTask()
    @State private var scope = SourceReel.Scope.all
    @State private var bin = ""
    @State private var search = ""
    @State private var order = 0
    @State private var useShelf = true
    @State private var tape:SourceReel?
    @State private var player:Playback?
    @State private var media = [UUID:MediaItem]()
    @State private var bins = [String]()
    @State private var marks = CutSelection()
    @State private var program = CutSelection()
    @State private var target = 0
    @State private var duration = 0
    @State private var basket = [SourceReel.Slice]()
    @State private var listOpen = false
    @State private var logOpen = false
    @State private var logName = ""
    @State private var mode = SourceEdit.insert
    @State private var patch = SourcePatch(video:nil)
    @State private var patchWasChosen = false
    @State private var initialized = false
    @State private var revision = 0
    @State private var showAfter = false
    @State private var preview:Project?
    @State private var audition:Range<Int>?
    @State private var waiting = false
    @FocusState private var isActive:Bool
    private var p:Project { editor.project }
    private var logged:Range<Int>? { program.range(duration:duration) }
    private var selection:Range<Int>? {
        guard let tape,let player else { return nil }
        if let r = marks.range(duration:tape.duration) { return r }
        return tape.index(at:player.frame).map { tape.slices[$0].range }
    }
    private var source:[SourceReel.Slice] {
        if !basket.isEmpty { return basket }
        guard let tape,let selection else { return [] }
        return tape.selects(selection)
    }
    private var total:Int {
        basket.isEmpty ? selection?.count ?? 0:basket.reduce(0) { $0+$1.frames }
    }
    private var address:String { [bin,scope.rawValue,String(order),search,String(useShelf)].joined(separator:"\u{0}") }
    private func tc(_ f:Int) -> String { Timecode.smpte(f,fps:p.fps) }
    private func ptc(_ f:Int) -> String { tc((p.settings.timecodeOffset ?? 0)+f) }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:9) {
                filters.disabled(job.working)
                HStack(alignment:.top,spacing:10) {
                    sourceMonitor.frame(maxWidth:.infinity)
                    programMonitor.frame(maxWidth:.infinity)
                }
                if let tape,let player,tape.duration > 0 {
                    ReelStrip(tape:tape,media:media,player:player,marks:$marks) { isActive = true }
                        .frame(height:42)
                        .overlay(RoundedRectangle(cornerRadius:4).strokeBorder(isActive ? Ink.mark.opacity(0.7):.clear))
                        .focusable().focused($isActive).focusEffectDisabled()
                        .onKeyPress(phases:[.down,.repeat],action:key)
                    controls(tape,player)
                } else {
                    ToolHint(waiting ? "素材テープを準備しています…":"条件に合う素材がありません。ビンや検索、記録区間などの条件をご確認ください。")
                }
                patchControls.disabled(job.working)
                commitControls
                if job.working || !job.status.isEmpty || !job.failure.isEmpty { ToolStatus(job) }
                ToolHint("素材の帯をクリックすると Space・J K L・I O・← → が使えます。範囲未指定では現在のカットが対象です。")
            }.padding(.trailing,2)
        }
        .onAppear {
            let items = p.media
            media = Dictionary(items.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
            bins = Array(Set(items.compactMap(\.bin).filter { !$0.isEmpty })).sorted()
            patch.video = p.videoTracks.first(where:{ !$0.isHidden && !$0.isLocked })?.id
            program = editor.markedTime;duration = p.duration
            target = editor.cutRange?.lowerBound ?? min(duration,editor.playhead)
            draft.label = "下見から選んだカット"
        }
        .task(id:address) {
            waiting = true
            if tape != nil {
                player?.pause()
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            }
            build();waiting = false;initialized = true
        }
        .onChange(of:basket) { draft.dirty = !basket.isEmpty;cancelPreview() }
        .onChange(of:marks) { cancelPreview() }
        .onChange(of:player?.isPlaying) { if player?.isPlaying == true { cancelPreview() } }
        .onChange(of:player?.frame) {
            if showAfter,basket.isEmpty,marks == CutSelection() { cancelPreview() }
        }
        .onChange(of:patch) { if initialized { patchWasChosen = true };cancelPreview() }
        .onChange(of:target) { cancelPreview() }
        .onChange(of:program) { cancelPreview() }
        .onChange(of:mode) { cancelPreview() }
        .onDisappear { player?.dispose();player = nil;job.cancel() }
    }

    private var filters:some View {
        HStack(spacing:7) {
            if editor.reelIDs != nil {
                Toggle("棚の選択",isOn:$useShelf).toggleStyle(.checkbox).help("素材棚の選択と並び順を引き継ぎます")
            }
            Picker("ビン",selection:$bin) {
                Text("全ビン").tag("")
                ForEach(bins,id:\.self) { Text($0).tag($0) }
            }.labelsHidden().frame(width:editor.reelIDs == nil ? 129:103)
            Picker("素材",selection:$scope) {
                ForEach(SourceReel.Scope.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width:128)
            TextField("素材名・タグ・台帳を検索",text:$search)
            Picker("順番",selection:$order) {
                Text(editor.reelIDs != nil && useShelf ? "棚の順":"登録順").tag(0);Text("名前順").tag(1);Text("撮影順").tag(2)
            }.labelsHidden().frame(width:104)
            Text("\(tape?.slices.count ?? 0) 区間").foregroundStyle(Ink.dim).monospacedDigit()
        }.lineLimit(1)
    }
    @ViewBuilder private var sourceMonitor:some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:6) {
                Text("素材").fontWeight(.semibold).foregroundStyle(Ink.mark)
                if let player,let tape,let n = tape.index(at:player.frame) {
                    let s = tape.slices[n]
                    Text(s.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:2)
                    let a = media[s.media]?.kind == .photo ? 0:p.frames(s.first)
                    Text(tc(a+player.frame-s.start)).monospacedDigit()
                }
            }.frame(height:19)
            ZStack {
                Color.black
                if let player {
                    PlayerSurface(player:player.player)
                    if let tape,let i = tape.index(at:player.frame),let item = media[tape.slices[i].media],item.kind == .audio {
                        SourceStrip(item:item).frame(height:66).padding(16)
                    }
                    if let status = player.status { Text(status).font(.caption).padding(4).background(.black.opacity(0.66)) }
                }
            }.frame(height:159).clipShape(RoundedRectangle(cornerRadius:6))
                .onTapGesture { isActive = true;player?.toggle() }
            if let player,let tape,tape.duration > 0 {
                HStack(spacing:6) {
                    IconButton(symbol:"backward.end.fill",name:"前の素材") { jump(-1) }
                    IconButton(symbol:player.isPlaying ? "pause.fill":"play.fill",name:"再生・一時停止") { isActive = true;player.toggle() }
                    IconButton(symbol:"forward.end.fill",name:"次の素材") { jump(1) }
                    Text(tc(player.frame)+" / "+tc(tape.duration)).font(.caption.monospacedDigit())
                    Spacer(minLength:2)
                    Button("I") { mark(true) }.help("素材の始点")
                    Button("O") { mark(false) }.help("素材の終点を含める")
                    IconButton(symbol:"xmark",name:"指定を解除") { marks = CutSelection() }
                }.buttonStyle(QuietButton()).frame(height:25)
            }
        }
    }
    private var programMonitor:some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:6) {
                Text(showAfter ? "編集後の試写":"本編").fontWeight(.semibold).foregroundStyle(showAfter ? Ink.mark:Ink.text)
                Spacer()
                if let r = logged {
                    Text(ptc(r.lowerBound)+" – "+ptc(r.upperBound-1)).font(.caption.monospacedDigit())
                }
                Text(ptc(target)).monospacedDigit()
            }.frame(height:19)
            Group {
                if let preview,showAfter {
                    DraftPreview(project:preview,frame:audition?.lowerBound ?? target,pixels:658,version:revision,range:audition,onActive:{ running in if running { player?.pause() } })
                } else if target < duration {
                    ToolStill(project:p,frame:target,pixels:658,version:revision)
                } else {
                    ZStack { Color.black;Text(duration == 0 ? "空のシーケンス":"本編の末尾").foregroundStyle(Ink.dim) }
                        .clipShape(RoundedRectangle(cornerRadius:6))
                }
            }.frame(height:159)
            HStack(spacing:6) {
                Slider(value:Binding(get:{Double(target)},set:{ target = Int($0.rounded()) }),in:0...Double(max(1,duration)),step:1).disabled(duration == 0)
                Stepper("コマ",value:$target,in:0...duration).labelsHidden()
                Button("末尾") { target = duration;mode = .insert }
                Button("I") { program.markIn(min(target,max(0,duration-1))) }.help("本編の始点")
                Button("O") { program.markOut(min(target,max(0,duration-1)));mode = .fit }.help("本編の終点とフィットを指定")
                IconButton(symbol:"xmark",name:"本編の指定を解除") { program = CutSelection();if mode == .fit { mode = .overwrite } }
            }.buttonStyle(QuietButton()).frame(height:25)
        }
    }

    private func controls(_ tape:SourceReel,_ player:Playback) -> some View {
        HStack(spacing:7) {
            if let r = selection {
                Button { isActive = true;player.audition(r) } label:{
                    Image(systemName:"play.rectangle")
                }.help("範囲を再生")
                Text(tc(r.lowerBound)+" – "+tc(r.upperBound-1)).monospacedDigit().font(.system(size:12))
            }
            Spacer()
            Button("台帳に記録") { logOpen = true }
                .popover(isPresented:$logOpen) {
                    VStack(alignment:.leading,spacing:12) {
                        Text("選んだ範囲を各素材の台帳に記録").fontWeight(.semibold)
                        TextField("区間名（省略で素材名）",text:$logName)
                        HStack {
                            Text("写真は除外").foregroundStyle(Ink.dim)
                            Spacer()
                            Button("記録する") { saveLog() }.buttonStyle(MarkButton())
                        }
                    }.padding(16).frame(width:300)
                }
            Button("＋ 選び置く") {
                if let selection {
                    let extra = tape.selects(selection)
                    if basket.count+extra.count > 160000 { job.failure = "選択する数を減らしてください。";return }
                    basket += extra;marks = CutSelection()
                    if selection.upperBound < tape.duration { seek(selection.upperBound) }
                }
            }.help("順番に複数の範囲を選び、まとめて本編へ配置")
            if !basket.isEmpty {
                Button("選択 \(basket.count) 件") { listOpen = true }
                    .foregroundStyle(Ink.mark)
                    .popover(isPresented:$listOpen) { ReelBasket(list:$basket,fps:p.fps,media:media) }
                IconButton(symbol:"xmark.circle",name:"選び置きを解除") { basket = [] }
            }
        }.buttonStyle(QuietButton())
    }
    private var patchControls:some View {
        HStack(spacing:9) {
            Text("映像").fontWeight(.medium)
            Picker("映像の出力先",selection:$patch.video) {
                Text("使わない").tag(Optional<UUID>.none)
                ForEach(p.videoTracks) { t in Text(t.name).tag(Optional(t.id)).disabled(t.isLocked || t.isHidden) }
            }.labelsHidden().frame(width:119)
            Toggle("音声",isOn:$patch.sound)
            if patch.sound {
                Picker("音声の出力先",selection:$patch.audio) {
                    Text("映像と一緒").tag(Optional<UUID>.none)
                    ForEach(p.audioTracks) { t in Text(t.name).tag(Optional(t.id)).disabled(t.isLocked || t.isHidden) }
                }.labelsHidden().frame(width:125)
                Stepper("音源 \(patch.stream+1)",value:$patch.stream,in:0...4095)
                    .monospacedDigit().help("ファイル内の音声トラック番号を指定")
                if patch.audio != nil && patch.video != nil {
                    Toggle("リンク",isOn:$patch.link)
                }
            }
            Spacer(minLength:1)
            if mode == .insert { Toggle("同期挿入",isOn:$patch.sync).help("固定以外の全トラックとマーカーをずらす") }
        }.toggleStyle(.checkbox).lineLimit(1)
    }
    private var commitControls:some View {
        HStack(spacing:8) {
            Picker("配置",selection:$mode) {
                ForEach(SourceEdit.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).frame(width:264)
            let frames = mode == .fit ? logged?.count ?? 0:total
            Text(mode == .fit && frames == 0 ? "本編 I O を指定":(basket.isEmpty ? "尺 ":"まとめて ")+tc(frames))
                .monospacedDigit().foregroundStyle(Ink.dim).lineLimit(1)
            Spacer(minLength:2)
            Button(showAfter ? "本編に戻る":"結果を見る") {
                if showAfter { cancelPreview() } else { write(preflight:true) }
            }.buttonStyle(QuietButton())
            Button("本編に反映") { write(preflight:false) }.buttonStyle(MarkButton())
                .disabled(mode == .fit && logged == nil)
        }.disabled(total == 0 || waiting || job.working)
    }

    private func build() {
        player?.dispose();player = nil;tape = nil;marks = CutSelection();cancelPreview()
        let first = useShelf ? editor.reelIDs:nil
        let all = p.media
        let bag = Dictionary(all.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        let pool = first.map { ids in ids.compactMap { bag[$0] } } ?? all
        let items = pool.filter { item in
            !item.isStacked && !BuiltInAudio.isBuiltIn(item.path) && (bin.isEmpty || item.bin == bin) &&
            (search.isEmpty || item.matches(search))
        }
        var sorted = items
        if order == 1 { sorted.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        if order == 2 { sorted.sort { ($0.createdAt ?? .distantFuture) < ($1.createdAt ?? .distantFuture) } }
        do {
            let t = try SourceReel(sorted,fps:p.fps,scope:scope);tape = t
            guard !t.slices.isEmpty else { return }
            if player == nil && patch.audio == nil && patch.sound && !patchWasChosen &&
                t.slices.contains(where:{ bag[$0.media]?.kind == .audio }) {
                patch.audio = p.audioTracks.first(where:{ !$0.isLocked && !$0.isHidden })?.id
            }
            let view = Playback()
            view.player.isMuted = editor.playback.player.isMuted
            #if DEBUG
            if TestDriver.shared != nil { view.player.isMuted = true }
            #endif
            view.show(t.timeline(p));view.seek(0);player = view
        } catch { job.failure = error.localizedDescription }
    }
    private func cancelPreview() { showAfter = false;preview = nil;audition = nil }
    private func seek(_ f:Int) {
        guard let tape,tape.duration > 0 else { return }
        isActive = true;player?.pause();player?.seek(f.clamped(to:0...(tape.duration-1)))
        if marks.start == nil && marks.last == nil && basket.isEmpty { cancelPreview() }
    }
    private func jump(_ step:Int) {
        guard let tape,let player,let i = tape.index(at:player.frame) else { return }
        let current = tape.slices[i]
        if step < 0 && player.frame != current.start { seek(current.start) }
        else if tape.slices.indices.contains(i+step) { seek(tape.slices[i+step].start) }
        else { seek(step < 0 ? 0:tape.duration-1) }
    }
    private func mark(_ head:Bool) {
        isActive = true
        if head { marks.markIn(player?.frame ?? 0) } else { marks.markOut(player?.frame ?? 0) }
    }
    private func key(_ e:KeyPress) -> KeyPress.Result {
        guard let player,e.modifiers.intersection([.command,.control,.option]).isEmpty else { return .ignored }
        let n = e.modifiers.contains(.shift) ? 10:1
        switch e.key {
        case .space: if e.phase == .down { player.toggle() }
        case .leftArrow:seek(player.frame-n)
        case .rightArrow:seek(player.frame+n)
        case .upArrow:jump(-1)
        case .downArrow:jump(1)
        default:
            guard e.phase == .down else { return .ignored }
            switch e.characters.lowercased() {
            case "i":mark(true)
            case "o":mark(false)
            case "x":if let tape,let i = tape.index(at:player.frame) { marks.set(tape.slices[i].range) }
            case "k":player.pause()
            case "j":player.transport(player.shuttle < 0 ? max(-16,player.shuttle*2):-1)
            case "l":player.transport(player.shuttle > 0 ? min(16,player.shuttle*2):1)
            default:return .ignored
            }
        }
        return .handled
    }
    private func saveLog() {
        guard let tape,let selection else { return }
        logOpen = false
        job.perform {
            let cuts = tape.selects(selection)
            try editor.apply("下見の区間を記録") { try $0.logSelects(cuts,name:logName) }
            logName = ""
            return "選択範囲を素材台帳に記録しました。"
        }
    }
    private func write(preflight:Bool) {
        let parts = source,project = p,patch = patch,mode = mode,fit = logged,at = target
        player?.pause()
        job.run("配置を確認中…") { progress in
            if patch.sound && patch.stream > 0 {
                let ids = Set(parts.map(\.media))
                let items = project.media.filter { ids.contains($0.id) && $0.hasAudio }
                for (i,m) in items.enumerated() {
                    try Task.checkCancellation()
                    guard let entry = await AssetStore.shared.load(m.path),entry.streams.indices.contains(patch.stream) else {
                        throw StudioError("「\(m.name)」に音源 \(patch.stream+1) がありません。")
                    }
                    progress(Double(i+1)/Double(items.count))
                }
            }
            let result = try patch.edit(parts,at:at,in:project,mode:mode,fit:fit)
            try Task.checkCancellation()
            guard project == p else { throw StudioError("内容が変わりました。もう一度配置してください。") }
            revision += 1
            if preflight {
                preview = result.project;showAfter = true
                audition = max(0,result.range.lowerBound-p.fps.base)..<min(result.project.duration,result.range.upperBound+p.fps.base)
                return "右で配置結果を試写できます。本編への反映前です。"
            }
            try editor.apply("素材テープから\(mode.rawValue)") { $0 = result.project }
            editor.selection = result.ids;editor.clearRange()
            editor.playback.seek(result.range.upperBound)
            target = result.range.upperBound;duration = result.project.duration
            basket = [];marks = CutSelection();program = CutSelection();cancelPreview()
            draft.dirty = false
            return "\(parts.count) 区間を \(ptc(result.range.lowerBound)) から \(mode.rawValue)しました。"
        }
    }
}
