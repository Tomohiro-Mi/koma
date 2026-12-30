import SwiftUI
import KomaCore

struct CompositeInspector:View {
    typealias N = CompositeNode
    @Binding var node:N
    let graph:CompositeGraph
    let layers:[LayerChoice]
    let time:Double
    var go:(Double)->Void
    var connect:(UUID?,UUID,N.Port)->Void
    var duplicate:()->Void
    var remove:()->Void
    var viewShape:()->Void
    var body:some View {
        SteadyScroll {
            VStack(alignment:.leading,spacing:9) {
                HStack(spacing:7) {
                    Toggle("",isOn:$node.enabled).labelsHidden().toggleStyle(.checkbox)
                    TextField(node.kind.rawValue,text:$node.name)
                    IconButton(symbol:"plus.square.on.square",name:"分岐用に複製",action:duplicate)
                    IconButton(symbol:"trash",name:"ノードを外す",action:remove)
                }
                TextField("グループ名・メモ",text:$node.group)
                ForEach(node.ports,id:\.self) { port in
                    Picker(title(port),selection:Binding<UUID?>(get:{ node[port] },set:{ connect($0,node.id,port) })) {
                        Text(port == .a ? "元画像":"なし").tag(Optional<UUID>.none)
                        ForEach(graph.nodes) { other in
                            if other.id != node.id { Text(graph.label(other.id)).tag(Optional(other.id)) }
                        }
                    }.lineLimit(1)
                }
                if node.mask != nil { mode("M",$node.maskMode) }
                config
                if !node.settings.isEmpty {
                    Divider()
                    ForEach(node.settings,id:\.self) { channel in
                        let curve = Binding<ScalarCurve>(get:{ node.curve(channel) },set:{ node.curves[channel.rawValue] = $0 })
                        CurveControl(label:channel.rawValue,curve:curve,time:time,range:channel.visible,limits:channel.limits,step:channel.step,go:go)
                    }
                }
                if node.kind == .input { ToolHint("選んだクリップの映像です。右端の丸を次のノードの A へドラッグしてつなぎます。") }
                if node.kind.usesB && node.b == nil && node.kind != .chroma { ToolHint("B へ、合成に使うもう一方の映像を接続します。",warning:true) }
                if node.kind == .warp { ToolHint("B の赤と緑を変位マップに使います。50% のグレーが変位なしです。") }
                if node.kind == .wrap { ToolHint("A に切り抜いた前景、B に背景の光を指定します。") }
                if !node.curves.isEmpty {
                    Button("数値とキーを初期化") { node.curves = [:] }.buttonStyle(QuietButton())
                }
            }.padding(.trailing,5)
        }
    }
    private func title(_ port:N.Port) -> String {
        switch port {
        case .a:node.kind == .merge ? "A 背景":"A 入力"
        case .b:node.kind == .merge ? "B 前景":"B 素材"
        case .mask:"M 範囲"
        }
    }
    private func mode(_ name:String,_ value:Binding<MatteMode>) -> some View {
        Picker(name,selection:value) {
            ForEach(MatteMode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
        }
    }
    @ViewBuilder private var config:some View {
        switch node.kind {
        case .layer:
            LayerPicker(label:"素材",value:$node.layer,choices:layers)
            Toggle("参照元を単独で映さない",isOn:$node.hideLayer).toggleStyle(.checkbox)
            if node.layer == nil { ToolHint("同じ時間にある別トラックのクリップを選びます。",warning:true) }
        case .merge:
            Picker("モード",selection:$node.mode) {
                ForEach(BlendMode.allCases,id:\.self) { Text($0.label).tag($0) }
            }
        case .matte:mode("B",$node.matteMode)
        case .math:
            Picker("演算",selection:$node.math) {
                ForEach(N.Operation.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
        case .channels:
            HStack {
                mapping(0,"R");mapping(1,"G")
            }
            HStack {
                mapping(2,"B");mapping(3,"α")
            }
        case .chroma:
            if let k = Binding($node.key) {
                Menu("抜く色・方式") {
                    ForEach(ScreenKeyer.Preset.allCases,id:\.self) { p in
                        Button(p.rawValue) {
                            node.key = ScreenKeyer(p)
                            for channel in [N.Parameter.level,.soft,.balance] { node.curves[channel.rawValue] = nil }
                        }
                    }
                }
                ColorRow(label:"抜く色",value:k.pull.color)
                Toggle("マットを反転",isOn:k.invert).toggleStyle(.checkbox)
                ToolHint("B をつなぐとその映像を背景の見本に使います。バランスは色かぶりを除く強さです。")
            }
        case .mask:mask
        case .tint,.noise,.gradient:
            ColorRow(label:"始点",value:$node.primary)
            ColorRow(label:"終点",value:$node.secondary)
        case .outline,.shadow,.grow:ColorRow(label:"縁・影",value:$node.primary)
        case .fill,.solid:
            ColorRow(label:"基本色",value:Binding(get:{node.primary},set:{ c in
                node.primary = c
                for p in [N.Parameter.red,.green,.blue,.alpha] where node.curves[p.rawValue]?.keys.isEmpty == true { node.curves[p.rawValue] = nil }
            }))
        default:EmptyView()
        }
    }
    private func mapping(_ i:Int,_ label:String) -> some View {
        Picker(label,selection:Binding(get:{ node.mapping.indices.contains(i) ? node.mapping[i]:.zero },
                                      set:{ value in if node.mapping.indices.contains(i) { node.mapping[i] = value } })) {
            ForEach(N.Channel.allCases,id:\.self) { Text($0.rawValue).tag($0) }
        }
    }
    @ViewBuilder private var mask:some View {
        if let v = Binding($node.contour) {
            Picker("輪郭",selection:Binding(get:{v.wrappedValue.base.shape},set:{ style in
                var new = v.wrappedValue
                new.base.shape = style
                for i in new.keys.indices { new.keys[i].contour.shape = style }
                v.wrappedValue = new
            })) {
                ForEach(Contour.Shape.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            HStack {
                Button("画面で編集") { viewShape() }.buttonStyle(QuietButton())
                let keyed = v.wrappedValue.keys.contains { abs($0.seconds-time)<0.000001 }
                Button(keyed ? "輪郭キーを削除":"輪郭キーを追加") {
                    var new = v.wrappedValue
                    let c = new.value(at:time)
                    if keyed {
                        new.keys.removeAll { abs($0.seconds-time)<0.000001 }
                        if new.keys.isEmpty { new.base = c }
                    } else { new.record(c,at:time) }
                    v.wrappedValue = new
                }.buttonStyle(QuietButton())
            }
        }
    }
}
