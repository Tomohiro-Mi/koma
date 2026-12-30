import AppKit
import CoreImage
import KomaCore
import KomaRender
import SwiftUI

struct ChartTool:View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var chart = ColorChart.sample
    @State private var label = "Koma 24 色"
    @State private var bounds = Contour(.box,rect:UnitRect(0.17,0.12,0.66,0.76))
    @State private var report:ColorChart.Result?
    @State private var still:CGImage?
    @State private var job = ToolTask()
    @State private var strength = 1.0
    @State private var showPoints = true
    @State private var original = false
    @State private var frame = 0
    @State private var ready = false
    private var p:Project { editor.project }
    private var clip:Clip? { editor.visualTarget ?? editor.selectedClips.first(where:{ c in p.locate(c.id).map { p.tracks[$0.track].kind == .video } ?? false }) }
    private var targets:[Clip] {
        if editor.selection.isEmpty { return clip.map { [$0] } ?? [] }
        return p.videoTracks.filter { !$0.isLocked }.flatMap(\.clips).filter { editor.selection.contains($0.id) }
    }
    private var changes:[UUID:GradeNode] {
        guard let report else { return [:] }
        return Dictionary(uniqueKeysWithValues:targets.map { c in
            var n = report.node;n.strength = strength;n.id = UUID()
            return (c.id,n)
        })
    }
    private var gradePreview:CGImage? {
        guard let still,let report,!original else { return still }
        let size = CGSize(width:still.width,height:still.height)
        var node = report.node;node.strength = strength
        var graph = ColorGraph();graph.nodes = [node]
        let renderer = FrameRenderer.shared
        return renderer.cgImage(renderer.colorGraph(CIImage(cgImage:still),graph,seconds:0,size:size),size:size)
    }
    var body:some View {
        HStack {
            Text(label).lineLimit(1)
            Spacer()
            Button("RGB 表を開く…") { read() }.buttonStyle(QuietButton())
            Button("見本を保存…") { saveReference() }.buttonStyle(QuietButton())
        }
        HStack(alignment:.top,spacing:14) {
            VStack(alignment:.leading,spacing:12) {
                if let c = clip {
                    ZStack {
                        Color.black
                        if let image = gradePreview {
                            Image(decorative:image,scale:1).resizable().scaledToFit()
                                .overlay { if showPoints { handles } }
                        } else { ProgressView().controlSize(.small) }
                    }.clipShape(RoundedRectangle(cornerRadius:7)).frame(maxHeight:300)
                    ClipScrubber(clip:c,fps:p.fps,frame:$frame)
                    HStack {
                        Toggle("四隅を調整",isOn:$showPoints)
                        Spacer()
                        Toggle("変更前",isOn:$original).disabled(report == nil)
                        Button("全画面") { bounds = Contour(.box,rect:UnitRect(0,0,1,1)) }.buttonStyle(QuietButton())
                    }
                    ToolHint("左上から時計回りに、白い点を見本の外側の四隅に合わせます。小さな丸が各色の中心にあることを確認してください。")
                } else { ToolHint("チャートの映った動画か写真を選択します。先に「見本を保存」で 24 色の PNG を作れます。") }
                Spacer(minLength:0)
            }.frame(maxWidth:.infinity)
            ScrollView {
                VStack(spacing:10) {
                    ToolBlock("基準色") {
                        grid(chart)
                        ToolHint("6 列 × 4 行のチャート用です。独自の見本は左上から行順に 24 行、各行に 0〜255 の R,G,B を書いた CSV で指定できます。")
                    }
                    ToolBlock("計測と RGB 補正") {
                        Button("このコマから補正を計算") { estimate() }.buttonStyle(QuietButton(wide:true)).disabled(still == nil)
                        if let r = report {
                            grid(r.measured)
                            Text("補正前の読み取り値").font(.caption).foregroundStyle(Ink.dim)
                            Text("RGB 誤差　\(r.before*255,format:.number.precision(.fractionLength(1))) → \(r.after*255,format:.number.precision(.fractionLength(1)))").monospacedDigit()
                            StudioSlider("強さ",$strength,0...1,percent:true)
                            ToolHint("誤差は強さ 100% のときの RGB の二乗平均平方根です。照明や印刷、反射によって結果は変わります。")
                        }
                    }
                }
            }.frame(width:282)
        }
        HStack {
            ToolStatus(job);Spacer()
            Button("選択中の \(targets.count) 本に適用") { apply() }.buttonStyle(MarkButton()).disabled(targets.isEmpty || report == nil)
        }
        .onAppear { if let c = clip { frame = editor.playhead.clamped(to:c.start...(c.end-1)) }; ready = true }
        .onChange(of:bounds) { report = nil }
        .task(id:"\(frame)-\(ready)") {
            guard ready,let clip else { return }
            still = nil;report = nil
            do {
                try await Task.sleep(for:.milliseconds(90))
                let s = try await ShotGallery.sample(p,id:clip.id,fraction:Double(frame-clip.start)/Double(max(1,clip.duration-1)),pixels:1200)
                try Task.checkCancellation()
                still = s.image;job.failure = ""
            } catch { if !Task.isCancelled { job.failure = error.localizedDescription } }
        }
    }
    private var handles:some View {
        GeometryReader { g in
            if let centers = try? ColorChart.centers(bounds) {
                ForEach(centers.indices,id:\.self) { i in
                    Circle().stroke(.white,lineWidth:1).frame(width:8,height:8)
                        .background(Circle().stroke(.black,lineWidth:3)).position(x:centers[i].x*g.size.width,y:centers[i].y*g.size.height)
                        .allowsHitTesting(false)
                }
            }
            ContourHandles(shape:$bounds,perspective:true)
        }
    }
    private func grid(_ list:[RGBA]) -> some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:6),spacing:4) {
            ForEach(list.indices,id:\.self) { i in
                RoundedRectangle(cornerRadius:3).fill(Color(list[i])).frame(height:22).help(list[i].hex)
            }
        }
    }
    private func read() {
        guard let file = ToolFile.choose(["csv","txt","tsv"]) else { return }
        job.perform {
            chart = try ColorChart.read(Data(contentsOf:file,options:.mappedIfSafe))
            label = file.lastPathComponent;report = nil;return "基準色を置き換えました。"
        }
    }
    private func saveReference() {
        job.perform {
            let cg = try ColorChart.picture(chart)
            guard let data = NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:]) else { throw CocoaError(.fileWriteUnknown) }
            return try ToolFile.save(data,"Koma-24","png") ?? ""
        }
    }
    private func estimate() {
        guard let still else { return }
        job.perform {
            report = try ColorChart.calibrate(still,corners:bounds,target:chart)
            strength = 1;showPoints = false;original = false
            return "補正の結果を確認してください。"
        }
    }
    private func apply() {
        job.perform {
            let nodes = changes
            try editor.apply("チャート補正") { try ShotGallery.apply(nodes,to:&$0) }
            dismiss();return ""
        }
    }
}
