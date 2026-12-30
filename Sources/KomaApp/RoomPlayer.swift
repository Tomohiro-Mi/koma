import AVFoundation
import SwiftUI
import KomaCore
import KomaRender

/// 立体音響を、つないだスピーカーかヘッドホンで映像と一緒に聴く。
/// 書き出しと同じ計算で一時ファイルを作るので、聴いた音と納品の音が変わらない。
@MainActor @Observable final class RoomPlayer {
    enum Format:Hashable { case five,seven,room }
    let picture = Playback()
    private(set) var isReady = false
    private(set) var isPlaying = false
    @ObservationIgnored private let sound = AVPlayer()
    @ObservationIgnored private var file:URL?
    @ObservationIgnored private var span = 0..<0
    @ObservationIgnored private var fps = FrameRate.film
    @ObservationIgnored private var link:Task<Void,Never>?

    init() { picture.isSecondary = true;picture.quality = .light;picture.player.isMuted = true;sound.automaticallyWaitsToMinimizeStalling = false }
    /// 長い作品では待たせないよう、再生位置からの区間だけを用意する
    func prepare(_ p:Project,_ format:Format,range:Range<Int>,progress:@escaping @Sendable (Double)->Void) async throws {
        close()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("koma-room-\(UUID().uuidString).\(format == .room ? "caf" : "wav")")
        file = url
        if format == .room { try await SpatialMaster.write(p,to:url,range:range,room:true,progress:progress) }
        else { try await AudioDelivery.wave(p,to:url,layout:format == .five ? .five : .seven,range:range,progress:progress) }
        try Task.checkCancellation()
        let item = AVPlayerItem(url:url)
        item.allowedAudioSpatializationFormats = .multichannel
        sound.replaceCurrentItem(with:item)
        span = range;fps = p.fps
        picture.show(p)
        for _ in 0..<200 { if picture.isSettled,item.status != .unknown { break };try await Task.sleep(for:.milliseconds(50)) }
        guard item.status == .readyToPlay else { throw StudioError("この音の並びを再生できません。"+(item.error?.localizedDescription ?? "")) }
        isReady = true
        play()
    }
    func play() {
        guard isReady else { return }
        pause()
        isPlaying = true
        picture.audition(span)
        link = Task { [weak self] in
            var fixed = Date.distantPast
            while let self,!Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(40))
                guard picture.isPlaying else { break }
                guard picture.player.timeControlStatus == .playing else { continue }
                // 映像の時計に音を合わせる
                let at = picture.player.currentTime()-fps.time(span.lowerBound)
                guard at.seconds >= 0 else { continue }
                if sound.rate == 0 || abs((sound.currentTime()-at).seconds) > 0.03,Date().timeIntervalSince(fixed) > 0.6 { fixed = Date();sound.synchronize(at) }
            }
            self?.finish()
        }
    }
    private func finish() { sound.pause();isPlaying = false }
    func pause() { link?.cancel();link = nil;picture.pause();finish() }
    func close() {
        pause();isReady = false;sound.replaceCurrentItem(with:nil);picture.close()
        if let file { try? FileManager.default.removeItem(at:file) };file = nil
    }
}

struct RoomListener:View {
    @Environment(Editor.self) private var editor
    let format:RoomPlayer.Format
    @State private var player = RoomPlayer()
    @State private var job = ToolTask()
    @State private var made:Project?
    private var span:Range<Int> {
        let p = editor.project
        if let r = editor.cutRange { return r.clamped(to:0..<max(1,p.duration)) }
        let a = editor.playhead >= p.duration-1 ? 0 : editor.playhead
        return a..<min(p.duration,a+max(1,p.frames(30)))
    }
    var body:some View {
        ToolBlock("この並びで試聴") {
            HStack(spacing:12) {
                PlayerSurface(player:player.picture.player).frame(width:224,height:126).background(.black).clipShape(RoundedRectangle(cornerRadius:5))
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Button(player.isPlaying ? "止める" : "聴く") { player.isPlaying ? player.pause() : listen() }.buttonStyle(MarkButton()).disabled(job.working || editor.project.renderTimeline.soundingRoles.isEmpty)
                        Text(Timecode.smpte(player.isReady ? player.picture.frame : span.lowerBound,fps:editor.project.fps)).font(.caption.monospacedDigit())
                    }
                    ToolHint(editor.cutRange == nil ? "再生位置から 30 秒を聴きます。I / O を付けるとその区間になります。" : "I / O の区間を聴きます。")
                    ToolHint("多チャンネルの出力につなぐとスピーカーごとに鳴ります。対応するヘッドホンでは空間オーディオ、それ以外ではステレオにまとめて鳴ります。")
                }
            }
            ToolStatus(job)
        }.onDisappear { player.close() }.onChange(of:format) { player.close();made = nil }
    }
    private func listen() {
        let p = editor.project,range = span
        if player.isReady,made == p { player.play();return }
        editor.playback.pause()
        job.run("試聴用の音を作っています") { progress in try await player.prepare(p,format,range:range,progress:progress);made = p;return "" }
    }
}
