import SwiftUI
import KomaCore
import KomaRender

/// Play an unapplied edit against its own timeline. The main player is paused
/// while a tool is open and never receives the draft, even on cancellation.
struct DraftPreview:View {
    let project:Project
    var frame:Int
    var pixels = 840
    var version = 0
    var range:Range<Int>?
    var audioOnly = false
    var onActive:((Bool)->Void)?
    @State private var player:Playback?
    @State private var held = false
    @State private var muted = false
    @State private var loop = true
    private var span:Range<Int> {
        let all = 0..<max(0,project.duration)
        return (range ?? all).clamped(to:all)
    }
    var body:some View {
        ZStack {
            Color.black
            if let player {
                if !audioOnly { PlayerSurface(player:player.player) }
                if audioOnly {
                    Image(systemName:"waveform").font(.system(size:38)).foregroundStyle(Ink.mark)
                }
                if let text = player.status { Text(text).font(.caption).padding(5).background(.black.opacity(0.7)) }
                VStack {
                    Spacer()
                    HStack(spacing:9) {
                        Button { held.toggle();if held { player.pause() } else { run(player,from:player.frame) } } label:{
                            Image(systemName:held ? "play.fill":"pause.fill")
                        }.help(held ? "続ける":"一時停止")
                        Button { close() } label:{ Image(systemName:"stop.fill") }.help("試写を終了して編集に戻る")
                        Button { loop.toggle();player.isLooping = loop } label:{
                            Image(systemName:"repeat").foregroundStyle(loop ? Ink.mark:.white)
                        }.help("指定区間の繰り返し")
                        Button { muted.toggle();player.player.isMuted = muted } label:{
                            Image(systemName:muted ? "speaker.slash.fill":"speaker.wave.2.fill")
                        }.help("試写の消音")
                        Spacer(minLength:2)
                        Text(Timecode.smpte(player.frame,fps:project.fps)).font(.caption.monospacedDigit()).lineLimit(1)
                    }.buttonStyle(.plain).foregroundStyle(.white).padding(8).background(.black.opacity(0.78))
                    GeometryReader { g in
                        let pos = Double(player.frame-span.lowerBound)/Double(max(1,span.count))
                        Ink.mark.frame(width:g.size.width*pos.clamped(to:0...1))
                    }.frame(height:3)
                }
            } else {
                if !audioOnly {
                    ToolStill(project:project,frame:frame,pixels:pixels,version:version)
                } else {
                    Image(systemName:"waveform").font(.system(size:38)).foregroundStyle(Ink.mark)
                }
                VStack {
                    Spacer()
                    HStack {
                        Button { start() } label: {
                            Label(audioOnly ? "試聴":"試写",systemImage:"play.fill")
                                .font(.system(size:11,weight:.medium)).foregroundStyle(.white)
                                .padding(.horizontal,8).padding(.vertical,5).background(.black.opacity(0.72),in:Capsule())
                        }.buttonStyle(.plain).help("反映前に音と動きを繰り返し確認").disabled(span.isEmpty)
                        Spacer()
                    }
                }.padding(7)
            }
        }.clipShape(RoundedRectangle(cornerRadius:6))
            .onDisappear { close() }
            .onChange(of:version) { close() }
            .onChange(of:frame) { close() }
            .onChange(of:project.id) { close() }
            .onChange(of:span) { close() }
    }
    private func start() {
        guard !span.isEmpty else { return }
        let view = Playback()
        view.player.isMuted = muted
        #if DEBUG
        if TestDriver.shared != nil { view.player.isMuted = true }
        #endif
        view.isLooping = loop
        view.show(project)
        held = false;player = view;onActive?(true)
        run(view,from:span.lowerBound)
    }
    private func run(_ player:Playback,from frame:Int) {
        let first = span.contains(frame) && frame+1 < span.upperBound ? frame:span.lowerBound
        player.audition(first..<span.upperBound)
    }
    private func close() { guard player != nil else { return };player?.dispose();player = nil;held = false;onActive?(false) }
}
