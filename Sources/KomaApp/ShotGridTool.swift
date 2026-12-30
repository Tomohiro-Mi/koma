import AppKit
import KomaCore
import KomaRender
import SwiftUI

struct ShotGridTool:View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var track:UUID?
    @State private var page = 0
    @State private var fraction = 0.5
    @State private var selected = Set<UUID>()
    @State private var cards = [UUID:ShotGallery.Sample]()
    @State private var reference:UUID?
    @State private var still:CGImage?
    @State private var stillName = ""
    @State private var amount = 0.8
    @State private var job = ToolTask()
    @State private var proposals = [UUID:GradeNode]()
    @State private var original = false
    @State private var waiting = false
    @State private var failed = Set<UUID>()
    private let perPage = 12
    private var p:Project { editor.project }
    private var tracks:[Track] { p.videoTracks.filter { !$0.isHidden && !$0.isLocked && !$0.clips.isEmpty } }
    private var shots:[Clip] {
        let row = tracks.first(where:{$0.id == track}) ?? tracks.first
        return (row?.clips ?? []).filter { $0.isEnabled && !$0.isPlaceholder && $0.content != .adjustment }
    }
    private var current:[Clip] { Array(shots.dropFirst(page*perPage).prefix(perPage)) }
    private var pages:Int { max(1,(shots.count+perPage-1)/perPage) }
    private var viewID:String { "\(track?.uuidString ?? "")-\(page)-\(fraction)-\(original)-\(proposals.count)-\(amount)" }
    private var enabled:Bool { !selected.subtracting(reference.map{[$0]} ?? []).isEmpty && (selected.count > 1 || reference != nil || still != nil) }
    var body:some View {
        if !tracks.isEmpty {
            HStack(spacing:10) {
                Picker("映像",selection:$track) {
                    ForEach(tracks) { t in Text(t.name).tag(Optional(t.id)) }
                }.labelsHidden().frame(maxWidth:167)
                Picker("代表コマ",selection:$fraction) {
                    Text("頭付近").tag(0.15);Text("中央").tag(0.5);Text("末尾付近").tag(0.85)
                }.pickerStyle(.segmented).labelsHidden().frame(width:222)
                Spacer()
                Button("全選択") { selected = Set(shots.map(\.id)) }.buttonStyle(QuietButton())
                Button("解除") { selected = [] }.buttonStyle(QuietButton())
                Text("\(selected.count) 本").monospacedDigit()
            }.disabled(job.working)
            ScrollView {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:10),count:4),spacing:12) {
                    ForEach(current) { c in cell(c) }
                }.padding(2)
            }.frame(maxHeight:.infinity).disabled(job.working)
            HStack {
                IconButton(symbol:"chevron.left",name:"前の 12 本",isEnabled:page > 0) { page -= 1 }
                Text("\(page+1) / \(pages)").monospacedDigit()
                IconButton(symbol:"chevron.right",name:"次の 12 本",isEnabled:page+1<pages) { page += 1 }
                if waiting { ProgressView().controlSize(.small) }
                Spacer()
                if let still {
                    Image(decorative:still,scale:1).resizable().scaledToFit().frame(width:62,height:34)
                    Text(stillName).lineLimit(1)
                } else {
                    Text(reference == nil ? "選択した絵の中央値に寄せます" : "星のカットに合わせます").foregroundStyle(Ink.dim)
                }
                if reference != nil || still != nil {
                    Button("基準を外す") { reference = nil;still = nil }.buttonStyle(QuietButton())
                }
                Button("画像を基準に…") { choose() }.buttonStyle(QuietButton())
            }.disabled(job.working)
            HStack {
                StudioSlider("強さ",$amount,0...1,percent:true).frame(maxWidth:230)
                if !proposals.isEmpty { Toggle("補正前",isOn:$original) }
                Spacer()
                Button("色合わせを試す") { match() }.buttonStyle(QuietButton()).disabled(!enabled)
                Button("\(proposals.count) 本に適用") { apply() }.buttonStyle(MarkButton()).disabled(proposals.isEmpty)
            }.disabled(job.working)
            ToolStatus(job)
                .onAppear {
                    track = tracks.first(where:{ row in row.clips.contains { editor.selection.contains($0.id) } })?.id ?? tracks.first?.id
                    job.status = "画像で選択、星で基準を指定します。上のトラックは隠して比較します。"
                }
                .onChange(of:track) {
                    let ids = Set(shots.map(\.id)),existing = editor.selection.intersection(ids)
                    selected = existing.count < 2 ? ids : existing;reference = nil;page = 0;proposals = [:]
                }
                .onChange(of:fraction) { proposals = [:] }
                .onChange(of:selected) { proposals = [:] }
                .onChange(of:reference) { proposals = [:] }
                .task(id:viewID) { await refresh() }
        } else { ToolHint("ロックされていない映像トラックにカットを並べてください。") }
    }
    private func cell(_ c:Clip) -> some View {
        let on = selected.contains(c.id),star = reference == c.id
        return VStack(spacing:5) {
            Button {
                if on { selected.remove(c.id) } else { selected.insert(c.id) }
            } label: {
                ZStack {
                    Color.black
                    if let card = cards[c.id] { Image(decorative:card.image,scale:1).resizable().scaledToFit() }
                    else if failed.contains(c.id) { Text("読み込み不可").font(.caption).foregroundStyle(Ink.warn) }
                    if on { Image(systemName:"checkmark.circle.fill").foregroundStyle(Ink.mark,.black).padding(5).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading) }
                }.frame(height:86).clipShape(RoundedRectangle(cornerRadius:5))
                    .overlay(RoundedRectangle(cornerRadius:5).stroke(star ? .orange : (on ? Ink.mark : Ink.line),lineWidth:star ? 2 : 1))
            }.buttonStyle(.plain)
            HStack(spacing:4) {
                Button { still = nil;reference = star ? nil : c.id } label: { Image(systemName:star ? "star.fill" : "star").foregroundStyle(star ? .orange : Ink.dim) }.buttonStyle(.plain).help("この絵を基準にする")
                Text(Timecode.smpte(c.start,fps:p.fps)).font(.system(size:10).monospacedDigit()).foregroundStyle(Ink.dim)
                Spacer()
                if let s = cards[c.id] { Text(s.stats.brightness,format:.percent.precision(.fractionLength(0))).font(.caption).monospacedDigit().help("平均の明るさ") }
            }
        }.help(c.name)
    }
    private var graded:[UUID:GradeNode] { proposals.mapValues { var n = $0; n.strength = amount;return n } }
    private func refresh() async {
        waiting = true
        do {
            try await Task.sleep(for:.milliseconds(125))
            var draft = p
            if !original { try ShotGallery.apply(graded,to:&draft) }
            let shown = current
            cards = [:];failed = []
            for c in shown {
                try Task.checkCancellation()
                let card = try? await ShotGallery.sample(draft,id:c.id,fraction:fraction,pixels:320)
                try Task.checkCancellation()
                if let card { cards[c.id] = card } else { failed.insert(c.id) }
            }
        } catch { if !Task.isCancelled { job.failure = error.localizedDescription } }
        if !Task.isCancelled { waiting = false }
    }
    private func choose() {
        guard let file = ToolFile.choose(["png","jpg","jpeg","heic","tif","tiff"]) else { return }
        job.perform {
            guard let value = ImageStore.load(file.path,maxPixel:720) else { throw StudioError("画像を読み込めませんでした。") }
            reference = nil;still = value;stillName = file.lastPathComponent;proposals = [:]
            return "基準画像を設定しました。"
        }
    }
    private func match() {
        let ids = selected.union(reference.map { [$0] } ?? [])
        let list = shots.filter { ids.contains($0.id) }
        let goal:ShotGallery.Reference = still.map { .still($0) } ?? reference.map { .shot($0) } ?? .median
        let source = p
        job.run("代表コマの色を比較しています") { report in
            var values = [ShotGallery.Sample]()
            for (i,c) in list.enumerated() {
                try Task.checkCancellation()
                values.append(try await ShotGallery.sample(source,id:c.id,fraction:fraction))
                report(Double(i+1)/Double(list.count)*0.85)
            }
            let inputs = values
            let change = try await Task.detached(priority:.userInitiated) { try ShotGallery.match(inputs,reference:goal) }.value
            try Task.checkCancellation()
            var test = source;try ShotGallery.apply(change,to:&test)
            original = false;proposals = change
            return "変更を確認し、強さを調整してください。適用後もカラーノードで修正できます。"
        }
    }
    private func apply() {
        job.perform {
            try editor.apply("カットの色合わせ") { try ShotGallery.apply(graded,to:&$0) }
            dismiss();return ""
        }
    }
}
