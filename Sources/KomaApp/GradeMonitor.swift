import KomaCore
import KomaRender
import SwiftUI

struct GradeMonitor:View {
    enum Mode:String,CaseIterable { case result = "結果",split = "比較",input = "入力",mask = "選択範囲",scope = "スコープ" }
    var project:Project
    var clip:Clip
    var graph:ColorGraph
    var index:Int
    var frame:Int
    var version:Int
    @Binding var mode:Mode
    var contour:Binding<Contour>?
    var pick:((RGBA)->Void)?
    @State private var image:CGImage?
    @State private var before:CGImage?
    @State private var scopes:VideoScopes?
    @State private var error = ""
    @State private var loading = true
    @State private var slider = 0.5
    private func sample(_ mode:Mode) -> Project {
        var p = project, g = graph
        if mode == .input || mode == .mask {
            if let l = p.locate(clip.id) {
                for i in p.tracks.indices where i > l.track && p.tracks[i].kind == .video { p.tracks[i].isHidden = true }
            }
            if g.nodes.indices.contains(index) {
                if mode == .input {
                    if let parent = g.nodes[index].input,let j = g.nodes.firstIndex(where:{ $0.id == parent }) {
                        g.nodes = Array(g.nodes.prefix(j+1))
                    } else { g.nodes = [] }
                } else {
                    g.nodes = Array(g.nodes.prefix(index+1))
                    g.nodes[index].kind = .matte;g.nodes[index].enabled = true
                    g.nodes[index].strength = 1;g.nodes[index].keys = []
                }
                g.enabled = true
            }
        }
        p.update(clip.id) { $0.gradeGraph = g }
        return p
    }
    private func view(_ image:CGImage) -> some View {
        Image(decorative:image,scale:1).resizable().scaledToFit()
    }
    var body:some View {
        VStack(spacing:8) {
            Picker("モニター",selection:$mode) {
                ForEach(Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            ZStack {
                Color.black
                if mode == .result && contour == nil {
                    DraftPreview(project:sample(.result),frame:frame,pixels:920,version:version,range:clip.range)
                } else if let image {
                    view(image).overlay {
                        GeometryReader { proxy in
                            let s = proxy.size
                            if mode == .split,let before {
                                view(before).mask(alignment:.leading) { Rectangle().frame(width:s.width*slider) }
                                Rectangle().fill(.white).frame(width:1,height:s.height).offset(x:s.width*slider)
                                Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { v in
                                    slider = (v.location.x/max(s.width,1)).clamped(to:0...1)
                                })
                            } else if mode == .input,let pick {
                                Color.clear.contentShape(Rectangle())
                                    .onTapGesture(coordinateSpace:.local) { v in
                                        guard !loading,let value = ColorSampler.color(in:image,at:CGPoint(x:v.x/max(1,s.width),y:v.y/max(1,s.height))) else { return }
                                        pick(value)
                                    }.help("補正する色をクリック")
                            } else if let contour { ContourHandles(shape:contour) }
                        }
                    }
                }
                if loading && image == nil { ProgressView().controlSize(.small) }
                if !error.isEmpty { Text(error).font(.caption).foregroundStyle(Ink.warn).padding() }
            }.clipShape(RoundedRectangle(cornerRadius:7)).frame(maxHeight:290)
            if mode == .scope, let s = scopes {
                HStack(spacing:4) {
                    view(s.waveform).help("輝度波形")
                    view(s.parade).help("RGB パレード")
                    view(s.chroma).help("ベクトルスコープ")
                }.frame(height:66)
            }
        }.task(id:"\(frame)-\(version)-\(mode.rawValue)-\(index)-\(contour != nil)") {
            if mode == .result && contour == nil { loading = false;error = "";return }
            do {
                loading = true;error = ""
                try await Task.sleep(for:.milliseconds(95))
                let canvas = project.settings.size,k = min(1,920/max(canvas.width,canvas.height))
                let size = CGSize(width:max(2,(canvas.width*k/2).rounded()*2),height:max(2,(canvas.height*k/2).rounded()*2))
                let target = sample(mode)
                let next = try await Exporter.still(target,frame:frame,size:size)
                try Task.checkCancellation()
                var old:CGImage?
                if mode == .split {
                    var p = project;p.update(clip.id) { $0.gradeGraph = nil }
                    old = try await Exporter.still(p,frame:frame,size:size)
                }
                try Task.checkCancellation()
                image = next;before = old;scopes = mode == .scope ? VideoScopes.analyze(next) : nil;loading = false
            } catch {
                if !Task.isCancelled { image = nil; self.error = error.localizedDescription;loading = false }
            }
        }
    }
}
