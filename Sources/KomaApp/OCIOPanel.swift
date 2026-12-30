import Foundation
import KomaCore
import KomaRender
import SwiftUI

struct OCIOPanel:View {
    @Binding var table:KomaCore.ColorTable?
    @Binding var encoded:Bool
    let job:ToolTask
    let video:Bool
    @State private var config:OpenColor.Config?
    @State private var input = "Apple Log"
    @State private var output = "ACEScct"
    @State private var display = "sRGB - Display"
    @State private var view = ""
    @State private var look = ""
    @State private var size = 33
    @State private var toSpace = false
    @State private var inverse = false
    var body:some View {
        ToolBlock("3D LUT") {
            if let table {
                Text(table.title).lineLimit(3)
                ToolHint("\(table.size)³　"+table.source)
                Button("変換表を保存…") { write(table) }.buttonStyle(QuietButton())
            }
            HStack {
                Button("LUT を開く…") { read() }.buttonStyle(QuietButton())
                Toggle("逆変換",isOn:$inverse)
            }
            ToolHint("CUBE、3DL、CLF、CTF、CSP、SPI1D、SPI3D など。外部設定は変換後に不要です。")
            if video { Toggle("動画の元の符号値で処理",isOn:$encoded) }
        }
        ToolBlock("OpenColorIO") {
            HStack {
                Button("ACES 2.0") { inspect(OpenColor.studio) }.buttonStyle(QuietButton(isOn:config?.identifier == OpenColor.studio))
                Button("ACES 1.3") { inspect(OpenColor.legacy) }.buttonStyle(QuietButton(isOn:config?.identifier == OpenColor.legacy))
                Button("設定…") { if let file = ToolFile.choose(["ocio","ocioz"]) { inspect(file.path) } }.buttonStyle(QuietButton())
            }
            if let c = config {
                ToolHint("OCIO \(c.version)・\(c.spaces.count) 色空間　\(c.identifier.hasPrefix("/") ? URL(fileURLWithPath:c.identifier).lastPathComponent : "")")
                spaces("入力",c.spaces,$input)
                Picker("出力",selection:$toSpace) {
                    Text("表示変換").tag(false)
                    Text("色空間の変換").tag(true)
                }.labelsHidden().pickerStyle(.segmented).disabled(c.displays.isEmpty)
                if toSpace { spaces("出力",c.spaces,$output) }
                else {
                    spaces("表示",c.displays,$display)
                        .onChange(of:display) { view = c.views[display]?.first ?? "" }
                    spaces("変換",c.views[display] ?? [],$view)
                }
                if !c.looks.isEmpty {
                    Picker("ルック",selection:$look) {
                        Text("なし").tag("")
                        ForEach(c.looks,id:\.self) { l in Text(l).tag(l) }
                    }
                }
                Picker("格子",selection:$size) {
                    ForEach([17,33,64],id:\.self) { n in Text("\(n)³").tag(n) }
                }.pickerStyle(.segmented)
                Button("変換表を作って適用") { bake(c) }.buttonStyle(MarkButton(wide:true))
            }
            ToolHint("選択した色変換を入力 0〜1 の 3D LUT に変換します。通常の画面用には sRGB の表示変換を選んでください。表示変換だけで納品ファイルの色タグは変わりません。")
        }
    }
    private func spaces(_ name:String,_ list:[String],_ value:Binding<String>) -> some View {
        Picker(name,selection:value) {
            ForEach(list,id:\.self) { x in Text(x).tag(x) }
        }.lineLimit(1).help(value.wrappedValue)
    }
    private func inspect(_ identifier:String) {
        job.run("色空間を確認しています") { _ in
            let result = try await OpenColor.inspect(identifier)
            try Task.checkCancellation()
            let choices = result.spaces,displays = result.displays
            if !choices.contains(input) { input = choices.first ?? "" }
            if !choices.contains(output) { output = choices.last ?? "" }
            display = displays.first ?? "";view = result.views[display]?.first ?? ""
            look = "";toSpace = displays.isEmpty;config = result
            return "入力色空間と出力を選んでください。"
        }
    }
    private func bake(_ c:OpenColor.Config) {
        job.run("色変換を作っています") { _ in
            let result = try await OpenColor.bake(c,from:input,display:display,view:view,outputSpace:toSpace ? output : nil,look:look,dimension:size)
            try Task.checkCancellation()
            table = result
            if video && ["Log","Film","S-Log","V-Log","Intermediate"].contains(where:input.contains) { encoded = true }
            return "変換表をノードに追加しました。"
        }
    }
    private func read() {
        guard let file = ToolFile.choose(["cube","3dl","clf","ctf","csp","spi1d","spi3d","lut","icc","look"]) else { return }
        let backwards = inverse, n = size
        job.run("LUT を読み込んでいます") { _ in
            let result:KomaCore.ColorTable
            if file.pathExtension.lowercased() == "cube" && !backwards,
               let t = try? await Task.detached(operation:{ try LookExchange.table(Data(contentsOf:file,options:.mappedIfSafe),name:file.lastPathComponent) }).value {
                result = t
            } else { result = try await OpenColor.file(file,inverse:backwards,dimension:n) }
            try Task.checkCancellation()
            table = result;return "「\(result.title)」を読み込みました。"
        }
    }
    private func write(_ t:KomaCore.ColorTable) {
        guard let url = ToolFile.destination("Koma-LUT","cube") else { return }
        job.run("LUT を保存しています") { _ in
            let data = try await Task.detached { try LookExchange.write(t) }.value
            try Task.checkCancellation()
            try ExchangeFiles.write(data,to:url,extension:"cube",replace:true)
            return "「\(url.lastPathComponent)」を保存しました。"
        }
    }
}
