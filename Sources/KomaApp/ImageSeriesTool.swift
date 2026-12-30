import AppKit
import SwiftUI
import KomaCore
import KomaRender

struct ImageSeriesTool:View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var read = false
    @State private var files:ImageSeries.Files?
    @State private var options = ImageSeries()
    @State private var missing = ImageSeries.Missing.error
    @State private var fps:FrameRate = 30
    @State private var signal = VideoSignal.rec709
    @State private var placement = 0
    @State private var range = 0
    @State private var job = ToolTask()
    @State private var saved:URL?
    private var p:Project { editor.project }
    private var span:Range<Int> {
        if range==1,let r=editor.cutRange { return r.clamped(to:0..<p.duration) }
        if range==2,p.duration>0 { let f=editor.playhead.clamped(to:0...(p.duration-1));return f..<(f+1) }
        return 0..<p.duration
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("方向",selection:$read) {
                Text("画像を書き出す").tag(false)
                Text("連番を読み込む").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width:302).disabled(job.working)
                .onChange(of:read) { job.failure="";job.status="";saved=nil }
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    if read { input } else { output }
                }.disabled(job.working)
            }
            ToolStatus(job)
            if let saved { Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }.buttonStyle(QuietButton()) }
        }.onAppear { fps=min(240,p.fps);if p.duration == 0 { read=true } }
    }
    @ViewBuilder private var output:some View {
        ToolBlock("画像と音声") {
            HStack {
                Picker("形式",selection:$options.kind) { ForEach(ImageSeries.Kind.allCases,id:\.self) { Text($0.title) } }
                Picker("範囲",selection:$range) {
                    Text("作品全体").tag(0)
                    if editor.cutRange != nil { Text("I / O").tag(1) }
                    Text("再生位置の 1 枚").tag(2)
                }.frame(width:214)
            }
            HStack {
                Picker("短辺",selection:$options.settings.shortSide) {
                    Text("元の解像度").tag(0)
                    ForEach([540,720,1080,1440,2160],id:\.self) { Text("\($0) px") }
                }
                Picker("色変換",selection:$options.settings.signal) {
                    ForEach(VideoSignal.allCases,id:\.self) { s in
                        Text(s == .standard ? "sRGB" : s.label.components(separatedBy:" · ").first ?? s.label).tag(s)
                    }
                }
            }
            HStack(spacing:18) {
                Toggle("背景を透明に",isOn:$options.alpha).disabled(options.kind == .jpeg)
                Toggle("ミックス音声を WAV で追加",isOn:$options.audio).disabled(range == 2)
            }
            if options.kind == .exr { ToolHint("OpenEXR はリニア sRGB で保存します。色変換はレンダリング中の映像信号に適用されます。") }
            if options.kind == .jpeg { ToolHint("JPEG に透明部分は記録できません。") }
        }
        ToolBlock("ファイル名") {
            HStack {
                TextField("接頭辞",text:$options.prefix)
                Text("開始番号");TextField("番号",value:$options.first,format:.number.grouping(.never)).frame(width:100)
                Stepper("\(options.digits) 桁",value:$options.digits,in:1...12).fixedSize()
            }
            Text(options.filename(options.first)).lineLimit(1).foregroundStyle(Ink.mark).font(.system(.body,design:.monospaced))
        }
        let size=options.settings.size(for:p.settings)
        HStack {
            Text("\(Int(size.width)) × \(Int(size.height))　\(span.count) 枚　\(p.fps) fps").monospacedDigit()
            Spacer()
            Button("新しいフォルダに保存…") {
                guard let destination=ToolFile.newDirectory(p.name+" 連番") else { return }
                var s=options;s.settings.range=span;if range==2 { s.audio=false }
                let project=p;saved=nil
                job.run("画像を作成中") { progress in
                    try await s.write(project,to:destination,progress:progress)
                    saved=destination;return "「\(destination.lastPathComponent)」に \(s.settings.range?.count ?? 0) 枚保存しました。"
                }
            }.buttonStyle(MarkButton()).disabled(span.isEmpty)
        }
        ToolHint("すべての画像と音声が完成してからフォルダが現れます。既存のフォルダには追加しません。")
    }
    @ViewBuilder private var input:some View {
        ToolBlock("1　最初の画像を指定") {
            ToolHint("同じフォルダ内で、選んだ番号から同じ命名規則の画像を読み込みます。例　Scene_099.png、Scene_100.png")
            HStack {
                Button("先頭の画像を選ぶ…") {
                    guard let url=ToolFile.choose(["png","jpg","jpeg","tif","tiff","heic","exr","bmp","dpx"]) else { return }
                    self.files=nil;saved=nil
                    job.run("連番を確認中") { _ in
                        let set=try await ImageSeries.inspect(url)
                        try Task.checkCancellation();self.files=set;return ""
                    }
                }.buttonStyle(QuietButton())
                if let files {
                    Text(files.frames[files.first]?.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\(files.frames.count) 枚　\(Int(files.size.width)) × \(Int(files.size.height))").monospacedDigit()
                }
            }
        }
        if let files {
            ToolBlock("2　透過に対応した ProRes 4444 に変換") {
                HStack {
                    Text("\(files.first) 番から \(files.last) 番まで　欠番 \(files.missing) 枚").foregroundStyle(files.missing>0 ? Ink.warn : Ink.dim)
                    Spacer()
                    Picker("欠番",selection:$missing) {
                        ForEach(ImageSeries.Missing.allCases,id:\.self) { Text($0.rawValue) }
                    }.frame(width:212).disabled(files.missing==0)
                }
                HStack {
                    Picker("fps",selection:$fps) { ForEach(FrameRate.choices+(FrameRate.choices.contains(fps) ? [] : [fps]),id:\.self) { Text($0.description).tag($0) } }.labelsHidden().frame(width:92)
                    Spacer()
                    Picker("色",selection:$signal) {
                        ForEach(VideoSignal.allCases.filter { $0 != .standard },id:\.self) { Text($0.label) }
                    }.frame(width:253)
                }
                Picker("配置",selection:$placement) {
                    Text("素材として追加").tag(0);Text("末尾に追加").tag(1);Text("再生位置に重ねる").tag(2)
                }.pickerStyle(.segmented)
                ToolHint("選んだ場所に新しい MOV を保存し、作品から参照します。奇数の幅・高さは右または下に透明な 1 px を追加します。")
            }
            HStack {
                let count=missing == .skip ? files.frames.count : files.count
                Text(String(format:"%d 枚　%.3f 秒",count,Double(count)/Double(fps))).monospacedDigit()
                Spacer()
                Button("変換して読み込む…") { convert(files) }.buttonStyle(MarkButton())
                    .disabled((files.missing>0 && missing == .error) || !(1...240).contains(fps))
            }
        }
    }
    private func convert(_ set:ImageSeries.Files) {
        guard let url=ToolFile.destination(set.prefix.isEmpty ? "連番" : set.prefix,"mov") else { return }
        let pos=placement
        job.run("連番を動画にしています") { progress in
            try await ImageSeries.convert(set,fps:fps,missing:missing,signal:signal,to:url,progress:progress)
            guard let item=await MediaImporter.item(url) else { throw StudioError("変換した動画を読み込めません。") }
            try Task.checkCancellation()
            if pos==0 { editor.edit("画像連番の読み込み") { $0.media.append(item) } }
            else { editor.addToTimeline([item],at:pos==2 ? editor.playhead : nil,above:pos==2) }
            saved=url
            return "「\(item.name)」を追加しました。"
        }
    }
}

extension ToolFile {
    static func newDirectory(_ name:String) -> URL? {
        let panel=NSSavePanel()
        panel.nameFieldStringValue=name.replacingOccurrences(of:"/",with:"-")
        panel.prompt="作成";panel.message="新しいフォルダ名を入力してください。"
        return panel.ask()
    }
}
