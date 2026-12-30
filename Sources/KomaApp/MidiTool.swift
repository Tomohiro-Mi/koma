import AppKit
import KomaCore
import KomaRender
import SwiftUI

struct MidiTool:View {
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @Environment(\.dismiss) private var dismiss
    @State private var d = MidiDesk()
    @State private var opened = false
    @State private var replace = true
    @State private var markers = false
    @State private var origin = 0
    @State private var source:UUID?
    @State private var strength = 1.0
    @State private var swing = 0.0
    @State private var tempo = 120.0
    @State private var num = 4
    @State private var den = 4
    @State private var cc = 7
    @State private var amount = 96
    @State private var removePart = false
    private var busy:Bool { d.job.working || d.recording }
    private var score:MidiScore { d.score }
    private var clock:MidiClock { score.clock }
    private var stepLabel:String { "\(d.page*d.bars*4+1) 〜 \((d.page+1)*d.bars*4) 拍" }
    var body:some View {
        @Bindable var desk = d
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:6) {
                Button("読込…") { draft.proceed { load() } }.buttonStyle(QuietButton()).disabled(busy)
                Button("MIDI 保存…") { save() }.buttonStyle(QuietButton()).disabled(score.count == 0 || busy)
                Button { d.undo(false) } label: { Image(systemName:"arrow.uturn.backward") }.buttonStyle(QuietButton()).disabled(!d.canUndo || busy).help("演奏の編集を取り消す")
                Button { d.undo(true) } label: { Image(systemName:"arrow.uturn.forward") }.buttonStyle(QuietButton()).disabled(!d.canRedo || busy).help("やり直す")
                Spacer()
                Button { d.haltAudio();d.page = 0;d.cursor = 0 } label:{ Image(systemName:"backward.end.fill") }.buttonStyle(QuietButton()).disabled(busy)
                Button(d.playing ? "停止" : "試聴") { if d.playing { d.haltAudio() } else { d.play() } }.buttonStyle(QuietButton(isOn:d.playing)).disabled(busy || score.count == 0)
                Text(String(format:"%.2f / %.2f 秒",clock.time(d.cursor),score.duration)).font(.system(size:11).monospacedDigit())
            }
            HStack {
                Picker("パート",selection:$desk.part) {
                    ForEach(score.parts.indices,id:\.self) { i in Text("\(i+1)  "+score.parts[i].name).tag(i) }
                }.labelsHidden().frame(maxWidth:200).onChange(of:d.part) { _,_ in d.focusPart() }
                Picker("操作",selection:$desk.tab) {
                    Text("音符").tag(0);Text("パート").tag(1);Text("テンポ・操作").tag(2);Text("鍵盤入力").tag(3)
                }.labelsHidden().pickerStyle(.segmented)
            }.disabled(busy)
            Group {
                if d.tab == 0 { roll }
                else if d.tab == 1 { voice }
                else if d.tab == 2 { clockView }
                else { capture }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            ToolStatus(d.job)
            HStack {
                Text("\(score.parts.count) パート  ·  \(score.count) 音").font(.caption).foregroundStyle(Ink.dim)
                Spacer()
                if source != nil { Toggle("選択中を更新",isOn:$replace) }
                Toggle("拍マーカーを置換",isOn:$markers)
                Button(source != nil && replace ? "変更を反映" : "演奏を配置") { install() }.buttonStyle(MarkButton()).disabled(busy || score.audible.isEmpty)
            }.toggleStyle(.checkbox)
        }
        .onAppear {
            guard !opened else { return }
            opened = true;origin = editor.playhead
            if let c = editor.single,let m = editor.project.mediaItem(for:c) {
                if let s = BuiltInAudio.score(in:m.path) { d.use(s,original:true);source = c.id;origin = c.start }
                else if let beat = BuiltInAudio.pattern(in:m.path),let midi = try? MidiScore.read(beat.midi()) {
                    d.use(midi.score,original:true)
                    d.job.status = "ビートを音符に変換しました。元のビートは残して新しい音を置きます。"
                } else { d.use(MidiScore(),original:true) }
            } else { d.use(MidiScore(),original:true) }
            draft.label = "MIDI の編集"
            draft.dirty = false
        }
        .onChange(of:d.score) { _,_ in draft.dirty = d.changed || d.recording }
        .onChange(of:d.recording) { _,_ in draft.dirty = d.changed || d.recording }
        .onDisappear { d.stop() }
    }
    private var roll:some View {
        @Bindable var desk = d
        return VStack(alignment:.leading,spacing:6) {
            HStack(spacing:6) {
                Button { d.page = max(0,d.page-1);d.cursor = d.ticks.lowerBound } label:{ Image(systemName:"chevron.left") }.buttonStyle(QuietButton()).disabled(d.page == 0)
                Text(stepLabel).monospacedDigit().font(.caption)
                Button { d.page += 1;d.cursor = d.ticks.lowerBound } label:{ Image(systemName:"chevron.right") }.buttonStyle(QuietButton()).disabled(d.ticks.upperBound >= MidiScore.maxTick)
                Picker("幅",selection:$desk.bars) { ForEach([1,2,4,8],id:\.self) { Text("\($0*4)拍").tag($0) } }
                    .labelsHidden().frame(width:76).onChange(of:d.bars) { _,_ in d.page=d.cursor/d.span }
                grid
                Spacer()
                Button("−12") { d.low = max(0,d.low-12) }.buttonStyle(QuietButton())
                Button("＋12") { d.low = min(112,d.low+12) }.buttonStyle(QuietButton())
                Button("複数") { d.extend.toggle();d.erase=false }.buttonStyle(QuietButton(isOn:d.extend))
                Button("消す") { d.erase.toggle();d.extend=false }.buttonStyle(QuietButton(isOn:d.erase))
            }
            MidiGrid(desk:d).frame(minHeight:145,maxHeight:.infinity)
            HStack(spacing:8) {
                let n = d.selectedNote
                Text(n.map { "\(BeatPattern.pitchName($0.key))   × \(d.selected.count)" } ?? "次の音").frame(width:66,alignment:.leading)
                Text("強さ").font(.caption)
                let speed = Binding<Int>(get:{ d.selectedNote?.velocity ?? d.velocity },set:{ i in
                    d.velocity = i.clamped(to:1...127)
                    if !d.selected.isEmpty { d.updateNotes("vel") { $0.velocity=d.velocity } }
                })
                Slider(value:Binding(get:{ Double(speed.wrappedValue) },set:{ speed.wrappedValue = Int($0) }),in:1...127,step:1)
                TextField("強さ",value:speed,format:.number).frame(width:42)
                if let n {
                    TextField("開始",value:Binding(get:{ d.selectedNote?.tick ?? n.tick },set:{ val in
                        d.revise("time") { $0.move(d.selected,ticks:val.clamped(to:0...MidiScore.maxTick)-n.tick,keys:0) }
                    }),format:.number.grouping(.never)).frame(width:62).help("開始 tick")
                    TextField("長さ",value:Binding(get:{ d.selectedNote?.length ?? n.length },set:{ val in
                        d.updateNotes("length") { $0.length = val.clamped(to:1...max(1,MidiScore.maxTick-$0.tick)) }
                    }),format:.number.grouping(.never)).frame(width:62).help("長さ tick")
                    Button("複製") { d.duplicateNotes() }.buttonStyle(QuietButton())
                    Button("削除") { d.removeSelected() }.buttonStyle(QuietButton())
                } else { Stepper("長さ \(d.newLength) マス",value:$desk.newLength,in:1...64) }
            }
            Text("空欄をドラッグして追加。音を移動、右端で伸縮。上の目盛りで再生位置を指定します。").font(.system(size:11)).foregroundStyle(Ink.dim)
        }.disabled(busy)
    }
    private var grid:some View {
        Picker("グリッド",selection:Binding(get:{d.steps},set:{ d.steps = $0 })) {
            ForEach([1,2,3,4,6,8,12,16],id:\.self) { n in Text([3,6,12].contains(n) ? "\(n) 連" : "1/\(n*4)").tag(n) }
        }.labelsHidden().frame(width:80)
    }
    private var voice:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                ToolBlock("パートと音色") {
                    HStack {
                        TextField("パート名",text:Binding(get:{d.track.name},set:{ v in d.revise("name") { $0.name = String(v.prefix(100)) } }))
                        Button("追加") { addPart(false) }.buttonStyle(QuietButton()).disabled(score.parts.count >= 256)
                        Button("ドラム") { addPart(true) }.buttonStyle(QuietButton()).disabled(score.parts.count >= 256)
                        Button("削除") { removePart = true }.buttonStyle(QuietButton()).disabled(score.parts.count == 1)
                    }
                    HStack {
                        Picker("音色",selection:Binding(get:{d.track.instrument},set:{ sound in d.revise { $0.instrument = sound } })) {
                            Text("自動（\(d.track.sound(60).label)）").tag(BeatPattern.Sound?.none)
                            ForEach(BeatPattern.Sound.allCases,id:\.self) { sound in Text(sound.label).tag(Optional(sound)) }
                        }
                        Stepper("Ch \(d.track.channel+1)",value:Binding(get:{d.track.channel},set:{ v in d.revise("channel") { $0.channel = v } }),in:0...15)
                        Button("消音") { d.revise { $0.muted.toggle() } }.buttonStyle(QuietButton(isOn:d.track.muted))
                        Button("ソロ") { d.revise { $0.solo.toggle() } }.buttonStyle(QuietButton(isOn:d.track.solo))
                    }
                    HStack {
                        StudioSlider("音量",d.controls("level",\.level),0...2,percent:true)
                        StudioSlider("左右",d.controls("pan",\.pan),-1...1)
                    }
                    ToolHint("試聴と配置は内蔵音源を使います。自動で Ch 10 はドラム。MIDI 保存では消音中も含めて全パートを書きます。")
                }
                ToolBlock("タイミングを整える") {
                    HStack {
                        grid
                        StudioSlider("強さ",$strength,0...1,percent:true)
                        StudioSlider("スイング",$swing,-0.49...0.49,percent:true)
                    }
                    HStack {
                        Button(d.selected.isEmpty ? "このパートを補正" : "選択音を補正") {
                            d.revise { $0.quantize(d.selected,step:d.quantum,strength:strength,swing:swing) }
                        }.buttonStyle(QuietButton())
                        ForEach([-12,-1,1,12],id:\.self) { n in Button("\(n > 0 ? "+" : "")\(n) 半音") {
                            d.revise { t in t.move(d.selected.isEmpty ? Set(t.notes.map(\.id)) : d.selected,ticks:0,keys:n) }
                        }.buttonStyle(QuietButton()) }
                    }
                }
            }
        }.disabled(busy)
        .confirmationDialog("このパートの音を削除しますか？",isPresented:$removePart) {
            Button("削除",role:.destructive) {
                let i = d.part;d.part = 0
                d.edit { $0.parts.remove(at:i) };d.focusPart()
            }
        }
    }


    private var time:Binding<Int> {
        Binding(get:{ d.cursor },set:{ t in d.cursor=t.clamped(to:0...(MidiScore.maxTick-1));d.page=d.cursor/d.span })
    }
    private var clockView:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                ToolBlock("時刻  ·  四分音符 \(score.division) tick") {
                    HStack {
                        TextField("位置",value:time,format:.number.grouping(.never)).frame(width:88)
                        Stepper("tick",value:time,in:0...MidiScore.maxTick-1,step:d.quantum)
                        Spacer()
                        Button("この位置を曲の終わりに") {
                            d.edit { $0.length = d.cursor }
                        }.buttonStyle(QuietButton()).help("最後の音より前には短くしません")
                        Button("I / O の尺に合わせる") { fit() }.buttonStyle(QuietButton()).disabled(editor.cutRange == nil)
                    }
                    HStack {
                        StudioSlider("BPM",$tempo,20...360,step:0.1)
                        Button("テンポを指定") { d.edit { $0.tempo(tick:d.cursor,bpm:tempo) } }.buttonStyle(QuietButton())
                        Stepper("\(num)",value:$num,in:1...32)
                        Picker("/",selection:$den) { ForEach([1,2,4,8,16,32],id:\.self) { Text("\($0)").tag($0) } }.frame(width:72)
                        Button("拍子を指定") { d.edit { $0.meter(tick:d.cursor,numerator:num,denominator:den) } }.buttonStyle(QuietButton())
                    }
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(score.tempos) { t in
                                event("♩ \(String(format:"%.1f",t.bpm))",t.tick) {
                                    time.wrappedValue = t.tick; tempo = t.bpm
                                } remove: { d.edit { s in s.tempos.removeAll { $0.tick == t.tick } } }
                            }
                            ForEach(score.meters) { m in
                                event("\(m.numerator)/\(m.denominator)",m.tick) {
                                    time.wrappedValue=m.tick;num=m.numerator;den=m.denominator
                                } remove: { d.edit { s in s.meters.removeAll { $0.tick == m.tick } } }
                            }
                        }
                    }
                }
                ToolBlock("コントローラー　\(d.track.name)") {
                    HStack {
                        Picker("種類",selection:$cc) {
                            Text("音量 CC7").tag(7);Text("左右 CC10").tag(10)
                            Text("強弱 CC11").tag(11);Text("ペダル CC64").tag(64)
                            Text("揺れ CC1").tag(1);Text("ベンド").tag(128)
                            Text("プログラム").tag(129)
                        }.frame(width:186).onChange(of:cc) { _,v in amount = v == 128 ? 8192 : (v == 10 ? 64 : 96) }
                        let top = cc == 128 ? 16383 : 127
                        Slider(value:Binding(get:{ Double(amount) },set:{ amount = Int($0) }),in:0...Double(top),step:1)
                        TextField("値",value:$amount,format:.number.grouping(.never)).frame(width:66)
                        Button("指定") { d.revise { $0.upsert(.init(d.cursor,cc,amount.clamped(to:0...top))) } }.buttonStyle(QuietButton())
                    }
                    let controls = d.track.controls.filter { $0.number == cc }
                    if controls.isEmpty { ToolHint("上の位置で値を変更します。ペダルは 64 以上でオン、ベンドの中央は 8192 です。") }
                    else {
                        ScrollView(.horizontal) {
                            LazyHStack {
                                ForEach(controls.indices,id:\.self) { i in
                                    let c = controls[i]
                                    event("\(c.value)",c.tick,required:false) {
                                        time.wrappedValue = c.tick;amount = c.value
                                    } remove: { d.revise { t in t.controls.removeAll { $0 == c } } }
                                }
                            }
                        }
                    }
                }
            }
        }.disabled(busy)
    }
    private func event(_ title:String,_ tick:Int,required:Bool = true,select:@escaping ()->Void,remove:@escaping ()->Void) -> some View {
        HStack(spacing:4) {
            Button("\(title)  ·  \(tick)",action:select).buttonStyle(.plain)
            if !required || tick > 0 { Button(action:remove) { Image(systemName:"xmark.circle") }.buttonStyle(.plain) }
        }.monospacedDigit().font(.system(size:12)).padding(7).background(tick == d.cursor ? Ink.mark.opacity(0.2) : Ink.raised,in:RoundedRectangle(cornerRadius:6))
    }
    private var capture:some View {
        @Bindable var desk = d
        return ScrollView {
            VStack(alignment:.leading,spacing:12) {
                ToolBlock("MIDI キーボードをこのパートに記録") {
                    HStack {
                        Picker("入力",selection:$desk.input) {
                            if d.inputs.isEmpty { Text("入力なし").tag(UInt32(0)) }
                            ForEach(d.inputs) { Text($0.name).tag($0.id) }
                        }.disabled(d.recording)
                        Button("再取得") { d.scan() }.buttonStyle(QuietButton()).disabled(d.recording)
                        Button(d.recording ? "録音を止める" : "録音を開始") { d.record() }
                            .buttonStyle(MarkButton()).disabled(d.inputs.isEmpty || d.job.working)
                    }
                    HStack {
                        TextField("位置",value:time,format:.number.grouping(.never)).frame(width:100)
                        Text("tick から").foregroundStyle(Ink.dim)
                        Spacer()
                        Toggle("グリッドに合わせる",isOn:$desk.autoGrid)
                        grid
                    }.disabled(d.recording)
                    ToolHint("入力機器から届く音符と操作を現在のパートに追加します。外部機器への送信やマイク録音は行いません。")
                }
                ToolBlock("画面の鍵盤でステップ入力") {
                    HStack {
                        Button("−12") { d.low=max(0,d.low-12) }.buttonStyle(QuietButton())
                        Text(BeatPattern.pitchName(d.low)).monospacedDigit()
                        Button("＋12") { d.low=min(112,d.low+12) }.buttonStyle(QuietButton())
                        Spacer()
                        Stepper("長さ \(d.newLength) マス",value:$desk.newLength,in:1...64)
                    }
                    HStack(spacing:2) {
                        ForEach(0..<16,id:\.self) { k in
                            let key = d.low+k
                            let black = [1,3,6,8,10].contains(key%12)
                            Button {
                                let n = d.newLength*d.quantum
                                d.add(at:d.cursor,key:key,length:n);time.wrappedValue=d.cursor+n
                            } label: {
                                Text(BeatPattern.pitchName(key)).font(.system(size:10)).frame(maxWidth:.infinity,minHeight:62)
                                    .foregroundStyle(black ? Ink.text : Ink.canvas)
                                    .background(black ? Ink.canvas : Ink.text,in:RoundedRectangle(cornerRadius:4))
                            }.buttonStyle(.plain)
                        }
                    }
                }.disabled(busy)
            }
        }.onAppear { if !d.recording { d.scan() } }
    }
    private func load() {
        guard let url = ToolFile.choose(["mid","midi","smf"]) else { draft.dirty=d.changed; return }
        d.haltAudio()
        d.job.run("MIDI を読み込んでいます") { _ in
            let imported = try await Task.detached(priority:.userInitiated) {
                let bytes = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
                guard bytes <= 64*1024*1024 else { throw StudioError("MIDI は 64 MB 以内にしてください。") }
                return try MidiScore.read(Data(contentsOf:url))
            }.value
            try Task.checkCancellation()
            var v = imported.score
            if v.name == "MIDI" { v.name = url.deletingPathExtension().lastPathComponent }
            d.edit { $0 = v }; d.part = v.parts.firstIndex { !$0.notes.isEmpty } ?? 0
            d.focusPart();replace=false;d.tab=0;tempo=v.tempos.first?.bpm ?? 120
            return imported.notes.joined(separator:"\n")
        }
    }
    private func save() {
        d.job.perform { try ToolFile.save(score.standardMidi(),score.name,"mid") ?? "" }
    }
    private func fit() {
        guard let r = editor.cutRange else { return }
        d.job.perform {
            var v = score
            try v.fit(to:editor.project.seconds(r.count))
            d.edit { $0 = v }
            origin=r.lowerBound;replace=false
            return "テンポ比を保って I / O に合わせました。I の位置から新しく配置します。"
        }
    }
    private func addPart(_ drum:Bool) {
        let channels = Set(score.parts.map(\.channel))
        let n = drum ? 9 : ((0..<16).first { $0 != 9 && !channels.contains($0) } ?? 0)
        d.edit { $0.parts.append(.init(name:drum ? "ドラム" : "パート \(score.parts.count+1)",channel:n)) }
        d.part=score.parts.count-1;d.tab=0
    }
    private func install() {
        d.stop()
        do {
            var id:UUID?
            try editor.apply("MIDI の演奏を配置") { p in
                id = try p.installScore(score,at:origin,replacing:replace ? source : nil,markers:markers)
            }
            if let id {
                editor.selection = [id];editor.tab = .audio;editor.playback.seek(editor.project.clip(id)?.start ?? origin)
                draft.dirty = false
                dismiss()
            }
        } catch { d.job.failure = error.localizedDescription }
    }
}

