import AVFoundation
import AppKit
import SwiftUI
import KomaCore
import KomaRender

/// 編集画面とは別の画面に、映像だけを大きく映す。HDR や P3 は書き出しと同じ変換で作る。
@MainActor @Observable final class OutputMonitor {
    struct Display:Identifiable,Equatable { let id:CGDirectDisplayID;let name:String;let headroom:Double,potential:Double }
    private(set) var isOn = false
    private(set) var status = ""
    var signal = VideoSignal.standard { didSet { playback?.master = Self.master(signal) } }
    @ObservationIgnored private var playback:Playback?
    @ObservationIgnored private var window:NSWindow?
    @ObservationIgnored private var link:Task<Void,Never>?
    @ObservationIgnored private var observer:Any?

    private static func master(_ s:VideoSignal) -> MasterSignal { MasterSignal(s,fullPrecision:s != .standard) }
    static var displays:[Display] {
        NSScreen.screens.compactMap { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map {
                Display(id:$0,name:s.localizedName,headroom:s.maximumExtendedDynamicRangeColorComponentValue,potential:s.maximumPotentialExtendedDynamicRangeColorComponentValue)
            }
        }
    }
    final class Screen:NSWindow {
        var leave:(()->Void)?
        override var canBecomeKey:Bool { true }
        override func cancelOperation(_ sender:Any?) { leave?() }
    }
    func start(_ editor:Editor,display:CGDirectDisplayID,full:Bool) {
        stop()
        guard let screen = NSScreen.screens.first(where:{ $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == display }) else { status = "その画面はつながっていません。";return }
        let view = Playback()
        view.isSecondary = true;view.quality = .full;view.master = Self.master(signal);view.player.isMuted = true;view.prefersProxies = false
        let box = CGRect(x:screen.visibleFrame.midX-480,y:screen.visibleFrame.midY-270,width:960,height:540)
        let w = Screen(contentRect:full ? screen.frame : box,styleMask:full ? [.borderless] : [.titled,.closable,.resizable],backing:.buffered,defer:false)
        w.title = "外部モニター";w.isReleasedWhenClosed = false;w.backgroundColor = .black;w.leave = { [weak self] in self?.stop() }
        let host = PlayerSurface.Host();host.wantsLayer = true
        if let layer = host.layer as? AVPlayerLayer { layer.player = view.player;layer.backgroundColor = .black;layer.preferredDynamicRange = .high }
        w.contentView = host
        if full { w.setFrame(screen.frame,display:true);w.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary] }
        w.orderFront(nil)
        observer = NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:w,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
        window = w;playback = view;isOn = true;status = ""
        link = Task { [weak self,weak editor] in await self?.follow(editor) }
    }
    func stop() {
        link?.cancel();link = nil
        if let observer { NotificationCenter.default.removeObserver(observer) };observer = nil
        playback?.dispose();playback = nil
        window?.orderOut(nil);window = nil;isOn = false
    }
    #if DEBUG
    func report(_ editor:Editor) -> String {
        guard let playback else { return "-" }
        let gap = playback.player.currentTime().seconds-editor.playback.player.currentTime().seconds
        return String(format:"frame %d/%d rate %.1f gap %.1f ms",playback.frame,editor.playback.frame,playback.player.rate,gap*1000)
    }
    #endif
    private func follow(_ editor:Editor?) async {
        var shown = -1,project:UUID?,corrected = Date.distantPast
        while !Task.isCancelled,let editor,let playback {
            guard editor.isOpen else { stop();return }
            if shown != editor.revision || project != editor.project.id { shown = editor.revision;project = editor.project.id;playback.show(editor.project) }
            let main = editor.playback,mine = playback.player
            if main.isPlaying,main.shuttle == 0,main.player.timeControlStatus == .playing {
                let gap = mine.currentTime().seconds-main.player.currentTime().seconds
                if (!playback.isPlaying || abs(gap) > 0.6/Double(editor.project.fps)),Date().timeIntervalSince(corrected) > 0.7 {
                    corrected = Date();playback.follow(main.player.currentTime())
                }
            } else {
                if playback.isPlaying { playback.pause() }
                if playback.frame != main.frame { playback.seek(main.frame) }
            }
            try? await Task.sleep(for:.milliseconds(main.isPlaying ? 50 : 33))
        }
    }
}

struct MonitorTool:View {
    @Environment(Editor.self) private var editor
    @State private var displays = OutputMonitor.displays
    @State private var display:CGDirectDisplayID = 0
    @State private var full = true
    private var chosen:OutputMonitor.Display? { displays.first { $0.id == display } }
    var body:some View {
        @Bindable var m = editor.monitor
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                ToolBlock("映す画面") {
                    ForEach(displays) { d in
                        Button { display = d.id } label:{
                            HStack {
                                Image(systemName:display == d.id ? "largecircle.fill.circle" : "circle").foregroundStyle(display == d.id ? Ink.mark : Ink.dim)
                                Text(d.name)
                                Spacer()
                                Text(d.potential > 1.05 ? String(format:"HDR 最大 %.1f 倍",d.potential) : "SDR").font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    HStack {
                        Toggle("全画面",isOn:$full).toggleStyle(.checkbox).disabled(displays.count < 2)
                        Spacer()
                        Button("画面を調べ直す") { refresh() }.buttonStyle(QuietButton())
                    }
                    if displays.count < 2 { ToolHint("画面が 1 つなので、別のウィンドウで映します。") }
                }.disabled(m.isOn)
                ToolBlock("信号") {
                    Picker("信号",selection:$m.signal) { ForEach(VideoSignal.allCases,id:\.self) { Text($0.label).tag($0) } }.labelsHidden()
                    if m.signal.hdr,let d = chosen,d.potential <= 1.05 { ToolHint("この画面は HDR に対応していません。明るい部分は抑えて表示されます。",warning:true) }
                    ToolHint("「作品の色管理」を使っている作品では、選んだ信号に合わせて素材から作り直して映します。")
                }
                HStack {
                    if m.isOn { Label("映しています",systemImage:"display").foregroundStyle(Ink.mark) }
                    Spacer()
                    if m.isOn { Button("映すのをやめる") { m.stop() }.buttonStyle(QuietButton()) }
                    else { Button("映す") { m.start(editor,display:display,full:full && displays.count > 1) }.buttonStyle(MarkButton()).disabled(editor.project.duration == 0 || chosen == nil) }
                }
                ToolHint(m.status,warning:true)
                ToolHint("この画面を閉じても映り続け、再生と 1 コマ送りに合わせて動きます。音は主画面から鳴ります。Esc でも止められます。Mac の画面として認識される機器が対象で、DeckLink などの専用出力カードには対応していません。明るさと色の最終判断には、校正したモニターを使ってください。")
            }.padding(18)
        }.onAppear { refresh() }
    }
    private func refresh() {
        displays = OutputMonitor.displays
        if chosen == nil { display = (displays.first { $0.id != CGMainDisplayID() } ?? displays.first)?.id ?? 0 }
    }
}
