import KomaCore
import SwiftUI

struct CurveControl:View {
    var label:String
    @Binding var curve:ScalarCurve
    var time:Double
    var range:ClosedRange<Double>
    var limits:ClosedRange<Double>
    var step:Double
    var go:((Double)->Void)?
    private var current:Int? { curve.index(at:time) }
    private var value:Binding<Double> {
        Binding(get:{ curve.sample(time) },set:{ value in
            let v = value.clamped(to:limits)
            if curve.keys.isEmpty { curve.value = v } else { curve.set(time,v) }
        })
    }
    var body:some View {
        HStack(spacing:5) {
            Button {
                if current == nil { curve.set(time,curve.sample(time).clamped(to:limits)) }
                else { curve.remove(time) }
            } label:{
                Image(systemName:current != nil ? "diamond.fill":"diamond")
                    .foregroundStyle(curve.keys.isEmpty ? Ink.dim:Ink.mark).font(.system(size:11))
                    .frame(width:16,height:22).contentShape(Rectangle())
            }.buttonStyle(.plain).help("キーを追加・削除。右クリックで補間と移動")
                .contextMenu {
                    if let i = current {
                        ForEach(Easing.allCases,id:\.self) { e in
                            Button((curve.keys.indices.contains(i) && curve.keys[i].ease == e ? "✓ ":"")+e.label) {
                                if curve.keys.indices.contains(i) { curve.keys[i].ease = e }
                            }
                        }
                        Divider()
                    }
                    if let go {
                        if let prev = curve.keys.last(where:{ $0.time < time-0.000001 }) {
                            Button("前のキーへ") { go(prev.time) }
                        }
                        if let next = curve.keys.first(where:{ $0.time > time+0.000001 }) {
                            Button("次のキーへ") { go(next.time) }
                        }
                    }
                    if !curve.keys.isEmpty { Button("今の値で固定") { curve = ScalarCurve(curve.sample(time).clamped(to:limits)) } }
                }
            Text(label).font(.system(size:12)).frame(minWidth:43,alignment:.leading).lineLimit(1)
            Slider(value:Binding(get:{ value.wrappedValue.clamped(to:range) },set:{ value.wrappedValue = $0 }),in:range,step:step)
                .controlSize(.small).disabled(range.lowerBound == range.upperBound)
            TextField("",value:Binding(get:{ value.wrappedValue },set:{ if $0.isFinite { value.wrappedValue = $0 } }),
                      format:.number.precision(.fractionLength(0...3)))
                .multilineTextAlignment(.trailing).monospacedDigit().frame(width:58).accessibilityLabel(label)
        }
    }
}
