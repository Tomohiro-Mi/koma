import AVFoundation
import SwiftUI
import KomaCore
import KomaRender

/// 台詞の録り直し。3 つの合図音と、画面を横切る線（ストリーマー）で話し始めを知らせる。
@MainActor @Observable final class VoiceStage {
    enum Phase:Equatable { case idle,rolling,recording,saving }
    let picture = Playback()
    private(set) var phase = Phase.idle
    private(set) var level = 0.0
    private(set) var cue:VoiceCue?
    var mutes = true
    var beeps = true
    static let lead = 3.0
    @ObservationIgnored private var mic:any Mic = SystemMic()
    @ObservationIgnored private var task:Task<Void,Never>?
    @ObservationIgnored private var url:URL?
    @ObservationIgnored private lazy var beep:AVAudioPlayer? = try? AVAudioPlayer(data:Self.tone())

    init() {
        picture.isSecondary = true;picture.quality = .normal
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["KOMA_FAKE_MIC"] { mic = FakeMic(URL(fileURLWithPath:p)) }
        #endif
    }
    /// 1 kHz、80 ミリ秒。両端をなだらかにして雑音を出さない。
    static func tone() -> Data {
        let n = 3840;var pcm = Data()
        for i in 0..<n { let e = min(1,Double(min(i,n-1-i))/240),v = Int16(sin(Double(i)*2*Double.pi*1000/48000)*e*9000);withUnsafeBytes(of:v.littleEndian) { pcm.append(contentsOf:$0) } }
        var d = Data("RIFF".utf8)
        func put<T:FixedWidthInteger>(_ v:T) { withUnsafeBytes(of:v.littleEndian) { d.append(contentsOf:$0) } }
        put(UInt32(36+pcm.count));d.append(Data("WAVEfmt ".utf8));put(UInt32(16));put(UInt16(1));put(UInt16(1));put(UInt32(48000));put(UInt32(96000));put(UInt16(2));put(UInt16(16))
        d.append(Data("data".utf8));put(UInt32(pcm.count));d.append(pcm)
        return d
    }
    /// 話し始めまでの秒数。線の位置に使う。
    func remaining(_ fps:FrameRate) -> Double? { cue.map { Double($0.start-picture.frame)/Double(fps) } }

    func start(_ c:VoiceCue,_ p:Project,rehearse:Bool,done:@escaping (URL,Double)->Void,failed:@escaping (String)->Void) {
        guard phase == .idle,task == nil else { return }
        cue = c
        task = Task {
            defer { task = nil }
            if !rehearse,mic is SystemMic {
                let ok = await AVCaptureDevice.requestAccess(for:.audio)
                guard ok else { failed("マイクの使用が許可されていません。システム設定の「プライバシーとセキュリティ」→「マイク」で Koma を許可してください。");return }
                guard AVCaptureDevice.default(for:.audio) != nil else { failed("マイクが見つかりません。");return }
            }
            for _ in 0..<200 where !picture.isSettled { try? await Task.sleep(for:.milliseconds(30)) }
            guard !Task.isCancelled else { return }
            let from = max(0,c.start-p.frames(Self.lead)),to = min(p.duration,c.range.upperBound+p.frames(0.6)),begin = p.seconds(c.start)
            picture.player.isMuted = mutes && !rehearse
            var offsets = [Double](),sounded = Set<Int>()
            if !rehearse {
                do { let u = try Self.file(c);try mic.start(u);url = u } catch { failed("録音を始められませんでした。\(error.localizedDescription)");return }
            }
            phase = rehearse ? .rolling : .recording
            picture.audition(from..<max(from+1,to))
            var limit = Date().addingTimeInterval(p.seconds(to-from)+8)
            while !Task.isCancelled,picture.isPlaying,Date() < limit {
                try? await Task.sleep(for:.milliseconds(8))
                if !rehearse { level = max(mic.level,level*0.9);if !mic.isAlive { limit = .distantPast } }
                guard picture.player.timeControlStatus == .playing else { continue }
                let t = picture.player.currentTime().seconds
                if t > p.seconds(from)+0.02 { offsets.append(mic.time-t) }
                // 3・2・1 秒前に鳴らす。4 つ目の「無音の拍」で話し始める。
                for n in [3,2,1] where beeps && !sounded.contains(n) && t >= begin-Double(n) && t < begin-Double(n)+0.2 { sounded.insert(n);beep?.currentTime = 0;beep?.play() }
            }
            picture.pause();level = 0
            guard !rehearse else { phase = .idle;return }
            mic.stop()
            guard !Task.isCancelled,let made = url else { discard();return }
            guard !offsets.isEmpty else { discard();failed("映像が再生されず、録音の位置を決められませんでした。もう一度録ってください。");return }
            url = nil;phase = .idle
            done(made,max(0,offsets.sorted()[offsets.count/2]+begin))
        }
    }
    private func discard() { if let url { try? FileManager.default.removeItem(at:url) };url = nil;phase = .idle }
    func cancel() { task?.cancel();picture.pause();if phase == .recording { mic.stop();discard() };phase = .idle }
    func close() { cancel();picture.dispose() }
    private static func file(_ c:VoiceCue) throws -> URL {
        let f = DateFormatter();f.locale = Locale(identifier:"ja_JP_POSIX");f.dateFormat = "yyyy-MM-dd HHmmss"
        return try Narrator.folder().appendingPathComponent("アフレコ \(c.number) \(f.string(from:Date()))-\(UUID().uuidString.prefix(4)).wav")
    }
}

