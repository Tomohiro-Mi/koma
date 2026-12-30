import AVFoundation
import SwiftUI
import KomaCore
import KomaRender

/// 加工前に 8 秒だけを確認する。ファイルとツールを閉じた後の音を残さない。
@MainActor @Observable final class BakePlayer {
    private var playback:AVAudioPlayer?
    private var timer:Task<Void,Never>?
    private var cached:URL?
    private(set) var active = false
    func play(_ url:URL) throws {
        stop()
        let p = try AVAudioPlayer(contentsOf:url)
        guard p.play() else { throw StudioError("試聴を開始できません。") }
        playback = p;cached = url;active = true
        timer = Task { [weak self] in
            while !Task.isCancelled && p.isPlaying { try? await Task.sleep(for:.milliseconds(90)) }
            if !Task.isCancelled { self?.stop() }
        }
    }
    func stop() {
        timer?.cancel();timer=nil
        playback?.stop();playback=nil;active=false
        if let url = cached { try? FileManager.default.removeItem(at:url) }
        cached=nil
    }
}

struct UnitTool:View {
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @Environment(\.dismiss) private var dismiss
    @State private var job = ToolTask()
    @State private var names = [InsertEffect.Choice]()
    @State private var effects = [InsertEffect]()
    @State private var index = 0
    @State private var selected:InsertEffect.Choice = .pitch
    @State private var search = ""
    @State private var param = ""
    @State private var wet = 1.0
    @State private var tail = 0.0
    @State private var local = 0
    @State private var player = BakePlayer()
    private var p:Project { editor.project }
    private var clip:Clip? {
        guard let c = editor.single,let whereAt = p.locate(c.id),!p.tracks[whereAt.track].isLocked,
              c.isEnabled,!c.isFrozen,!c.isReversed,p.mediaItem(for:c)?.hasAudio == true else { return nil }
        return c
    }
    private var options:[InsertEffect.Choice] {
        if names.isEmpty { return [.pitch] }
        return names.filter { x in search.isEmpty || (x.name+" "+x.developer).localizedCaseInsensitiveContains(search) }
    }
    private var tone:InsertEffect.Choice { options.contains(selected) ? selected : (options.first ?? .pitch) }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if let c = clip {
                HStack {
                    Text(p.mediaItem(for:c)?.name ?? c.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("試聴位置")
                    Slider(value:Binding(get:{Double(local)},set:{local=Int($0)}),in:0...Double(max(1,c.duration-1)),step:1).frame(width:150)
                    Text(Timecode.smpte(local+c.start,fps:p.fps)).monospacedDigit()
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:10) {
                        HStack {
                            TextField("メーカー・音質",text:$search).frame(width:135)
                            if options.isEmpty { Text("該当なし").foregroundStyle(Ink.dim);Spacer() }
                            else {
                                Picker("Audio Unit",selection:Binding(get:{tone},set:{ selected = $0 })) {
                                    ForEach(options) { opt in Text("\(opt.developer)  ·  \(opt.name)").tag(opt) }
                                }.labelsHidden()
                            }
                            Button("追加") { add(tone) }.buttonStyle(MarkButton()).disabled(options.isEmpty || effects.count>=12)
                        }
                        if !tone.system { ToolHint("追加すると選択した他社の Audio Unit を起動します。対応するステレオのエフェクトだけを使ってください。",warning:true) }
                        if effects.isEmpty {
                            ToolBlock("加工の流れ") {
                                ToolHint("1 つずつ選んで追加し、上から順に適用します。音程変更は「Pitch」を 100 セント動かすと 1 半音です。")
                                ToolHint("試聴は指定位置から最長 8 秒です。確定すると新しい WAV を作り、原音を消音して隣のトラックに置きます。")
                            }
                        } else { chain }
                    }
                }.disabled(job.working)
                HStack {
                    StudioSlider("処理音", $wet,0...1,percent:true)
                    StudioSlider("余韻 秒",$tail,0...15,step:0.1)
                }.disabled(job.working)
                HStack {
                    ToolHint("原音と処理音はタイムラインでまとめて移動できます。")
                    Spacer()
                    Button(player.active ? "停止" : "試聴") { if player.active { player.stop() } else { run(c,preview:true) } }.buttonStyle(QuietButton(isOn:player.active))
                    Button("WAV にして置く") { run(c,preview:false) }.buttonStyle(MarkButton())
                }.disabled(job.working || !effects.contains { !$0.bypass })
                ToolStatus(job)
            } else {
                ToolHint("タイムラインで、音のある動画または音声を 1 つ選んでください。ロック、逆再生、静止中の素材は対象外です。")
                Spacer()
            }
        }.onAppear {
            if let c = clip { local = (editor.playhead-c.start).clamped(to:0...max(0,c.duration-1)) }
            draft.label = "エフェクトの設定"
        }
        .task { names = await Task.detached(priority:.utility) { InsertEffect.available() }.value }
        .onChange(of:effects) { _,_ in draft.dirty = !effects.isEmpty }
        .onDisappear { player.stop() }
    }
    private var chain:some View {
        HStack(alignment:.top,spacing:12) {
            VStack(alignment:.leading,spacing:6) {
                ForEach(effects.indices,id:\.self) { i in
                    Button {
                        index = i;param=""
                    } label: {
                        HStack {
                            Text("\(i+1)");Text(effects[i].choice.name).lineLimit(1);Spacer()
                            if effects[i].bypass { Image(systemName:"nosign") }
                        }
                    }.buttonStyle(QuietButton(isOn:i == index))
                }
                if effects.indices.contains(index) {
                    HStack {
                        Button("↑") { effects.swapAt(index,index-1);index -= 1 }.disabled(index == 0)
                        Button("↓") { effects.swapAt(index,index+1);index += 1 }.disabled(index >= effects.count-1)
                        Spacer()
                        Button("削除") { effects.remove(at:index);index = max(0,index-1) }
                    }.buttonStyle(QuietButton())
                }
            }.frame(width:176)
            if effects.indices.contains(index) { controls($effects[index]) }
        }
    }
    private func controls(_ binding:Binding<InsertEffect>) -> some View {
        let unit = binding.wrappedValue
        return ToolBlock(unit.choice.name) {
            HStack {
                TextField("設定を絞り込み",text:$param)
                Toggle("バイパス",isOn:binding.bypass)
                Button("戻す") {
                    var v = unit
                    for i in v.parameters.indices { v.parameters[i].value = v.parameters[i].defaultValue }
                    binding.wrappedValue = v
                }.buttonStyle(QuietButton())
            }
            if unit.parameters.isEmpty { ToolHint("公開されている調整項目はありません。") }
            let rows = unit.parameters.indices.filter { param.isEmpty || unit.parameters[$0].name.localizedCaseInsensitiveContains(param) }
            LazyVStack(alignment:.leading,spacing:8) {
                ForEach(rows,id:\.self) { i in
                    let setting = unit.parameters[i]
                    let step = max(0.00001,(setting.upper-setting.lower)/2000)
                    StudioSlider(setting.name+" "+setting.unit,binding.parameters[i].value,setting.lower...setting.upper,step:step)
                }
            }
        }.id(unit.id)
    }
    private func add(_ choice:InsertEffect.Choice) {
        player.stop()
        job.run("エフェクトを読み込んでいます") { _ in
            let made = try await InsertEffect.describe(choice)
            try Task.checkCancellation()
            effects.append(made);index=effects.count-1;param="";return ""
        }
    }
    private func run(_ c:Clip,preview:Bool) {
        player.stop()
        let project=p, start=min(local,max(0,c.duration-1)), chain=effects
        let selected = preview ? start..<min(c.duration,start+8*p.fps) : nil
        job.run(preview ? "試聴を準備中" : "音を処理しています") { progress in
            let fm = FileManager.default, dry = fm.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
            let dir = preview ? fm.temporaryDirectory : Editor.folder.appendingPathComponent("音声処理",isDirectory:true)
            try fm.createDirectory(at:dir,withIntermediateDirectories:true)
            let out = dir.appendingPathComponent("AU \(UUID().uuidString.prefix(12)).wav")
            defer { try? fm.removeItem(at:dry) }
            try await AudioBake.source(project,id:c.id,to:dry,range:selected) { progress($0*0.35) }
            try await InsertEffect.apply(chain,source:dry,destination:out,tail:tail,wet:wet) { progress(0.35+0.65*$0) }
            if preview {
                do { try Task.checkCancellation();try player.play(out) }
                catch { try? fm.removeItem(at:out);throw error }
                return ""
            }
            guard let item = await MediaImporter.item(out) else { throw StudioError("WAV を再び開けません。") }
            try Task.checkCancellation()
            var id:UUID?
            try editor.apply("Audio Units で加工") { id = try AudioBake.place(item,in:&$0,original:c.id,includeTail:tail>0) }
            if let id { editor.selection=[id];editor.playback.seek(c.start);draft.dirty=false;dismiss() }
            return ""
        }
    }
}

