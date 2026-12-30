import SwiftUI
import KomaCore

extension EditTool {
    enum Target {
        case visual,video,sound,moving,title,all
        func allows(_ c:Clip,track:TrackKind,media:MediaItem?) -> Bool {
            switch self {
            case .all:return true
            case .visual:return track == .video
            case .video:return track == .video && media?.kind == .video && !c.isFrozen
            case .title:return c.isTitle
            case .sound:return media?.hasAudio == true && c.audibleTime
            case .moving:return !c.isFrozen && (media?.kind == .video || media?.kind == .audio)
            }
        }
    }
    var targetKind:Target? {
        switch self {
        case .shots:return .video
        case .retime:return .moving
        case .typography:return .title
        case .precision,.replacement,.sequence:return .all
        case .dialogue,.patch,.arrange,.units,.spectrum:return .sound
        case .lens,.paint,.pins,.matchmove,.portrait,.controls,.flow,.keyer,.layers,.mask,.vectors,.stage,.grade,.chart,.roto:return .visual
        default:return nil
        }
    }
}

struct ToolTarget:View {
    let kind:EditTool.Target
    let reset:()->Void
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var open = false
    private var label:String {
        if editor.selection.count > 1 { return "選択中の \(editor.selection.count) 本" }
        let c = editor.single
        guard let c else { return "クリップを選択" }
        return c.name.isEmpty ? c.title?.texts.first ?? "クリップを変更":c.name
    }
    var body:some View {
        Button { open = true } label:{
            HStack(spacing:6) {
                Image(systemName:"timeline.selection")
                Text(label).lineLimit(1).truncationMode(.middle).frame(maxWidth:155,alignment:.leading)
                Image(systemName:"chevron.down").font(.caption2)
            }.font(.system(size:12))
        }.buttonStyle(QuietButton()).help("タイムライン上の対象を選び直す")
            .popover(isPresented:$open,arrowEdge:.bottom) {
                ClipFinder(kind:kind) { id in
                    open = false
                    draft.proceed {
                        if let id,let c = editor.project.clip(id) {
                            editor.selection = [id]
                            if !c.range.contains(editor.playhead) { editor.playback.seek(c.start) }
                        } else {
                            editor.selection = []
                        }
                        reset()
                    }
                }
            }
    }
}

private struct ClipFinder:View {
    let kind:EditTool.Target
    let choose:(UUID?)->Void
    @Environment(Editor.self) private var editor
    @State private var search = ""
    @State private var lane:UUID?
    @FocusState private var focused:Bool
    private struct Row:Identifiable {
        let id:UUID
        let label:String
        let track:String
        let time:String
        let active:Bool
    }
    private var rows:[Row] {
        let p = editor.project
        let media = Dictionary(p.media.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        let words = search.split(whereSeparator:\.isWhitespace).map(String.init)
        var result = [Row]()
        for t in p.tracks where !t.isLocked && (lane == nil || t.id == lane) {
            for c in t.clips {
                let m = c.mediaID.flatMap { media[$0] }
                guard kind.allows(c,track:t.kind,media:m) else { continue }
                let label = c.name.isEmpty ? c.title?.texts.first ?? m?.name ?? t.name:c.name
                let tc = Timecode.smpte(c.start,fps:p.fps)
                if !words.isEmpty {
                    let all = [label,t.name,tc,m?.name ?? "",c.title?.texts.joined(separator:" ") ?? ""].joined(separator:" ")
                    if !words.allSatisfy({ all.localizedCaseInsensitiveContains($0) }) { continue }
                }
                result.append(Row(id:c.id,label:label,track:t.name,time:tc,active:c.range.contains(editor.playhead)))
            }
        }
        return result.filter(\.active)+result.filter { !$0.active }
    }
    var body:some View {
        let matches = rows
        VStack(alignment:.leading,spacing:10) {
            TextField("名前・文字・タイムコードで検索",text:$search).focused($focused)
                .onSubmit { if let c = matches.first { choose(c.id) } }
            HStack {
                Picker("トラック",selection:$lane) {
                    Text("全トラック").tag(nil as UUID?)
                    ForEach(editor.project.tracks.filter { !$0.isLocked }) { Text($0.name).tag(Optional($0.id)) }
                }.labelsHidden().frame(maxWidth:190)
                Spacer()
                Text("\(matches.count) 本").foregroundStyle(Ink.dim)
                Button("選択解除") { choose(nil) }.buttonStyle(QuietButton())
            }
            if matches.isEmpty {
                ToolHint("対象のクリップが見つかりません。検索条件、トラックのロック、素材の種類を確認してください。").frame(minHeight:66)
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:3) {
                        ForEach(matches) { row in
                            Button { choose(row.id) } label:{
                                HStack(spacing:7) {
                                    Image(systemName:editor.selection.contains(row.id) ? "checkmark.circle.fill":(row.active ? "play.fill":"circle"))
                                        .foregroundStyle(row.active || editor.selection.contains(row.id) ? Ink.mark:Ink.dim).frame(width:14)
                                    Text(row.time).monospacedDigit().font(.caption)
                                    Text(row.track).foregroundStyle(Ink.dim).frame(maxWidth:92,alignment:.leading)
                                    Text(row.label).truncationMode(.middle)
                                    Spacer(minLength:0)
                                }.lineLimit(1).padding(.horizontal,5).frame(height:29).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(height:min(312,CGFloat(matches.count)*32))
            }
        }.padding(14).font(.system(size:12)).foregroundStyle(Ink.text).background(Ink.panel).frame(width:414)
            .onAppear { focused = true }
    }
}
