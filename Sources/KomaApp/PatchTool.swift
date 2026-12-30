import AVFoundation
import KomaCore
import KomaRender
import SwiftUI

struct SoundTransport: View {
    @Environment(Editor.self) private var editor
    var target:Range<Int>? = nil
    var body:some View {
        let playing = editor.playback.isPlaying, fps = editor.project.fps
        let r = (target ?? editor.cutRange ?? 0..<editor.project.duration)
        HStack(spacing:10) {
            Button { editor.playback.pause(); editor.playback.seek(r.lowerBound) } label: {
                Image(systemName:"backward.end.fill")
            }.buttonStyle(QuietButton()).help("範囲の先頭")
            Button {
                if playing { editor.playback.pause() }
                else { editor.playback.audition((r.contains(editor.playhead) ? editor.playhead : r.lowerBound)..<r.upperBound) }
            } label: {
                Label(playing ? "停止" : "試聴",systemImage:playing ? "stop.fill" : "play.fill").frame(width:56)
            }.buttonStyle(QuietButton(isOn:playing)).disabled(r.isEmpty)
            Slider(value:Binding(get:{Double(editor.playhead.clamped(to:r.lowerBound...max(r.lowerBound,r.upperBound-1)))},
                                 set:{ v in editor.playback.pause(); editor.playback.seek(Int(v.rounded())) }),
                   in:Double(r.lowerBound)...Double(max(r.lowerBound+1,r.upperBound-1)),step:1)
            Text(Timecode.smpte(editor.playhead,fps:fps)).monospacedDigit()
        }
    }
}

struct PatchTool: View {
    @Environment(Editor.self) private var editor
    @State private var key:UUID?
    @State private var streams = [String]()
    @State private var failure = ""
    private var p:Project { editor.project }
    private var options:[Clip] {
        let ids = Set(p.media.filter(\.hasAudio).map(\.id))
        return p.tracks.flatMap(\.clips).filter { c in
            guard let id = c.mediaID else { return false }
            return ids.contains(id) && !c.isReversed && !c.isFrozen
        }.sorted { $0.start < $1.start }
    }
    private var clip:Clip? { options.first { $0.id == key } ?? options.first { $0.id == editor.single?.id } ?? options.first }
    private func bind<V>(_ c:Clip,_ path:WritableKeyPath<AudioPatch,V>,_ name:String) -> Binding<V> {
        .init(get:{ (editor.project.clip(c.id) ?? c).audio.patch[keyPath:path] },set:{ v in
            editor.edit(name,merging:true) { $0.update(c.id) { $0.audio.patch[keyPath:path] = v } }
        })
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                if let c = clip, let m = p.mediaItem(for:c), let pos = p.locate(c.id) {
                    let locked = p.tracks[pos.track].isLocked
                    Picker("編集する音声",selection:Binding(get:{c.id},set:{ key = $0 })) {
                        ForEach(options) { o in
                            Text(Timecode.smpte(o.start,fps:p.fps) + "   " + (p.mediaItem(for:o)?.name ?? o.name) + "  ·  " + o.audio.role.label).tag(o.id)
                        }
                    }.onChange(of:c.id) { _,_ in editor.playback.pause(); editor.playback.seek(c.start) }
                    SoundTransport(target:c.range)
                    if locked { ToolHint("トラックがロックされています。",warning:true) }
                    if c.audio.isMuted || p.tracks[pos.track].isMuted || !p.mix.isAudible(c.audio.role) {
                        ToolHint("ミュート中の音です。試聴にはクリップ、トラック、ミキサーの消音を解除してください。",warning:true)
                    }
                    input(c,m).disabled(locked)
                    shift(c).disabled(locked)
                } else { ToolHint("音声か、音のある動画をタイムラインに置いてください。逆再生と静止中は元の音を再生しません。") }
            }.padding(18)
        }.onDisappear { editor.playback.pause() }
    }
    private func input(_ c:Clip,_ m:MediaItem) -> some View {
        ToolBlock("読み込むトラックと左右の配線") {
            if !streams.isEmpty {
                Picker("入力",selection:bind(c,\.stream,"音声トラックを切り替え")) {
                    ForEach(streams.indices,id:\.self) { i in Text(streams[i]).tag(i) }
                    if !streams.indices.contains(c.audio.patch.stream) { Text("見つからない入力").tag(c.audio.patch.stream) }
                }
            }
            HStack {
                Picker("配線",selection:bind(c,\.routing,"音声の配線")) {
                    ForEach(AudioPatch.Routing.allCases,id:\.self) { Text($0.label).tag($0) }
                }
                Toggle("極性を反転",isOn:bind(c,\.inverted,"極性を反転"))
            }
            Toggle("速度変更に合わせて音程も変える",isOn:bind(c,\.varispeed,"速度と音程を連動"))
            if !failure.isEmpty { ToolHint(failure,warning:true) }
        }.task(id:m.path) {
            streams = []; failure = ""
            guard let e = await AssetStore.shared.load(m.path) else { failure = "音声を開けません。"; return }
            var rows = [String]()
            for (i,t) in e.streams.enumerated() {
                let language = try? await t.load(.extendedLanguageTag)
                let format = try? await t.load(.formatDescriptions).first?.audioStreamBasicDescription
                var text = "トラック \(i+1)"
                if let locale = language { text += "  ·  " + locale }
                if let info = format { text += String(format:"  ·  %d ch  ·  %.1f kHz",info.mChannelsPerFrame,info.mSampleRate/1000) }
                rows.append(text)
            }
            guard !Task.isCancelled else { return }
            streams = rows
            if rows.isEmpty { failure = "入力がありません。" }
        }
    }
    private func shift(_ c:Clip) -> some View {
        let offset = bind(c,\.offset,"音の位置を調整")
        let move: (Int) -> Void = { offset.wrappedValue = $0.clamped(to:-AudioPatch.limit...AudioPatch.limit) }
        return ToolBlock("音の位置  ·  48 kHz") {
            HStack {
                TextField("位置",value:Binding(get:{ offset.wrappedValue },set:move),format:.number.grouping(.never)).frame(width:96).monospacedDigit()
                Text("サンプル").foregroundStyle(Ink.dim)
                Text(String(format:"%+.4f ms",Double(offset.wrappedValue)/48)).monospacedDigit()
                Spacer()
                Button("位置を戻す") { move(0) }.buttonStyle(QuietButton())
            }
            HStack {
                ForEach([-480,-48,-1,1,48,480],id:\.self) { n in
                    Button(n > 0 ? "+\(n)" : "\(n)") { move(offset.wrappedValue + n) }.buttonStyle(QuietButton())
                }
                Spacer()
                Button("入力も初期化") { editor.edit("配線を初期化") { $0.update(c.id) { $0.audio.routing = nil } } }.buttonStyle(QuietButton())
            }
            ToolHint("＋で遅く、−で早く。前後10秒まで。カット位置を固定して、読める範囲の音だけを再生します。")
        }
    }
}

