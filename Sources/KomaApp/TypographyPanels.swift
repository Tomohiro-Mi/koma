import SwiftUI
import KomaCore
import KomaRender

private struct LetterRange:View {
    @Binding var start:Int
    @Binding var end:Int
    var body:some View {
        HStack {
            Text("範囲")
            TextField("",value:$start,format:.number).accessibilityLabel("開始番号")
            Text("–")
            TextField("",value:$end,format:.number).accessibilityLabel("終了番号")
            Button("全部") { start = 1;end = 0 }.buttonStyle(QuietButton())
        }
        ToolHint("先頭は 1。終了を 0 にすると末尾までです。")
    }
}

struct TypeSpanPanel:View {
    @Binding var element:TitleElement
    @Binding var selection:UUID?
    private var active:TypeSpan? { element.typeSpans.first(where:{ $0.id == selection }) ?? element.typeSpans.first }
    private func span(_ current:TypeSpan) -> Binding<TypeSpan> {
        Binding(get:{element.typeSpans.first(where:{ $0.id == current.id }) ?? current},set:{ value in
            guard let i = element.typeSpans.firstIndex(where:{ $0.id == current.id }) else { return }
            element.typeSpans[i] = value
        })
    }
    var body:some View {
        ToolBlock("部分書式") {
            HStack {
                if let active {
                    Picker("範囲",selection:Binding(get:{active.id},set:{selection = $0})) {
                        ForEach(Array(element.typeSpans.enumerated()),id:\.element.id) { i,s in
                            Text("\(i+1)　\(s.first)〜\(s.last == 0 ? "末尾":String(s.last))").tag(s.id)
                        }
                    }.labelsHidden()
                } else { Text("指定した文字に別の書体を使う").foregroundStyle(Ink.dim) }
                Spacer(minLength:0)
                Button("追加") {
                    var s = TypeSpan(element.font);s.last = 1;s.color = RGBA(hex:"#FFBF52")
                    element.typeSpans.append(s);selection = s.id
                }.buttonStyle(QuietButton()).disabled(element.typeSpans.count >= 256)
            }
            if let active {
                let b = span(active)
                LetterRange(start:b.first,end:b.last)
                let chars = element.text.filter { !$0.isNewline }
                let head = min(chars.count,max(1,active.first)-1)
                let tail = active.last == 0 ? chars.count : min(chars.count,max(head,active.last))
                Text("「\(String(chars.dropFirst(head).prefix(tail-head)))」").lineLimit(2).foregroundStyle(Ink.mark)
                FontMenu(value:b.font)
                StudioSlider("倍率",b.size,0.2...4)
                StudioSlider("上げ幅",b.baseline,-2...2)
                Toggle("色を指定",isOn:Binding(get:{ active.color != nil },set:{ b.wrappedValue.color = $0 ? element.color:nil }))
                if active.color != nil { ColorRow(label:"文字色",value:Binding(get:{active.color ?? element.color},set:{ b.wrappedValue.color = $0 })) }
                Button("この書式を外す") { element.typeSpans.removeAll { $0.id == active.id };selection = nil }.buttonStyle(QuietButton())
            }
            ToolHint("空白を含み、改行を除いて数えます。指定が重なった部分には、後から追加した書式を適用します。")
        }
    }
}

struct GlyphTimingPanel:View {
    @Binding var animation:GlyphAnimation
    let seconds:Double
    let frames:Int
    let fps:FrameRate
    private var now:Binding<GlyphAnimation.Key> {
        Binding(get:{ animation.key(at:seconds) },set:{ animation.setKey($0,at:seconds) })
    }
    private var has:Bool { animation.keys.contains { abs($0.seconds-seconds) < 1e-5 } }
    @ViewBuilder var body:some View {
        ToolBlock("対象と範囲") {
            Picker("単位",selection:$animation.unit) {
                ForEach(GlyphAnimation.Unit.allCases,id:\.self) { v in Text(v.rawValue).tag(v) }
            }
            LetterRange(start:$animation.first,end:$animation.last)
            Picker("分布",selection:$animation.shape) {
                ForEach(GlyphAnimation.Shape.allCases,id:\.self) { v in Text(v.rawValue).tag(v) }
            }
            Toggle("まとまりの中心を軸にする",isOn:$animation.groupPivot)
        }
        ToolBlock("時間と順序") {
            Picker("動作",selection:$animation.mode) {
                ForEach(GlyphAnimation.Mode.allCases,id:\.self) { v in Text(v.rawValue).tag(v) }
            }
            if animation.mode != .fixed && animation.mode != .beat {
                Picker("順序",selection:$animation.order) {
                    ForEach(GlyphAnimation.Order.allCases,id:\.self) { v in Text(v.rawValue).tag(v) }
                }
                StudioSlider("ずれ 秒",$animation.stagger,0...2,step:0.005)
            }
            if animation.order == .random || animation.mode == .noise {
                Stepper("乱数の種　\(animation.seed)",value:$animation.seed,in:0...1000000)
            }
            if animation.mode != .fixed {
                StudioSlider("開始秒",$animation.start,-2...max(1,seconds,Double(frames)/Double(fps)))
            }
            if [.enter,.exit,.pass].contains(animation.mode) {
                StudioSlider("長さ 秒",$animation.duration,0.01...30)
            }
            if [.wave,.noise].contains(animation.mode) {
                StudioSlider("毎秒",$animation.frequency,0.01...20)
            }
            if animation.mode == .formula {
                TextField("式",text:$animation.formula,axis:.vertical).font(.body.monospaced()).lineLimit(2...5)
                ToolHint("index と count は単位内の番号と総数です。line・word・time・fps・beat・phase・progress も使えます。番号は 1 から始まります。")
                if let reason = error { ToolHint(reason,warning:true) }
            }
            if animation.mode == .beat { ToolHint("拍を解析した音楽が重なる位置で動きます。") }
            Picker("補間",selection:$animation.interpolation) {
                ForEach(Easing.allCases,id:\.self) { v in Text(v.label).tag(v) }
            }
        }
        ToolBlock("適用量と移動") {
            StudioSlider("強さ",now.amount,-2...2,percent:true)
            StudioSlider("範囲移動",now.offset,-100...100,step:0.1)
            HStack {
                Button(has ? "◆ キーを外す":"◇ キーを記録") {
                    if has { animation.removeKey(at:seconds) }
                    else { animation.setKey(animation.key(at:seconds),at:seconds,record:true) }
                }.buttonStyle(QuietButton(isOn:has))
                Spacer()
                Text("\(animation.keys.count) 点").foregroundStyle(Ink.dim)
            }
            ToolHint("キーを記録すると、コマごとに強さと選択範囲の位置を調整できます。")
        }
    }
    private var error:String? { do { _ = try MotionExpression(animation.formula);return nil } catch { return error.localizedDescription } }
}

