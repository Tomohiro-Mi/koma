import SwiftUI
import KomaCore
import KomaRender

struct OffloadTool: View {
    @Environment(Editor.self) private var editor
    @State private var job = ToolTask()
    @State private var source: URL?
    @State private var first: URL?
    @State private var second: URL?
    @State private var title = ""
    @State private var folders: [URL] = []
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            ToolBlock("カードの複製") {
                location("コピー元",$source)
                location("保存先 1",$first)
                location("保存先 2",$second,optional:true)
                HStack { Text("カード名").frame(width:72,alignment:.leading); TextField("例　撮影 03・カメラ A",text:$title) }
                ToolHint("隠しファイル・空のフォルダーを除いたファイルを Originals に複製します。各保存先を読み直して元の SHA-256 と照合し、照合表を残します。保存先には別の物理ドライブを推奨します。")
                HStack {
                    Button("複製と照合") { start() }.buttonStyle(MarkButton()).disabled(source == nil || first == nil || title.isEmpty)
                    Spacer()
                    Button("保存済みの照合表で再検査…") { check() }.buttonStyle(QuietButton())
                }
            }.disabled(job.working)
            ToolStatus(job)
            ForEach(folders,id:\.path) { folder in
                HStack {
                    Image(systemName:"checkmark.circle.fill").foregroundStyle(Ink.mark)
                    Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
                    Spacer()
                    Button("Finder") { NSWorkspace.shared.open(folder) }.buttonStyle(QuietButton())
                    if FileManager.default.fileExists(atPath:folder.appendingPathComponent("Originals").path) {
                        Button("素材に登録") { editor.importMedia([folder.appendingPathComponent("Originals")]) }.buttonStyle(QuietButton())
                    }
                }
            }
        }
    }
    private func location(_ label: String, _ value: Binding<URL?>, optional: Bool = false) -> some View {
        HStack {
            Text(label).frame(width:72,alignment:.leading)
            Text(value.wrappedValue?.path ?? (optional ? "任意" : "未選択")).foregroundStyle(Ink.dim).lineLimit(1).truncationMode(.middle)
            Spacer()
            if optional, value.wrappedValue != nil { Button("外す") { value.wrappedValue = nil }.buttonStyle(.plain) }
            Button("選択…") {
                if let u = ToolFile.folder(label,create:label != "コピー元") {
                    value.wrappedValue = u
                    if label == "コピー元" && title.isEmpty { title = u.lastPathComponent }
                }
            }.buttonStyle(QuietButton())
        }
    }
    private func start() {
        guard let source, let first else { return }
        let list = [first] + [second].compactMap { $0 }
        folders = []
        job.run("コピーと照合を実行中") { progress in
            let result = try await CardOffload.copy(source,into:list,named:title,progress:progress)
            folders = result.folders
            let size = ByteCountFormatter.string(fromByteCount:result.receipt.byteCount,countStyle:.file)
            return "\(result.receipt.files.count) 件（\(size)）を \(list.count) か所で照合済み。" + (result.sameVolume ? "両方とも同じボリュームです。ドライブ故障に備えて別の場所にも保存してください。" : "")
        }
    }
    private func check() {
        guard let root = ToolFile.folder("Koma-checksums.json のあるフォルダーを選びます。") else { return }
        folders = []
        job.run("ファイルを再検査中") { progress in
            let receipt = try await CopyReceipt.verify(in:root,progress:progress)
            try Task.checkCancellation(); folders = [root]
            return "照合表の \(receipt.files.count) 件すべてが一致しました。"
        }
    }
}
