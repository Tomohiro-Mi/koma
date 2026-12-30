import KomaCore
import KomaRender
import SwiftUI
import UniformTypeIdentifiers

extension Editor {
    func importModelAsset(into clip: UUID? = nil) {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = ModelImport.extensions.map { UTType(filenameExtension:$0) ?? .data }
        picker.prompt = "形状を読み込む"
        picker.message = "GLB、glTF、USDZ、OBJ、STL、PLY の形状を読み込みます。材質と動きを後から調整できます。"
        guard let url = picker.ask() else { return }
        let projectID = project.id, at = playhead
        busy = ("3D モデルを読み込んでいます", nil)
        Task {
            defer { busy = nil }
            do {
                let result = try await Task.detached(priority:.userInitiated) { try ModelImport.read(url) }.value
                guard project.id == projectID, isOpen else { return }
                guard let first = result.models.first else { throw StudioError("形状がありません。") }
                if let clip {
                    edit("3D シーンにモデルを追加") { $0.update(clip) { $0.scene?.models.append(contentsOf:result.models) } }
                } else {
                    var scene = Scene3D(first); scene.models = result.models
                    addScene(scene,at:at)
                }
                toast = "\(result.models.count) 物体・三角形 \(result.triangles) 枚を読み込みました。" + result.notes.joined()
            } catch { toast = error.localizedDescription }
        }
    }
}

struct StudioShelf: View {
    @Environment(Editor.self) private var editor
    @State private var group = "モーション"
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Chips(options: ["モーション", "3D"].map { ($0, $0) }, selected: group) { group = $0 }
                .padding(.top, 12).padding(.horizontal, 12)
            SteadyScroll {
                VStack(alignment: .leading, spacing: 12) {
                    if group == "3D" {
                        Button { editor.importModelAsset() } label: { Label("3D モデルを読み込む…", systemImage: "cube") }.buttonStyle(QuietButton(wide: true))
                        Button { editor.tools(.stage) } label:{ Label("3D スタジオ・立体文字",systemImage:"camera.aperture") }.buttonStyle(QuietButton(wide:true))
                        Text("1 つのシーンに複数の物体を置くときは、右側の「物体を追加」を使います。").font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(Model3D.Kind.allCases.filter { $0 != .obj }, id: \.self) { k in
                                PartTile(part: .model(k), label: k.label) { StudioTile(kind: .model(k)) }
                            }
                        }
                    } else {
                        shapes("情報を伝える", [.badge, .ring, .bars, .line])
                        shapes("動きと線", [.orbit, .burst, .arrow, .path])
                        shapes("基本の図形", [.rectangle, .ellipse, .polygon, .star])
                    }
                }.padding(.horizontal, 12).padding(.bottom, 16)
            }
        }.onAppear { if editor.single?.scene != nil { group = "3D" } }
    }

    @ViewBuilder private func shapes(_ title: String, _ kinds: [GraphicSpec.Kind]) -> some View {
        Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.dim)
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(kinds, id: \.self) { k in
                PartTile(part: .graphic(k), label: k.label) { StudioTile(kind: .graphic(k)) }
            }
        }
    }
}

private struct StudioTile: View {
    let kind: Part
    var body: some View {
        let size = CGSize(width: 272, height: 170)
        let plan = Self.preview(kind)
        LiveTile(key: "design/" + kind.token, size: size, still: 1.42, length: 3, fps: 15) { t in
            PreviewRenderer.project(plan, frame: t*30, size: size)
        }
    }
    static func preview(_ part: Part) -> RenderPlan {
        var p = Project(name: "Preview")
        p.settings.background = .init(.linear, RGBA(hex: "#202C40"), RGBA(hex: "#11121D"), angle: 120)
        var clip: Clip
        switch part {
        case .graphic(let k):
            clip = GraphicSpec(k).clip(start: 0, duration: 90, fps: 30)
            clip.transform.scale = k == .badge ? 1.75 : 1.22
            clip.transform.y = 0
        case .model(let k):
            clip = Scene3D(Model3D(k)).clip(start: 0, duration: 90)
            clip.transform.scale = 1.25
        default: return RenderPlan(p)
        }
        p.tracks[0].clips = [clip]
        return RenderPlan(p)
    }
}