struct GlyphStylePanel:View {
    @Binding var animation:GlyphAnimation
    let font:String
    @State private var axes:[FontAxis] = []
    @ViewBuilder var body:some View {
        ToolBlock("変形") {
            StudioSlider("横位置",$animation.dx,-10...10)
            StudioSlider("縦位置",$animation.dy,-10...10)
            StudioSlider("奥行き",$animation.dz,-24...10)
            StudioSlider("回転 X",$animation.pitch,-360...360,step:1)
            StudioSlider("回転 Y",$animation.yaw,-360...360,step:1)
            StudioSlider("回転 Z",$animation.roll,-360...360,step:1)
            StudioSlider("横倍率",$animation.scaleX,-2...5)
            StudioSlider("縦倍率",$animation.scaleY,-2...5)
            StudioSlider("傾斜",$animation.skew,-80...80,step:1)
            StudioSlider("字間",$animation.tracking,-1...2)
            StudioSlider("軸 X",$animation.pivotX,-3...3)
            StudioSlider("軸 Y",$animation.pivotY,-3...3)
            ToolHint("位置と軸は 1 文字の大きさが単位です。奥行きを増やすと手前に寄ります。")
        }
        ToolBlock("色・縁") {
            StudioSlider("不透明度",$animation.opacity,0...1,percent:true)
            Toggle("文字色を変える",isOn:Binding(get:{animation.color != nil},set:{ animation.color = $0 ? RGBA(hex:"#FFBC47") : nil }))
            if animation.color != nil {
                ColorRow(label:"文字色",value:Binding(get:{ animation.color ?? .white },set:{ animation.color = $0 }))
            }
            Toggle("縁を付ける",isOn:Binding(get:{animation.stroke != nil},set:{animation.stroke = $0 ? TextStroke(.white,0.04) : nil}))
            if animation.stroke != nil {
                ColorRow(label:"縁の色",value:Binding(get:{ animation.stroke?.color ?? .white },set:{animation.stroke?.color = $0}))
                StudioSlider("太さ",Binding(get:{ animation.stroke?.width ?? 0 },set:{animation.stroke?.width = $0}),0...0.5,step:0.005)
            }
        }
        ToolBlock("可変フォント") {
            if !axes.isEmpty {
                Picker("軸",selection:Binding<UInt32?>(get:{ animation.axis?.id },set:{ id in
                    let a = axes.first(where:{ $0.id == id })
                    animation.axis = a
                    if let a { animation.axisValue = a.base == a.upper ? a.lower:a.upper }
                })) {
                    Text("変更なし").tag(nil as UInt32?)
                    ForEach(axes) { a in Text(a.name).tag(a.id as UInt32?) }
                }
                if let a = animation.axis,a.valid {
                    StudioSlider("目標",$animation.axisValue,a.lower...a.upper,step:(a.upper-a.lower)/500)
                    Toggle("元の文字送りを保つ",isOn:$animation.fixedMetrics)
                    ToolHint("書体の値 \(a.base.formatted()) から目標まで変化します。横書きでは書体が指定した幅に合わせて文字を送り直せます。")
                }
            } else { ToolHint("この書体には可変軸がありません。対応する書体を左の欄で選んでください。") }
            if let axis = animation.axis,!axes.contains(where:{ $0.id == axis.id }) {
                Button("以前の書体の指定を外す") { animation.axis = nil }.buttonStyle(QuietButton())
            }
        }.onChange(of:font,initial:true) { axes = VariableType.axes(font) }
    }
}
