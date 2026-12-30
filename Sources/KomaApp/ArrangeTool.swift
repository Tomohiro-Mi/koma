import AVFoundation
import KomaCore
import KomaRender
import SwiftUI

struct ArrangeTool:View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var id:UUID?
    @State private var destination = 0
    @State private var seconds = 30.0
    @State private var keep = 1.5
    @State private var fade = 2
    @State private var group = 4
    @State private var variant = 0
    @State private var copy = true
    @State private var job = ToolTask()
    @State private var preview:MusicArrange?
    @State private var player:AVAudioPlayer?
    @State private var listening = false
    @State private var timer:Task<Void,Never>?
    private var p:Project { editor.project }
    private var sources:[Clip] {
        p.audioTracks.filter { !$0.isLocked && !$0.isMuted }.flatMap(\.clips).filter { c in
            c.isEnabled && !c.isReversed && !c.isFrozen && !c.audio.isMuted && !c.hasTimeCurve && p.mediaItem(for:c)?.kind == .audio
        }.sorted { $0.start < $1.start }
    }
    private var input:Clip? { sources.first { $0.id == id } ?? sources.first { $0.id == editor.single?.id } ?? sources.first { $0.audio.role == .music } ?? sources.first }
    private var span:Range<Int> {
        guard let c = input else { return 0..<0 }
        if destination == 1,let v = editor.cutRange { return v }
        if destination == 2 { return c.start..<(c.start+p.frames(seconds)) }
        let end = p.videoTracks.filter { !$0.isHidden }.flatMap(\.clips).filter(\.isEnabled).map(\.end).max() ?? 0
        return c.start..<max(c.start,end)
    }
    private var change:String { "\(input?.id.uuidString ?? "")|\(span)|\(keep)|\(group)|\(variant)" }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if let c = input {
                    ToolBlock("長さを合わせる素材") {
                        Picker("曲",selection:Binding(get:{ c.id },set:{ id = $0 })) {
                            ForEach(sources) { opt in
                                Text((p.mediaItem(for:opt)?.name ?? opt.name)+"   ·   "+Timecode.smpte(opt.start,fps:p.fps)).tag(opt.id)
                            }
                        }
                        Picker("目標",selection:$destination) {
                            Text("映像の終わり").tag(0)
                            if editor.cutRange != nil { Text("I / O 区間").tag(1) }
                            Text("秒数を指定").tag(2)
                        }.pickerStyle(.segmented)
                        if destination == 2 { StudioSlider("長さ 秒",$seconds,0.5...3600,step:0.01) }
                        StudioSlider("曲頭と曲尾を残す 秒",$keep,0.15...20,step:0.05)
                        HStack {
                            Picker("継ぎ目",selection:$group) {
                                Text("1 拍").tag(1);Text("2 拍").tag(2);Text("3 拍").tag(3);Text("4 拍").tag(4);Text("8 拍").tag(8)
                            }.frame(width:150)
                            Stepper("別案 \(variant+1)",value:$variant,in:0...9)
                            Spacer()
                            Text(String(format:"%.2f → %.2f 秒",p.seconds(c.duration),p.seconds(span.count))).monospacedDigit()
                            Button("調べる") { analyze(c) }.buttonStyle(MarkButton()).disabled(span.count < 4)
                        }
                        if span.count < 4 { ToolHint("目標が短すぎます。映像を置くか、秒数を指定してください。",warning:true) }
                    }.disabled(job.working)
                    if let plan = preview { result(c,plan) }
                    else { ToolHint("音の近い位置で中間を詰めたり繰り返したりします。拍を特定できないときは波形の特徴から継ぎ目を選びます。") }
                    ToolStatus(job)
                } else { ToolHint("BGM を音声トラックに置いてください。ミュート、ロック、逆再生、可変速度の素材は対象外です。") }
            }.padding(18)
        }
        .onChange(of:change) { _,_ in stop();preview=nil;job.status="";job.failure="" }
        .onDisappear { stop() }
    }
    private func result(_ c:Clip,_ v:MusicArrange) -> some View {
        ToolBlock("調整案　\(v.fragments.count) 区間") {
            let info = v.usesGrid ? v.tempo.map { String(format:"%.1f BPM",$0) } ?? "拍を使用" : "波形で照合"
            Text(info+String(format:"   ·   頭と末尾を各 %.2f 秒以上保持   ·   速度 %.3f 倍",v.protected,v.speed)).monospacedDigit()
            GeometryReader { box in
                HStack(spacing:0) {
                    ForEach(v.fragments.indices,id:\.self) { i in
                        let f = v.fragments[i]
                        Rectangle().fill(i%2 == 0 ? Ink.mark : Color.mint)
                            .frame(width:box.size.width*CGFloat(f.target.count)/CGFloat(max(1,span.count)))
                            .help(String(format:"素材 %.2f 〜 %.2f 秒",f.source.lowerBound,f.source.upperBound))
                    }
                }
            }.frame(height:16).clipShape(RoundedRectangle(cornerRadius:4))
            HStack {
                Stepper("つなぎ \(fade) フレーム",value:$fade,in:0...12).onChange(of:fade) { _,_ in stop() }
                Toggle("シーケンスを複製",isOn:$copy)
                Spacer()
                Button(listening ? "停止" : "曲を試聴") { if listening { stop() } else { listen(c,v) } }.buttonStyle(QuietButton(isOn:listening))
                Button("配置") { apply(c,v) }.buttonStyle(MarkButton())
            }.disabled(job.working)
            ToolHint("通常の BGM クリップとして配置します。映像や、ほかの音の位置は動かしません。")
        }
    }
    private func analyze(_ c:Clip) {
        stop()
        preview=nil
        let project=p, frames=span.count
        job.run("拍と音色を調べています") { _ in
            let plan = try await ArrangeAnalysis.analyze(project,clip:c.id,frames:frames,keep:keep,group:group,variant:variant)
            try Task.checkCancellation()
            preview = plan
            return ""
        }
    }
    private func listen(_ c:Clip,_ plan:MusicArrange) {
        stop()
        job.run("調整案を用意しています") { progress in
            var audio = p
            let target = span
            let ids = try audio.arrangeMusic(c.id,plan:plan,start:target.lowerBound,fade:fade,duplicate:false)
            for i in audio.tracks.indices { audio.tracks[i].clips.removeAll { !ids.contains($0.id) } }
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("preview-\(UUID()).wav")
            defer { try? FileManager.default.removeItem(at:u) }
            _ = try await AudioDelivery.wave(audio,to:u,bits:16,range:target,progress:progress)
            try Task.checkCancellation()
            let play = try AVAudioPlayer(contentsOf:u)
            guard play.play() else { throw StudioError("試聴できません。") }
            player = play;listening = true
            timer = Task {
                while !Task.isCancelled && play.isPlaying { try? await Task.sleep(for:.milliseconds(100)) }
                if !Task.isCancelled { listening=false;player=nil }
            }
            return ""
        }
    }
    private func stop() { timer?.cancel();timer=nil;player?.stop();player=nil;listening=false }
    private func apply(_ c:Clip,_ plan:MusicArrange) {
        stop()
        let start = span.lowerBound
        job.perform {
            var ids = Set<UUID>()
            try editor.apply("BGM の尺を調整") { ids = try $0.arrangeMusic(c.id,plan:plan,start:start,fade:fade,duplicate:copy) }
            editor.selection=ids;editor.playback.seek(start);dismiss();return ""
        }
    }
}

