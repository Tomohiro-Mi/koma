import SwiftUI
import KomaCore
import KomaRender

struct ConsolidateTool: View {
    @Environment(Editor.self) private var editor
    @State private var job = ToolTask()
    @State private var margin = 2.0
    @State private var result: MediaConsolidation.Result?
    @State private var plan: MediaConsolidation?
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            ToolBlock("使用区間をまとめて保存") {
                ToolHint("全シーケンスと別テイクの映像・音声を、前後に余白を残して集めます。離れた区間は別素材になり、写真と LUT はそのまま残ります。元の作品と素材は変わりません。")
                HStack {
                    Text("前後それぞれ")
                    Stepper(String(format:"%.2f 秒",margin),value:$margin,in:0...120,step:0.25).monospacedDigit()
                    Spacer()
                    ForEach([0,1,2,5,10],id:\.self) { n in
                        Button("\(n) 秒") { margin = Double(n) }.buttonStyle(QuietButton())
                    }
                }
                if let plan {
                    Text("\(plan.sources) 素材から \(plan.pieces) 区間　\(duration(plan.originalSeconds)) → 約 \(duration(plan.selectedSeconds))")
                        .foregroundStyle(Ink.mark).monospacedDigit()
                }
                ToolHint("再圧縮なしで切り出せない素材や、検査で差が出たものはファイル全体を残します。実際の容量は保存後に表示します。")
                Button("別の作品として保存…") { save() }.buttonStyle(MarkButton()).disabled(plan == nil)
            }.disabled(job.working)
            ToolStatus(job)
            if let r = result {
                HStack {
                    Text("\(size(r.before)) → \(size(r.after))").monospacedDigit()
                    Spacer()
                    Button("Finder に表示") { NSWorkspace.shared.activateFileViewerSelecting([r.file]) }.buttonStyle(QuietButton())
                }
                if !r.full.isEmpty {
                    ToolBlock("素材全体を保存した理由") {
                        ForEach(r.full.indices,id:\.self) { i in
                            Text("\(r.full[i].name)　\(r.full[i].reason)").font(.system(size:12)).textSelection(.enabled)
                        }
                    }
                }
            }
        }.task(id:margin) {
            plan = nil
            let p = editor.project, handles = margin
            do {
                let value = try await Task.detached { try MediaConsolidation(p,handles:handles) }.value
                try Task.checkCancellation(); plan = value
            } catch is CancellationError {} catch { job.perform { throw error } }
        }
    }
    func size(_ n:Int64) -> String { ByteCountFormatter.string(fromByteCount:n,countStyle:.file) }
    func duration(_ seconds:Double) -> String {
        let n = Int(seconds.rounded())
        return String(format:"%d:%02d:%02d",n/3600,(n/60)%60,n%60)
    }
    func save() {
        guard let plan, let folder = ToolFile.folder("コピーを置くフォルダーを選びます。",create:true) else { return }
        result = nil
        job.run("切り出して照合中") { progress in
            let r = try await plan.save(into:folder) { value,_ in progress(value) }
            result = r
            return "\(r.sliced) 素材を \(r.segments) 区間に切り出しました。全体を残した動画・音声は \(r.full.count) 件です。"
        }
    }
}

