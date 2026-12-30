import AVFoundation
import SwiftUI
import KomaCore
import KomaRender

/// 台本の台詞ごとに、どのテイクのどこで話したかを並べて選ぶ
struct ScriptTool:View {
    @Environment(Editor.self) private var editor
    @State private var sceneID:UUID?
    @State private var locale = "ja-JP"
    @State private var job = ToolTask()
    @State private var player = AVPlayer()
    private var p:Project { editor.project }
    private var play:Screenplay? { p.screenplay }
    private var scene:Screenplay.Scene? { play.flatMap { s in sceneID.flatMap(s.scene) ?? s.scenes.first } }
    private var takes:[Screenplay.Take] { play?.takes.filter { $0.scene == scene?.id } ?? [] }
    private var candidates:[MediaItem] { p.media.filter { $0.kind != .photo && $0.hasAudio } }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Button(play == nil ? "台本を読み込む…" : "別の台本…") { load() }.buttonStyle(play == nil ? AnyButtonStyle(MarkButton()) : AnyButtonStyle(QuietButton()))
                if let play {
                    Picker("場面",selection:Binding(get:{ scene?.id },set:{ sceneID = $0;halt() })) {
                        ForEach(play.scenes) { s in Text("\(s.number)　\(s.heading)").tag(Optional(s.id)) }
                    }.labelsHidden()
                    Menu("テイクを照合") {
                        ForEach(candidates) { m in Button(m.name) { match([m],anywhere:false) } }
                        if candidates.count > 1 { Divider();Button("すべての素材から場面を探す") { match(candidates,anywhere:true) } }
                    }.fixedSize().disabled(candidates.isEmpty)
                    Picker("",selection:$locale) { Text("日本語").tag("ja-JP");Text("English").tag("en-US");Text("한국어").tag("ko-KR");Text("中文").tag("zh-CN") }.labelsHidden().frame(width:96).help("話している言葉")
                }
            }.disabled(job.working)
            if let scene {
                HStack(alignment:.top,spacing:12) {
                    GeometryReader { room in ScrollView([.vertical,.horizontal]) { table(scene).frame(minWidth:room.size.width,minHeight:room.size.height,alignment:.topLeading) }.defaultScrollAnchor(.topLeading) }.background(Ink.panel,in:RoundedRectangle(cornerRadius:8))
                    VStack(spacing:8) {
                        PlayerSurface(player:player).frame(width:250,height:141).background(.black).clipShape(RoundedRectangle(cornerRadius:6))
                        ToolHint(takes.isEmpty ? "「テイクを照合」で素材を選ぶと、話し声を台詞と突き合わせます。" : "丸を押すとその台詞を再生し、使うテイクに選びます。選ばない台詞は、評価と一致度の高いテイクを使います。")
                        Button("選んだテイクでつなぐ") {
                            job.perform {
                                try editor.apply("台本からつなぐ") { try $0.assembleScript(scene:scene.id) }
                                return "新しいシーケンスにつなぎました。"
                            }
                        }.buttonStyle(MarkButton()).disabled(takes.isEmpty || job.working)
                        Spacer()
                    }.frame(width:250)
                }
            } else {
                ToolBlock("使える台本") { ToolHint("Final Draft（.fdx）、Fountain（.fountain）、文字だけの台本（.txt）を読み込めます。日本語の台本は「○ 居間（夜）」の柱と、「太郎「おはよう」」の台詞で読み取ります。") }
                Spacer()
            }
            ToolStatus(job)
        }.onDisappear { halt() }
    }
    private func table(_ scene:Screenplay.Scene) -> some View {
        Grid(alignment:.leading,horizontalSpacing:10,verticalSpacing:7) {
            GridRow {
                Text("\(scene.dialogue.count) の台詞").font(.caption).foregroundStyle(Ink.dim)
                ForEach(takes) { t in
                    VStack(spacing:2) {
                        Text(p.media(t.media)?.name ?? "素材なし").lineLimit(1).truncationMode(.middle).font(.system(size:11,weight:.semibold))
                        Text(t.match,format:.percent.precision(.fractionLength(0))).font(.system(size:10).monospacedDigit()).foregroundStyle(Ink.dim)
                    }.frame(width:78).contextMenu { Button("この照合を外す") { editor.edit("照合を外す") { $0.screenplay?.takes.removeAll { $0.id == t.id } } } }
                }
            }
            ForEach(scene.lines) { l in
                GridRow(alignment:.top) {
                    VStack(alignment:.leading,spacing:2) {
                        if l.kind == .dialogue { Text(l.speaker).font(.system(size:11,weight:.semibold)).foregroundStyle(Ink.mark) }
                        Text(l.text).foregroundStyle(l.kind == .dialogue ? Ink.text : Ink.dim).fixedSize(horizontal:false,vertical:true)
                    }.frame(width:300,alignment:.leading)
                    ForEach(takes) { t in
                        if l.kind == .dialogue,let s = t.span(l.id) { mark(l,t,s) } else { Color.clear.frame(width:78,height:1) }
                    }
                }
            }
        }.padding(12)
    }
    private func mark(_ l:Screenplay.Line,_ t:Screenplay.Take,_ s:Screenplay.Span) -> some View {
        let chosen = play?.preferred(l.id)?.id == t.id,fixed = play?.choices[l.id] == t.id
        return Button {
            editor.edit("テイクを選ぶ") { $0.screenplay?.choices[l.id] = t.id }
            listen(l.id,t,s)
        } label:{
            HStack(spacing:4) {
                Image(systemName:chosen ? (fixed ? "largecircle.fill.circle" : "circle.inset.filled") : "circle").foregroundStyle(chosen ? Ink.mark : Ink.dim)
                Text(String(format:"%.1f秒",s.end-s.start)).font(.system(size:10).monospacedDigit()).foregroundStyle(s.match < 0.7 ? Ink.warn : Ink.dim)
            }.frame(width:78).contentShape(Rectangle())
        }.buttonStyle(.plain).help(String(format:"台本との一致 %.0f%%",s.match*100)).accessibilityLabel("\(l.text) \(p.media(t.media)?.name ?? "")")
    }
    private func listen(_ line:UUID,_ t:Screenplay.Take,_ s:Screenplay.Span) {
        guard let m = p.media(t.media) else { return }
        halt()
        player.replaceCurrentItem(with:AVPlayerItem(url:m.url))
        player.currentItem?.forwardPlaybackEndTime = CMTime(seconds:min(m.duration,s.end+0.2),preferredTimescale:48000)
        player.seek(to:CMTime(seconds:max(0,s.start-0.2),preferredTimescale:48000),toleranceBefore:.zero,toleranceAfter:.zero)
        player.play()
    }
    private func halt() { player.pause();player.replaceCurrentItem(with:nil) }
    private func load() {
        guard let url = ToolFile.choose(["fdx","fountain","txt","md"],message:"台本のファイルを選んでください") else { return }
        job.perform {
            let data = try Data(contentsOf:url,options:.mappedIfSafe)
            guard data.count < 50_000_000 else { throw StudioError("台本のファイルが大きすぎます。") }
            var s = try Screenplay.read(data,extension:url.pathExtension)
            if s.title.isEmpty { s.title = url.deletingPathExtension().lastPathComponent }
            editor.edit("台本を読み込む") { $0.screenplay = s }
            sceneID = nil
            return "\(s.scenes.count) 場面、台詞 \(s.scenes.reduce(0) { $0+$1.dialogue.count }) を読み込みました。"
        }
    }
    private func match(_ items:[MediaItem],anywhere:Bool) {
        let target = anywhere ? nil : scene?.id,code = locale
        job.run("話し声を聞き取っています") { progress in
            var made = 0,missed = [String]()
            for (i,m) in items.enumerated() {
                try Task.checkCancellation()
                job.status = "聞き取り中　\(m.name)"
                let cues = try await Transcriber.transcribe(m,locale:Locale(identifier:code),wordTimes:true) { _ in }
                try Task.checkCancellation()
                var found = false
                editor.edit("テイクの照合",merging:i > 0) { p in found = p.screenplay?.attach(m,cues,scene:target) != nil }
                if found { made += 1 } else { missed.append(m.name) }
                progress(Double(i+1)/Double(items.count))
            }
            if made == 0 { throw StudioError("台本と合う話し声が見つかりませんでした。場面と言葉の設定を確かめてください。") }
            return "\(made) 本を照合しました。"+(missed.isEmpty ? "" : "見つからなかった素材　\(missed.prefix(3).joined(separator:"、"))\(missed.count > 3 ? " ほか" : "")")
        }
    }
}
/// 条件でボタンの見た目を替える
struct AnyButtonStyle:ButtonStyle {
    private let make:(Configuration)->AnyView
    init<S:ButtonStyle>(_ s:S) { make = { AnyView(s.makeBody(configuration:$0)) } }
    func makeBody(configuration:Configuration) -> some View { make(configuration) }
}
