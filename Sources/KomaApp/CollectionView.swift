import AppKit
import KomaCore
import KomaRender
import SwiftUI

struct CollectionView: View {
    let project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var includeUnused = false
    @State private var plan: ProjectCollection?
    @State private var progress = 0.0
    @State private var fileName = ""
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var finished: URL?
    @State private var scan = 0

    private func size(_ bytes: Int64) -> String {
        bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("素材ごとコピー", systemImage: "folder.badge.plus").font(.system(size: 18, weight: .bold))
            if let finished {
                Text("作品と素材を保存しました。フォルダーごと移動して、中の .koma を開いてください。")
                    .fixedSize(horizontal: false, vertical: true)
                Text(finished.path).textSelection(.enabled).foregroundStyle(Ink.dim)
                HStack {
                    Spacer()
                    Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([finished]) }.buttonStyle(QuietButton())
                    Button("閉じる") { dismiss() }.buttonStyle(MarkButton()).keyboardShortcut(.defaultAction)
                }
            } else {
                Text("編集用の .koma と、使用中の写真・動画・音声・LUT を新しいフォルダーにまとめます。素材は使用部分を含む元ファイル全体です。元の作品と自動保存先は変わりません。")
                    .lineSpacing(3).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                Toggle("素材棚にある未使用のファイルも含める", isOn: $includeUnused)
                    .toggleStyle(.checkbox).disabled(task != nil)
                if let plan {
                    HStack {
                        Text("外部ファイル　\(plan.files.count) 件").fontWeight(.semibold)
                        Spacer()
                        Text(size(plan.bytes)).monospacedDigit().foregroundStyle(Ink.mark)
                    }
                    if !plan.files.isEmpty {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(plan.files) { item in
                                    HStack {
                                        Text(item.source.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                            .help(item.source.path)
                                        Spacer()
                                        Text(size(item.bytes)).monospacedDigit().foregroundStyle(Ink.dim)
                                    }
                                }
                            }.padding(10)
                        }.frame(height: min(150, CGFloat(plan.files.count)*23+18))
                            .background(Ink.canvas, in: RoundedRectangle(cornerRadius: 6))
                    } else {
                        Text("外部ファイルがないので、編集データだけを複製します。").foregroundStyle(Ink.dim)
                    }
                } else if error == nil {
                    HStack { ProgressView().controlSize(.small); Text("素材を確認しています…") }
                }
                if task != nil {
                    Text(fileName).lineLimit(1).truncationMode(.middle)
                    ProgressView(value: progress)
                }
                if let error { Text(error).foregroundStyle(Ink.warn).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                HStack {
                    if error != nil { Button("再確認") { scan += 1 }.buttonStyle(QuietButton()) }
                    Spacer()
                    if let task {
                        Button("中止") { task.cancel() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                    } else {
                        Button("やめる") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                        Button("保存先を選ぶ…") { if let plan { save(plan) } }.buttonStyle(MarkButton())
                            .keyboardShortcut(.defaultAction).disabled(plan == nil)
                    }
                }
            }
        }.padding(22).frame(width: 494).font(.system(size: 13)).background(Ink.panel).foregroundStyle(Ink.text)
            .interactiveDismissDisabled(task != nil)
            .onDisappear { task?.cancel() }
            .task(id: "\(scan)-\(includeUnused)") {
                error = nil; plan = nil
                do {
                    let result = try await ProjectCollection.prepare(project, includeUnused: includeUnused)
                    if !Task.isCancelled { plan = result }
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
    }
    private func save(_ plan: ProjectCollection) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.prompt = "ここにコピー"
        guard let folder = panel.ask() else { return }
        progress = 0; fileName = "コピーを準備しています…"; error = nil
        task = Task {
            defer { task = nil }
            do {
                finished = try await plan.write(into: folder) { fraction, file in
                    Task { @MainActor in
                        guard task != nil, fraction >= progress else { return }
                        progress = fraction; fileName = file
                    }
                }
            } catch is CancellationError { self.error = "コピーを中止しました。" }
            catch { self.error = error.localizedDescription }
        }
    }
}
