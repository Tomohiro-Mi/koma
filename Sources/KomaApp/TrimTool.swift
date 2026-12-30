import SwiftUI
import KomaCore

struct TrimTool:View {
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @State private var selected:Set<UUID> = []
    @State private var method = TrimMethod.roll
    @State private var sync = true
    @State private var amount = 0
    @State private var status = ""
    @State private var loop = 2
    @State private var name = ""
    @State private var lane:UUID?
    @State private var focus:UUID?
    @State private var loaded = false
    @State private var token = 0
    private var p:Project { editor.project }
    private struct Boundary:Identifiable {
        let clip:Clip
        let lane:UUID
        let track:String
        let frame:Int
        let name:String
        var id:UUID { clip.id }
    }
    private var all:[Boundary] {
        var a = [Boundary]()
        for t in p.tracks where !t.isLocked {
            for (i,c) in t.clips.enumerated() {
                if method == .roll || method == .slide {
                    guard i > 0,t.clips[i-1].end == c.start else { continue }
                    if method == .slide && (i+1 == t.clips.count || t.clips[i+1].start != c.end) { continue }
                } else if method == .slip && c.mediaID == nil && c.sequenceID == nil { continue }
                let label = c.name.isEmpty ? c.title?.texts.first ?? "クリップ":c.name
                a.append(Boundary(clip:c,lane:t.id,track:t.name,frame:method.boundary(c),name:label))
            }
        }
        return a.sorted { $0.frame < $1.frame }
    }
    private var request:TrimBatch { TrimBatch(selected,method:method,frames:amount,sync:sync) }
    private func load(_ auto:Bool) {
        let rows = all
        let a = rows.filter { editor.selection.contains($0.id) }
        if auto && a.isEmpty && !editor.selection.isEmpty && method == .roll { method = .rippleEnd;return }
        let nearest = (a.isEmpty ? rows:a).min { abs($0.frame-editor.playhead) < abs($1.frame-editor.playhead) }
        selected = a.isEmpty ? Set([nearest?.id].compactMap { $0 }):Set(a.map(\.id))
        focus = nearest?.id;amount = 0;token += 1;loaded = true;draft.dirty = false
    }
    var body:some View {
        let rows = all
        let pivot = rows.first(where:{ $0.id == focus }) ?? rows.first(where:{ selected.contains($0.id) })
        let result = Result { try request.applying(to:p) }
        let preview = (try? result.get()) ?? p
        let current = pivot.flatMap { preview.clip($0.id) }
        let frame = current.map(method.boundary) ?? editor.playhead
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:9) {
                Picker("操作",selection:$method) {
                    ForEach(TrimMethod.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width:160)
                Text(method.detail).font(.system(size:12)).foregroundStyle(Ink.dim).lineLimit(2).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
            }
            if let c = current {
                let f = frame.clamped(to:0...max(0,preview.duration-1))
                let before = method == .slip || method == .slide ? c.start:max(0,frame-1)
                let after = method == .slip || method == .slide ? c.end-1:f
                let length = loop*preview.fps
                let range = max(0,f-length)..<min(preview.duration,f+length)
                HStack(spacing:10) {
                    VStack(alignment:.leading,spacing:5) {
                        DraftPreview(project:preview,frame:before,pixels:640,version:token,range:range)
                        Text((method == .slip || method == .slide ? "始点  ":"直前  ")+Timecode.smpte(before,fps:p.fps))
                    }
                    VStack(alignment:.leading,spacing:5) {
                        ToolStill(project:preview,frame:after,pixels:640,version:token)
                        HStack {
                            Text((method == .slip || method == .slide ? "終点  ":"直後  ")+Timecode.smpte(after,fps:p.fps))
                            Spacer()
                            Stepper("前後 \(loop) 秒",value:$loop,in:1...30).fixedSize()
                        }
                    }
                }.font(.system(size:11).monospacedDigit()).frame(minHeight:117,maxHeight:204)
            } else { ToolHint("一覧から調整する位置を選んでください。選択した並びで使えない操作は対象から外れます。") }
            HStack(spacing:7) {
                bump(-p.fps.base,"−1 秒")
                bump(-1,"−1")
                TextField("コマ",value:Binding(get:{amount},set:{amount = $0.clamped(to:-100000000...100000000)}),format:.number.grouping(.never))
                    .frame(width:65).multilineTextAlignment(.trailing).monospacedDigit().accessibilityLabel("動かすコマ数")
                Text("コマ").font(.caption)
                bump(1,"＋1")
                bump(p.fps.base,"＋1 秒")
                Spacer()
                if method.ripple { Toggle("他の行も同期",isOn:$sync).toggleStyle(.checkbox).font(.caption) }
                Button("戻す") { amount = 0 }.buttonStyle(QuietButton())
                Button("反映") { save(preview,frame) }.buttonStyle(MarkButton())
                    .disabled(amount == 0 || selected.isEmpty || (try? result.get()) == nil)
            }
            if case .failure(let e) = result,!selected.isEmpty {
                HStack {
                    ToolHint(e.localizedDescription,warning:true)
                    Spacer()
                    Button("可能なところまで") { amount = request.clamped(to:p).amount }.buttonStyle(QuietButton())
                }
            } else {
                let diff = preview.duration-p.duration
                HStack {
                    Text("\(selected.count) 点　作品全体 \(Timecode.smpte(preview.duration,fps:p.fps))　"+String(format:"%+d コマ",diff))
                    Spacer();Text(status).lineLimit(1)
                }.font(.caption.monospacedDigit()).foregroundStyle(Ink.dim)
            }
            Divider()
            HStack {
                TextField("クリップを検索",text:$name)
                Picker("行",selection:$lane) {
                    Text("全トラック").tag(UUID?.none)
                    ForEach(p.tracks.filter { !$0.isLocked }) { Text($0.name).tag(Optional($0.id)) }
                }.labelsHidden().frame(width:130)
                Button("同じ時刻を選ぶ") {
                    if let f = pivot?.frame { selected = Set(rows.filter { $0.frame == f }.map(\.id)) }
                }.buttonStyle(QuietButton()).disabled(pivot == nil)
                Button("選択解除") { selected.removeAll();focus = nil;amount = 0 }.buttonStyle(QuietButton())
            }
            let visible = rows.filter { r in (lane == nil || r.lane == lane) && (name.isEmpty || r.name.localizedCaseInsensitiveContains(name)) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:3) {
                        ForEach(visible) { r in row(r) }
                    }
                }.onChange(of:method,initial:true) { if let focus { proxy.scrollTo(focus,anchor:.center) } }
                    .onChange(of:loaded) { if let focus { proxy.scrollTo(focus,anchor:.center) } }
            }.frame(minHeight:58,maxHeight:.infinity)
            if method.ripple { ToolHint(sync ? "ほかの行は同じ区間を削除、または空白を挿入します。トラック名を右クリックして「時刻固定」にした行は除きます。":"選択した行だけ調整します。他の行との同期が変わります。") }
        }.onAppear { if !loaded { load(true) } }
            .onChange(of:method) { _,_ in load(false) }
            .onChange(of:request) {
                draft.label = "トリム";draft.dirty = amount != 0 && !selected.isEmpty
                if amount != 0 { status = "" }
                token += 1
            }
            .onChange(of:focus) { token += 1 }
    }
    private func row(_ r:Boundary) -> some View {
        HStack(spacing:9) {
            Toggle("",isOn:Binding(get:{ selected.contains(r.id) },set:{ yes in
                if yes { selected.insert(r.id);focus = r.id }
                else { selected.remove(r.id);if focus == r.id { focus = selected.first } }
            })).labelsHidden().toggleStyle(.checkbox).accessibilityLabel(r.name)
            Button {
                if !selected.contains(r.id) { selected.insert(r.id) }
                focus = r.id
            } label:{
                HStack(spacing:10) {
                    Text(Timecode.smpte(r.frame,fps:p.fps)).monospacedDigit().foregroundStyle(focus == r.id ? Ink.mark:Ink.dim)
                    Text(r.track).frame(width:95,alignment:.leading)
                    Text(r.name).truncationMode(.middle)
                    Spacer()
                    Text("\(r.clip.duration) コマ").foregroundStyle(Ink.dim)
                }.frame(height:25).lineLimit(1).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.font(.system(size:12)).padding(.horizontal,8).padding(.vertical,2)
            .background(focus == r.id ? Ink.mark.opacity(0.1):Ink.panel,in:RoundedRectangle(cornerRadius:4)).id(r.id)
    }
    private func bump(_ by:Int,_ label:String) -> some View {
        Button(label) { amount = (amount+by).clamped(to:-100000000...100000000) }.buttonStyle(QuietButton())
    }
    private func save(_ preview:Project,_ frame:Int) {
        guard preview != p else { return }
        editor.edit(method.rawValue+"・\(selected.count) 点") { $0 = preview }
        editor.selection = selected
        editor.playback.seek(min(max(0,frame),max(0,preview.duration-1)))
        amount = 0;token += 1;draft.dirty = false;status = "反映しました"
    }
}