struct GraphicInspector: View {
    let g: GraphicSpec
    @Environment(Editor.self) private var editor
    @State private var data = ""
    @State private var error: String?
    private func bind<T>(_ path: WritableKeyPath<GraphicSpec,T>) -> Binding<T> {
        Binding(get: { g[keyPath: path] }, set: { v in editor.change("図形を調整") { $0.graphic?[keyPath: path] = v } })
    }
    var body: some View {
        Group2(g.kind.label) {
            VStack(alignment: .leading, spacing: 6) {
                if g.kind.hasText {
                    field(g.kind == .ring ? "数値の単位" : "名前", bind(\.primary))
                    field("添える言葉", bind(\.secondary))
                }
                if g.kind.hasData { chart }
                if g.art != nil {
                    Button("曲線とベクター図形を開く") { editor.tools(.vectors) }.buttonStyle(QuietButton())
                } else if g.kind == .path { ShapePathEditor(points: bind(\.points), closed: bind(\.isClosed)) }
                ValueRow(label: "描画の進み", value: editor.bind(.draw), range: 0...1, initial: 1, key: editor.keyState(.draw))
                if g.art == nil {
                ValueRow(label: "幅", value: bind(\.width), range: 0.02...1.8, initial: GraphicSpec(g.kind).width)
                ValueRow(label: "高さ", value: bind(\.height), range: 0.02...1.8, initial: GraphicSpec(g.kind).height)
                if [.star,.polygon,.orbit,.burst].contains(g.kind) {
                    Stepper("数　\(g.sides)", value: bind(\.sides), in: 3...64)
                }
                if [.badge,.rectangle,.bars].contains(g.kind) { ValueRow(label: "角の丸み", value: bind(\.radius), range: 0...0.25) }
                if ![.arrow, .path, .burst, .orbit].contains(g.kind) || g.isClosed { ColorRow(label: "塗り", value: bind(\.fill)) }
                if [.burst,.orbit].contains(g.kind) { ColorRow(label: "始点", value: bind(\.fill)) }
                if [.ring,.badge,.bars,.line,.orbit,.burst].contains(g.kind) || g.gradient && g.kind != .arrow && (g.kind != .path || g.isClosed) {
                    ColorRow(label: "差し色", value: bind(\.accent))
                }
                if ![.orbit,.bars,.burst].contains(g.kind) { ColorRow(label: g.kind.hasText ? "文字" : "線", value: bind(\.stroke)) }
                if ![.orbit,.badge,.bars].contains(g.kind) { ValueRow(label: "線の太さ", value: bind(\.strokeWidth), range: 0...0.1) }
                if [.ring,.rectangle,.ellipse,.polygon,.star,.bars].contains(g.kind) || g.isClosed {
                    Toggle("グラデーション", isOn: bind(\.gradient))
                }
                }
                ValueRow(label: "毎秒の回転", value: bind(\.spin), range: -360...360, style: .degrees)
                ValueRow(label: "拍で弾む", value: bind(\.bpmResponse), range: 0...1)
                if g.bpmResponse > 0 { BeatHint() }
            }.font(.system(size: 12)).toggleStyle(.checkbox).controlSize(.small)
        }
    }
    private func field(_ text: String, _ value: Binding<String>) -> some View {
        TextField(text, text: value).textFieldStyle(.plain).padding(7).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 4))
    }
    private var chart: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("数値をカンマか空白で区切る").foregroundStyle(Ink.dim)
            HStack {
                field("例 12, 30, 25", $data).onSubmit { applyValues() }
                Button("反映") { applyValues() }.buttonStyle(QuietButton())
            }
            if let error { Text(error).foregroundStyle(Ink.warn) }
        }.onAppear { resetData() }.onChange(of: g.values) { resetData() }
    }
    private func resetData() { data = g.values.map { String(format: "%g", $0) }.joined(separator: ", "); error = nil }
    private func applyValues() {
        let parts = data.split { $0.isWhitespace || ",、，".contains($0) }
        let values = parts.compactMap { Double($0) }
        guard (2...64).contains(values.count), values.count == parts.count, values.allSatisfy({ $0.isFinite && abs($0) <= 1e9 }) else {
            error = "数値を 2〜64 個入力してください。"; return
        }
        bind(\.values).wrappedValue = values; error = nil
    }
}

