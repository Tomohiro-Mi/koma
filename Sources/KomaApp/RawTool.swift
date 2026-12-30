import SwiftUI
import KomaCore
import KomaRender

/// シネマカメラの RAW を、編集できる ProRes 4444 に現像する
struct RawTool:View {
    @Environment(Editor.self) private var editor
    @AppStorage("rawToolFolder") private var folder = ""
    @State private var source:URL?
    @State private var reel:CameraRaw.Sequence?
    @State private var fps = FrameRate.film
    @State private var look = RawDevelop()
    @State private var custom = false
    @State private var kelvin = 5600.0
    @State private var still:CGImage?
    @State private var position = 0.0
    @State private var job = ToolTask()
    private var kind:CameraRaw.Kind? { source.map(CameraRaw.Kind.of) }
    private var develop:RawDevelop { var v = look;v.temperature = custom ? kelvin : nil;return v }
    private var shown:URL? { reel.flatMap { s in let n = s.files.first+Int((Double(s.files.count-1)*position).rounded());return s.files.frames[n] ?? s.files.frames[s.files.first] } }
    private var ready:Bool { switch kind { case .dng:reel != nil;case .red,.arri:kind.flatMap { CameraRaw.tool($0,folder:folder) } != nil;default:false } }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                ToolBlock("RAW の素材") {
                    HStack {
                        Button("素材を選ぶ…") { choose() }.buttonStyle(source == nil ? AnyButtonStyle(MarkButton()) : AnyButtonStyle(QuietButton()))
                        if let source { Text(source.lastPathComponent).lineLimit(1).truncationMode(.middle) }
                        Spacer()
                        if let reel { Text("\(reel.files.frames.count) コマ　\(Int(reel.files.size.width)) × \(Int(reel.files.size.height))").monospacedDigit().foregroundStyle(Ink.dim) }
                    }
                    if source == nil { ToolHint("CinemaDNG は先頭の DNG を選びます。RED（R3D）と ARRI（MXF・ARI・ARX）は、各社の無料ツールを使って変換します。") }
                }.disabled(job.working)
                if kind == .dng,let reel {
                    HStack(alignment:.top,spacing:12) {
                        VStack(spacing:6) {
                            ZStack { Color.black;if let still { Image(decorative:still,scale:1).resizable().scaledToFit() } else { ProgressView().controlSize(.small) } }
                                .frame(width:330,height:200).clipShape(RoundedRectangle(cornerRadius:6))
                            if reel.files.count > 1 { Slider(value:$position).controlSize(.small).frame(width:330) }
                        }
                        ToolBlock("現像") {
                            StudioSlider("露出",$look.exposure,-4...4,step:0.05)
                            Toggle("色温度を決める",isOn:$custom).toggleStyle(.checkbox)
                            if custom { StudioSlider("K",$kelvin,2000...12000,step:50);StudioSlider("緑 – 紫",$look.tint,-100...100,step:1) }
                            Toggle("ノイズを減らす",isOn:$look.denoise).toggleStyle(.checkbox)
                            Picker("仕上げ",selection:$look.scene) { Text("ACEScct（後で色を整える）").tag(true);Text("Rec.709（すぐ使う）").tag(false) }
                            Picker("コマ数",selection:$fps) { ForEach(FrameRate.choices+(FrameRate.choices.contains(fps) ? [] : [fps]),id:\.self) { Text("毎秒 \($0.description)").tag($0) } }
                        }
                    }.disabled(job.working)
                    if reel.files.missing > 0 { ToolHint("\(reel.files.missing) コマ抜けています。直前の絵で埋めます。",warning:true) }
                }
                if kind == .red || kind == .arri {
                    ToolBlock(kind == .red ? "RED の REDline" : "ARRI の art-cmd") {
                        let found = kind.flatMap { CameraRaw.tool($0,folder:folder) }
                        ToolHint(found.map { "使うツール　\($0.path)" } ?? (kind == .red ? "見つかりません。RED の公式サイトから REDCINE-X PRO を入れてください。" : "見つかりません。ARRI の公式サイトから ARRI Reference Tool CMD を入れてください。"),warning:found == nil)
                        Button("ツールのあるフォルダ…") {
                            let panel = NSOpenPanel();panel.canChooseDirectories = true;panel.canChooseFiles = false
                            if let u = panel.ask() { folder = u.path }
                        }.buttonStyle(QuietButton())
                        ToolHint(kind == .red ? "Log3G10・REDWideGamutRGB の ProRes 4444 にし、作品の色管理にも登録します。" : "撮影時の LogC の ProRes 4444 にし、作品の色管理にも登録します。MXF から MOV に移すために FFmpeg も使います。")
                    }.disabled(job.working)
                }
                if kind == .system,source != nil { ToolHint("この形式の現像には対応していません。Blackmagic RAW や Canon・Sony・Nikon の RAW は、カメラメーカーのソフトで ProRes 4444 の Log に書き出してから読み込んでください。macOS 用の「メディア機能拡張」が入っていれば、普通の動画として読み込めることがあります。",warning:true) }
                HStack {
                    Spacer()
                    Button("現像して素材に追加…") { convert() }.buttonStyle(MarkButton()).disabled(!ready || job.working)
                }
                ToolStatus(job)
            }.padding(18)
        }.task(id:"\(shown?.path ?? "")\(develop)") {
            guard let shown else { still = nil;return }
            try? await Task.sleep(for:.milliseconds(180))
            guard !Task.isCancelled else { return }
            let v = develop
            if let made = try? await CameraRaw.preview(shown,v),!Task.isCancelled { still = made }
        }
    }
    private func choose() {
        guard let url = ToolFile.choose(["dng","r3d","mxf","ari","arx","braw","crm","nev"],message:"RAW の素材を選んでください") else { return }
        source = url;reel = nil;still = nil;position = 0
        guard CameraRaw.Kind.of(url) == .dng else { return }
        job.run("連番を確認しています") { _ in
            let found = try await CameraRaw.inspect(url)
            try Task.checkCancellation()
            reel = found;fps = found.fps ?? editor.project.fps
            return found.fps == nil ? "コマ数の記録がないため、作品と同じにしました。" : ""
        }
    }
    private func convert() {
        guard let source,let kind,let url = ToolFile.destination(kind == .dng ? (reel?.files.prefix.trimmingCharacters(in:CharacterSet(charactersIn:"_-. ")) ?? "RAW") : source.deletingPathExtension().lastPathComponent,"mov") else { return }
        let v = develop,rate = fps,files = reel?.files,place = folder
        job.run("現像しています") { progress in
            let space:String?
            if kind == .dng,let files {
                try await ImageSeries.convert(files,fps:rate,missing:.hold,develop:v,to:url,progress:progress)
                space = v.scene ? ColorFlow.working : nil
            } else { space = try await CameraRaw.convert(source,kind:kind,folder:place,to:url,progress:progress) }
            guard let item = await MediaImporter.item(url) else { throw StudioError("現像した動画を読み込めません。") }
            var flow = editor.project.colorFlow ?? ColorFlow()
            if let space { flow.sources[item.id] = space;flow.enabled = true;flow = try await flow.prepared() }
            try Task.checkCancellation()
            editor.edit("RAW の現像") { $0.media.append(item);if space != nil { $0.colorFlow = flow } }
            return "「\(item.name)」を素材に追加しました。"
        }
    }
}
