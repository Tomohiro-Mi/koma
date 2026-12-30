import SwiftUI
import KomaCore
import KomaRender

struct RecordingRoomTool: View {
    @Environment(Editor.self) private var editor
    let hub:CaptureDesk
    let job:ToolTask
    @Binding var room: SessionRoom?
    @Binding var page: Int
    @State private var title = "対談収録"
    @State private var timed = false
    @State private var date = Date().addingTimeInterval(300)
    @State private var list: [SessionRoom.Package] = []
    @State private var selected: UUID?
    @State private var confirm = false
    private var current: SessionTake? { hub.takes.first(where:{ $0.id == selected }) ?? hub.takes.first }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            ToolHint("通話はお使いの通話アプリで行います。各自が手元で録画し、選んだテイクを共有フォルダーで受け渡します。自動転送はしません。")
            if let room {
                HStack {
                    Text(room.room.title).fontWeight(.semibold)
                    Spacer()
                    Button("Finder") { NSWorkspace.shared.open(room.directory) }.buttonStyle(QuietButton())
                    Button("一覧を更新") { refresh(room) }.buttonStyle(QuietButton())
                    Button("別の収録") { self.room = nil; list = [] }.buttonStyle(QuietButton())
                }
                ToolHint(room.directory.path)
                if let scheduled = room.room.scheduled {
                    TimelineView(.periodic(from:.now,by:1)) { t in
                        let remain = Int(scheduled.timeIntervalSince(t.date).rounded(.up))
                        Text("開始予定　"+scheduled.formatted(date:.numeric,time:.standard)+(remain > 0 ? "　あと \(remain) 秒" : "　予定時刻を過ぎました"))
                            .monospacedDigit().foregroundStyle(Ink.mark)
                    }
                }
                if let item = current {
                    HStack {
                        Picker("渡すテイク",selection:Binding(get:{ item.id },set:{ selected = $0 })) {
                            ForEach(hub.takes) { t in Text(t.person).tag(t.id) }
                        }
                        Button("このテイクを共有…") { confirm = true }.buttonStyle(QuietButton())
                    }.alert("このファイルを共有先にコピーしますか？",isPresented:$confirm) {
                        Button("共有先にコピー") { publish(item,to:room) }
                        Button("キャンセル",role:.cancel) {}
                    } message: { Text("「\(item.item.url.lastPathComponent)」の映像・音声・元のメタデータ・名前・時刻・合図が、このフォルダーにアクセス可能な人に渡ります。\n\(room.directory.path)") }
                }
                Divider()
                Text("受け取れるテイク　\(list.count) 本").fontWeight(.medium)
                ScrollView {
                    LazyVStack(alignment:.leading) {
                        ForEach(list) { item in
                            HStack {
                                VStack(alignment:.leading) {
                                    Text(item.person).lineLimit(1)
                                    Text(item.began.formatted(date:.numeric,time:.standard)).font(.caption).foregroundStyle(Ink.dim)
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount:item.bytes,countStyle:.file)).foregroundStyle(Ink.dim)
                                Button("照合して受け取る…") { receive(item,from:room) }.buttonStyle(QuietButton())
                            }.padding(8).background(Ink.panel,in:RoundedRectangle(cornerRadius:5))
                        }
                    }
                }
            } else {
                ToolBlock("既存の収録に参加") {
                    Button("共有された .komaroom を開く…") {
                        guard let folder = ToolFile.folder("共有された .komaroom フォルダーを選んでください。") else { return }
                        do { let r = try SessionRoom.open(folder); room = r; refresh(r) }
                        catch { job.failure = error.localizedDescription }
                    }.buttonStyle(QuietButton())
                }
                ToolBlock("収録フォルダーを作る") {
                    TextField("収録名",text:$title)
                    HStack {
                        Toggle("開始予定を伝える",isOn:$timed)
                        DatePicker("開始予定",selection:$date).labelsHidden().disabled(!timed)
                    }
                    ToolHint("予定は目安の表示です。全員が録画を開始してから、共通の合図を決めます。")
                    Button("作成先を選ぶ…") {
                        guard let folder = ToolFile.folder("参加者がアクセスできる同期フォルダーなどを選びます。",create:true) else { return }
                        job.perform {
                            room = try SessionRoom.create(in:folder,title:title,scheduled:timed ? date : nil,fps:editor.project.fps)
                            return "収録フォルダーを作りました。録画は各自で開始してください。"
                        }
                    }.buttonStyle(MarkButton())
                }
            }
        }.onAppear { if let room { refresh(room) } }
    }
    private func refresh(_ room:SessionRoom) {
        job.run("一覧を確認中") { _ in
            let found = try await room.list()
            try Task.checkCancellation(); list = found.items
            return found.pending.isEmpty ? "" : "同期中または確認できなかったテイクが \(found.pending.count) 本あります。"
        }
    }
    private func publish(_ take:SessionTake,to room:SessionRoom) {
        job.run("共有先にコピーし、照合中") { progress in
            let item = try await room.publish(take,progress:progress)
            try Task.checkCancellation(); list = try await room.list().items
            return "「\(item.person)」を保存しました。ほかの Mac への同期状況は共有サービスで確認してください。"
        }
    }
    private func receive(_ item:SessionRoom.Package,from room:SessionRoom) {
        guard let destination = ToolFile.folder("手元の保存先を指定します。",create:true) else { return }
        job.run("手元にコピーし、照合中") { progress in
            let take = try await room.receive(item,into:destination,progress:progress)
            try Task.checkCancellation(); hub.add([take]); page = 1
            return "「\(item.person)」を受け取りました。"
        }
    }
}