struct BeatHint: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        let p = editor.project
        if p.beatFrames.count < 2 && !p.audioTracks.contains(where: { $0.clips.contains { $0.audio.role == .music && p.mediaItem(for: $0)?.beatMap != nil } }) {
            Text("「音」から曲を置くか、拍のマーカーを入れると動きます。").font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ShapePathEditor: View {
    @Binding var points: [GraphicSpec.Point]
    @Binding var closed: Bool
    @State private var dragging: Int?
    @State private var chosen: Int?
    private func point(_ p: GraphicSpec.Point, _ s: CGSize) -> CGPoint { .init(x: 8+p.x*(s.width-16), y: 8+p.y*(s.height-16)) }
    private func normalized(_ p: CGPoint, _ s: CGSize) -> GraphicSpec.Point {
        .init(((p.x-8)/max(1,s.width-16)).clamped(to: 0...1), ((p.y-8)/max(1,s.height-16)).clamped(to: 0...1))
    }
    var body: some View {
        GeometryReader { g in
            Canvas { ctx, size in
                var line = Path()
                line.addLines(points.map { point($0,size) })
                if closed { line.closeSubpath(); ctx.fill(line, with: .color(Ink.mark.opacity(0.1))) }
                ctx.stroke(line, with: .color(Ink.dim), lineWidth: 1.5)
                for (i,p) in points.enumerated() {
                    let q = point(p,size)
                    ctx.fill(Path(ellipseIn: CGRect(x:q.x-4,y:q.y-4,width:8,height:8)), with: .color(i == chosen ? Ink.mark : Ink.text))
                }
            }.background(Ink.canvas, in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if dragging == nil {
                    if let i = points.indices.first(where: { i in
                        let a = point(points[i],g.size)
                        return hypot(a.x-v.startLocation.x,a.y-v.startLocation.y) < 12
                    }) { dragging = i }
                    else if points.count < 128 {
                        let i = points.count
                        points.append(normalized(v.location,g.size)); dragging = i
                    }
                    chosen = dragging
                }
                if let i = dragging, points.indices.contains(i) { points[i] = normalized(v.location,g.size) }
            }.onEnded { _ in dragging = nil })
        }.frame(height: 132).accessibilityLabel("線の頂点を移動。空いている位置をクリックすると末尾に追加")
        HStack { Toggle("閉じる", isOn: $closed); Spacer()
            Button("選んだ点を削除") { if let i = chosen, points.indices.contains(i) { points.remove(at: i); chosen = nil } }.buttonStyle(QuietButton()).disabled(points.count <= 2 || chosen == nil)
        }
        Text("クリックで末尾に点を追加、ドラッグで移動").font(.system(size: 11)).foregroundStyle(Ink.dim)
    }
}

struct SceneInspector: View {
    let clip: Clip
    let scene: Scene3D
    @Environment(Editor.self) private var editor
    @State private var selected: UUID?
    private var active: Model3D? { scene.models.first { $0.id == selected } ?? scene.models.first }