struct VoiceTool:View {
    @Environment(Editor.self) private var editor
    @State private var stage = VoiceStage()
    @State private var picked:UUID?
    @State private var replace = true
    @State private var character = ""
    @State private var line = ""
    @State private var job = ToolTask()
    private var p:Project { editor.project }
    private var cues:[VoiceCue] { p.voiceCues ?? [] }
    private var cue:VoiceCue? { cues.first { $0.id == picked } ?? cues.first }
    private var busy:Bool { stage.phase != .idle || job.working }
    var body:some View {
        HStack(alignment:.top,spacing:14) {
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text("録り直す台詞").fontWeight(.semibold)
                    Spacer()
                    Menu("足す") {
                        if let r = editor.cutRange { Button("I / O の区間（\(Timecode.smpte(r.lowerBound,fps:p.fps))）") { add(r) } }
                        if let c = editor.single { Button("選んでいるクリップの区間") { add(c.range) } }
                        if !p.captionTracks.isEmpty { Section("字幕から") { ForEach(p.captionTracks) { t in Button(t.name) { fromCaptions(t.id) } } } }
                    }.fixedSize()
                }
                ScrollView {
                    LazyVStack(spacing:4) {
                        ForEach(cues) { c in
                            Button { picked = c.id;stage.picture.seek(c.start);fill() } label:{
                                HStack(alignment:.top) {
                                    Image(systemName:c.placed != nil ? "checkmark.circle.fill" : c.takes.isEmpty ? "circle" : "circle.lefthalf.filled").foregroundStyle(c.placed != nil ? Ink.mark : Ink.dim)
                                    VStack(alignment:.leading,spacing:2) {
                                        Text("\(c.number)　\(Timecode.smpte(c.start,fps:p.fps))　\(c.character)").font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
                                        Text(c.text.isEmpty ? "台詞なし" : c.text).lineLimit(2).multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength:0)
                                }.padding(7).background(cue?.id == c.id ? Ink.raised : Ink.panel,in:RoundedRectangle(cornerRadius:6))
                            }.buttonStyle(.plain).contextMenu { Button("一覧から外す",role:.destructive) { editor.edit("アフレコの一覧から外す") { $0.voiceCues?.removeAll { $0.id == c.id } } } }
                        }
                    }
                }
                if cues.isEmpty { ToolHint("I / O で話す区間を囲んで「足す」を押します。字幕があれば、まとめて作れます。") }
                else { Button("一覧を CSV に保存…") { job.perform { try ToolFile.save(Data(p.voiceCueSheet.utf8),p.name+" アフレコ表","csv") ?? "" } }.buttonStyle(QuietButton()) }
            }.frame(width:262).disabled(busy)
            if let cue {
                VStack(alignment:.leading,spacing:10) {
                    screen(cue)
                    HStack {
                        TextField("役",text:$character).frame(width:112)
                        TextField("台詞",text:$line)
                        Button("直す") { editor.edit("台詞を直す") { p in if let i = p.voiceCues?.firstIndex(where:{ $0.id == cue.id }) { p.voiceCues![i].character = character;p.voiceCues![i].text = line } } }.buttonStyle(QuietButton()).disabled(character == cue.character && line == cue.text)
                    }.disabled(busy)
                    HStack {
                        if stage.phase == .idle {
                            Button { roll(cue,false) } label:{ Label("録る",systemImage:"mic.fill") }.buttonStyle(MarkButton())
                            Button("合わせて練習") { roll(cue,true) }.buttonStyle(QuietButton())
                        } else {
                            Button("やめる") { stage.cancel() }.buttonStyle(QuietButton())
                            if stage.phase == .recording { ProgressView(value:min(1,stage.level)).frame(width:220).accessibilityLabel("声の大きさ") }
                        }
                        Spacer()
                    }.disabled(job.working)
                    HStack(spacing:14) {
                        Toggle("合図音",isOn:$stage.beeps).toggleStyle(.checkbox)
                        Toggle("元の音を消す",isOn:$stage.mutes).toggleStyle(.checkbox)
                        Toggle("声を入れ替える",isOn:$replace).toggleStyle(.checkbox).help("同じ区間にある、声のトラックの音を差し替えます。切ると重ねて置きます。")
                    }.disabled(job.working)
                    if !cue.takes.isEmpty {
                        ScrollView {
                            VStack(spacing:4) {
                                ForEach(Array(cue.takes.enumerated()),id:\.element.id) { n,t in
                                    HStack {
                                        Button { place(cue,t.id) } label:{
                                            HStack { Image(systemName:cue.chosen == t.id ? "largecircle.fill.circle" : "circle").foregroundStyle(cue.chosen == t.id ? Ink.mark : Ink.dim);Text("テイク \(n+1)");Text(p.media(t.media)?.name ?? "素材なし").font(.caption).foregroundStyle(Ink.dim).lineLimit(1) }.contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                        Spacer()
                                        Button("聴く") { place(cue,t.id);stage.picture.player.isMuted = false;listen(cue) }.buttonStyle(QuietButton())
                                    }.padding(.horizontal,8).padding(.vertical,3).background(Ink.panel,in:RoundedRectangle(cornerRadius:6))
                                }
                            }
                        }.frame(maxHeight:112).disabled(busy)
                    }
                    ToolHint("3 回の合図音のあと、線が右端に着いた瞬間に話し始めます。合図音がマイクに入らないよう、ヘッドホンを使ってください。")
                    ToolStatus(job)
                }
            } else { Spacer() }
        }
        .onAppear { stage.picture.show(p);fill();if let c = cue { stage.picture.seek(c.start) } }
        .onChange(of:editor.revision) { stage.picture.show(p) }
        .onDisappear { stage.close() }
    }
    private func screen(_ c:VoiceCue) -> some View {
        PlayerSurface(player:stage.picture.player).frame(maxWidth:.infinity).frame(height:268).background(.black)
            .overlay {
                GeometryReader { g in
                    if stage.phase != .idle,let r = stage.remaining(p.fps) {
                        if r > 0,r <= 2 { Rectangle().fill(.white).frame(width:4).offset(x:(g.size.width-4)*(1-r/2)) }
                        if r <= 0,Double(-r) < p.seconds(c.duration) { Rectangle().strokeBorder(Ink.warn,lineWidth:3) }
                    }
                }.allowsHitTesting(false)
            }
            .overlay(alignment:.bottom) { if !c.text.isEmpty { Text(c.text).font(.system(size:19,weight:.semibold)).multilineTextAlignment(.center).foregroundStyle(.white).padding(8).background(.black.opacity(0.6),in:RoundedRectangle(cornerRadius:6)).padding(10) } }
            .overlay(alignment:.topLeading) { Text(Timecode.smpte(stage.picture.frame,fps:p.fps)).font(.caption.monospacedDigit()).foregroundStyle(.white).padding(5).background(.black.opacity(0.6)) }
            .clipShape(RoundedRectangle(cornerRadius:6))
    }
    private func fill() { character = cue?.character ?? "";line = cue?.text ?? "" }
    private func add(_ r:Range<Int>) { job.perform { try editor.apply("アフレコの区間") { picked = try $0.addVoiceCue(r,character:character,text:"") };fill();return "" } }
    private func fromCaptions(_ t:UUID) { job.perform { var n = 0;try editor.apply("字幕からアフレコの一覧") { n = try $0.voiceCuesFromCaptions(t) };fill();return "\(n) 件を足しました。" } }
    private func listen(_ c:VoiceCue) { stage.picture.show(p);stage.picture.audition(max(0,c.start-p.frames(1))..<min(p.duration,c.range.upperBound+p.frames(0.5))) }
    private func place(_ c:VoiceCue,_ take:UUID) { job.perform { try editor.apply("テイクを選ぶ") { try $0.placeVoiceTake(c.id,take,replaceOriginal:replace) };return "" } }
    private func roll(_ c:VoiceCue,_ rehearse:Bool) {
        job.status = "";job.failure = ""
        let owner = p.id
        stage.start(c,p,rehearse:rehearse,done:{ url,lag in
            job.run("録音を保存しています") { _ in
                guard let m = await MediaImporter.item(url) else { throw StudioError("録音を読み込めません。") }
                guard editor.project.id == owner else { return "" }
                let take = VoiceCue.Take(media:m.id,lag:min(lag,max(0,m.duration-0.05)))
                do {
                    try editor.apply("アフレコ") { p in
                        p.media.append(m)
                        guard let i = p.voiceCues?.firstIndex(where:{ $0.id == c.id }) else { throw StudioError("一覧から台詞が外されています。") }
                        p.voiceCues![i].takes.append(take)
                        try p.placeVoiceTake(c.id,take.id,replaceOriginal:replace)
                    }
                } catch {
                    if !editor.project.media.contains(where:{ $0.id == m.id }) { editor.edit("録音を素材に追加") { $0.media.append(m) } }
                    throw StudioError(error.localizedDescription+" 録音は素材に残しました。")
                }
                return "テイク \(editor.project.voiceCues?.first { $0.id == c.id }?.takes.count ?? 1) を録りました。"
            }
        },failed:{ job.failure = $0 })
    }
}