    private func bind<T>(_ path: WritableKeyPath<Scene3D,T>) -> Binding<T> {
        Binding(get: { scene[keyPath: path] }, set: { v in editor.change("シーンを調整") { $0.scene?[keyPath: path] = v } })
    }
    private func prop<T>(_ o: Model3D, _ path: WritableKeyPath<Model3D,T>) -> Binding<T> {
        Binding(get: { o[keyPath: path] }, set: { v in
            editor.change("物体を調整") { c in
                guard let i = c.scene?.models.firstIndex(where: { $0.id == o.id }) else { return }
                c.scene?.models[i][keyPath: path] = v
            }
        })
    }
    var body: some View {
        Group2("3D シーン") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Menu("物体を追加") {
                        ForEach(Model3D.Kind.allCases.filter { $0 != .obj }, id: \.self) { k in
                            Button(k.label) {
                                var obj = Model3D(k); obj.x = scene.models.count % 2 == 1 ? 0.82 : -0.82
                                obj.scale = 0.58; obj.z = 0.36
                                editor.change("物体の追加", merging: false) { $0.scene?.models.append(obj) }
                                selected = obj.id
                            }
                        }
                        Divider()
                        Button("3D モデルを読み込む…") { selected = nil; editor.importModelAsset(into: clip.id) }
                    }.menuStyle(.borderlessButton).fixedSize()
                    Spacer()
                    if let m = active {
                        IconButton(symbol: "trash", name: "この物体を削除", size: 12, isEnabled: scene.models.count > 1) {
                            editor.change("物体の削除", merging: false) { $0.scene?.models.removeAll { $0.id == m.id } }; selected = nil
                        }
                    }
                }
                Button("3D スタジオ・材質と動き…") { editor.tools(.stage) }.buttonStyle(QuietButton(wide:true))
                if let m = active {
                    Picker("物体", selection: Binding(get: { m.id }, set: { selected = $0 })) {
                        ForEach(Array(scene.models.enumerated()), id: \.element.id) { i, o in Text("\(i+1)　\(o.label)").tag(o.id) }
                    }.labelsHidden().frame(maxWidth: .infinity)
                    if let mesh = m.mesh { Text("三角形 \(mesh.triangleCount) 枚　形状を保存済み").font(.system(size: 11)).foregroundStyle(Ink.dim) }
                    object(m)
                }
            }.font(.system(size: 12)).controlSize(.small)
        }
        .onChange(of: scene.models.map(\.id)) { old, new in
            if new.count > old.count, let id = new.last, !old.contains(id) { selected = id }
        }
        Group2("カメラ") {
            VStack(alignment: .leading, spacing: 5) {
                ValueRow(label: "方位", value: editor.bind(.orbit), range: -720...720, initial: 28, style: .degrees, key: editor.keyState(.orbit))
                ValueRow(label: "仰角", value: editor.bind(.tilt), range: -89...89, initial: 18, style: .degrees, key: editor.keyState(.tilt))
                ValueRow(label: "距離", value: editor.bind(.distance), range: 1.2...16, initial: 4.6, style: .number, key: editor.keyState(.distance))
                ValueRow(label: "画角", value: bind(\.fieldOfView), range: 15...100, initial: 42, style: .degrees)
                HStack {
                    Button("固定") { camera(0) }.buttonStyle(QuietButton())
                    Button("半周") { camera(180) }.buttonStyle(QuietButton())
                    Button("1 回転") { camera(360) }.buttonStyle(QuietButton())
                }
                ValueRow(label: "拍で寄る", value: bind(\.bpmResponse), range: 0...1)
                if scene.bpmResponse > 0 { BeatHint() }
            }
        }
        Group2("照明", open: false) {
            VStack(spacing: 5) {
                ColorRow(label: "光の色", value: bind(\.lightColor))
                ValueRow(label: "向き", value: editor.bind(.lightAngle), range: -360...360, initial: -42, style: .degrees, key: editor.keyState(.lightAngle))
                ValueRow(label: "高さ", value: bind(\.lightHeight), range: -90...90, initial: 50, style: .degrees)
                ValueRow(label: "強さ", value: bind(\.intensity), range: 0...4, initial: 1.2)
                ValueRow(label: "環境光", value: bind(\.ambient), range: 0...2, initial: 0.36)
                ValueRow(label: "輪郭光", value: bind(\.rim), range: 0...2, initial: 0.8)
            }
        }
    }
    private func camera(_ degrees: Double) {
        let a = clip.value(.orbit, atLocal: Double(editor.playhead - clip.start)).truncatingRemainder(dividingBy: 360)
        editor.change("カメラの周回", merging: false) {
            $0.keyframes[AnimProperty.orbit.rawValue] = nil; $0.scene?.yaw = a
            if degrees != 0 && $0.duration > 1 {
                $0.setKeyframe(.orbit, at: 0, value: a)
                $0.setKeyframe(.orbit, at: $0.duration-1, value: a+degrees, easing: .linear)
            }
        }
    }
    @ViewBuilder private func object(_ m: Model3D) -> some View {
        ColorRow(label: "材質の色", value: prop(m, \.tint))
        ValueRow(label: "金属感", value: prop(m, \.metal), range: 0...1, initial: 0.32)
        ValueRow(label: "粗さ", value: prop(m, \.roughness), range: 0.03...1, initial: 0.28)
        ValueRow(label: "大きさ", value: prop(m, \.scale), range: 0.02...4, initial: 1, style: .times)
        ValueRow(label: "左右 X", value: prop(m, \.x), range: -3...3, style: .number)
        ValueRow(label: "上下 Y", value: prop(m, \.y), range: -3...3, style: .number)
        ValueRow(label: "奥行き Z", value: prop(m, \.z), range: -3...3, style: .number)
        ValueRow(label: "回転 X", value: prop(m, \.pitch), range: -180...180, style: .degrees)
        ValueRow(label: "回転 Y", value: prop(m, \.yaw), range: -180...180, style: .degrees)
        ValueRow(label: "回転 Z", value: prop(m, \.roll), range: -180...180, style: .degrees)
        ValueRow(label: "毎秒の回転", value: prop(m, \.spin), range: -360...360, style: .degrees)
    }
}
