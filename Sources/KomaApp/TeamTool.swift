import SwiftUI
import KomaCore
import KomaRender

struct TeamTool:View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @AppStorage("reviewer") private var author = "自分"
    @State private var job = ToolTask()
    @State private var latest = [TeamSpace.Version]()
    @State private var board: TeamSpace.Board?
    @State private var key: UUID?
    @State private var selected: UUID?
    @State private var section = 0
    @State private var note = ""
    @State private var text = ""
    @State private var mark = false
    @State private var confirm = false
    @State private var changes: [String]?
    @State private var generation = 0
    private var team:TeamSpace? { editor.team }
    private var p:Project { editor.project }
    private var active:TeamSpace.Version? { board?.history.first { $0.id == selected } ?? board?.history.first }
    private var ticket:TeamSpace.Checkout? { editor.teamTicket }

    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                TextField("担当者名",text:$author).frame(width:104).disabled(ticket != nil)
                if let team {
                    Label(team.root.deletingPathExtension().lastPathComponent,systemImage:"person.2.fill")
                        .lineLimit(1).truncationMode(.middle).help(team.root.path)
                    Text(team.dimensions).font(.system(size:11)).foregroundStyle(Ink.dim)
                    Spacer()
                    Button("更新") { refresh() }.buttonStyle(QuietButton())
                    if ticket == nil {
                        Button("退出") { editor.leaveTeam();board = nil;key = nil;latest = [];job.status = "" }.buttonStyle(QuietButton())
                    }
                }
            }.disabled(job.working)
            if let team {
                if team.compatible(p) {
                    checkoutBar(team).disabled(job.working)
                    if !latest.isEmpty { browser(team).disabled(job.working) }
                } else { ToolHint("参加するには、画面サイズと fps を上記の設定に合わせてください。",warning:true) }
            } else { intro }
            ToolStatus(job)
        }
        .onAppear { if team != nil { refresh(select:ticket?.reel) } }
        .confirmationDialog("編集権を返却します。手元の編集は残り、共有先の版は変わりません。",isPresented:$confirm,titleVisibility:.visible) {
            Button("共有せずに返却") { editor.teamTicket = nil; editor.teamLocal = nil; refresh() }
            Button("キャンセル",role:.cancel) {}
        }
    }

    @ViewBuilder private var intro:some View {
        ToolBlock("共有ディスクで章ごとに編集") {
            ToolHint("新しいチームを作成するか、全員が読み書きできる .komateam フォルダーを開きます。1 つのシーケンスは 1 人だけが編集でき、ほかの人は別の章や確認用のコピーを開けます。")
            HStack {
                Button("チームを作成…") {
                    guard let folder = ToolFile.destination(p.name,"komateam") else { return }
                    job.perform { editor.team = try TeamSpace.create(p,at:folder);return "共有するシーケンスを選びます。" }
                }.buttonStyle(MarkButton())
                Button("参加する…") {
                    guard let folder = ToolFile.folder("共有 .komateam フォルダーを開きます。") else { return }
                    job.perform { editor.team = try TeamSpace(folder);refresh();return "共有先を確認中" }
                }.buttonStyle(QuietButton())
            }
            ToolHint("同時書き込みを防げるファイルロック対応の共有ディスクを使ってください。各自の同期フォルダーでは排他制御が働きません。共有先にアクセスできる人は素材と履歴を閲覧できます。",warning:true)
        }
    }

    @ViewBuilder private func checkoutBar(_ team:TeamSpace) -> some View {
        if let ticket {
            ToolBlock("取得中　"+(ticket.base?.title ?? "")) {
                if p.activeSequence.id == editor.teamLocal {
                    HStack {
                        TextField("変更メモ",text:$note)
                        Button("保存して返却") { publish(team) }.buttonStyle(MarkButton())
                    }
                } else if let id = editor.teamLocal, p.sequences.contains(where:{$0.id == id}) {
                    Button("取得中のシーケンスに戻る") { job.perform { try editor.changeSequence(id);dismiss();return "" } }.buttonStyle(QuietButton())
                }
                HStack {
                    Button("編集を続ける") { dismiss() }.buttonStyle(QuietButton())
                    Spacer()
                    Button("共有せずに返却…") { confirm = true }.buttonStyle(QuietButton())
                }
                ToolHint("編集を終えたら上部の鍵から返却します。作品を閉じると編集権を返却し、未共有の変更は手元だけに残します。")
            }
        } else {
            ToolBlock("「\(p.activeSequence.name)」を新しく共有") {
                HStack {
                    TextField("変更メモ",text:$note)
                    Button("新しい章として共有") { publish(team) }.buttonStyle(MarkButton()).disabled(p.duration == 0 || author.isEmpty)
                }
                ToolHint("この章が使う子シーケンス、別テイク、LUT と素材ファイル全体も共有します。すでにある同一内容のファイルは再利用します。")
            }
        }
    }

    @ViewBuilder private func browser(_ team:TeamSpace) -> some View {
        HStack {
            Picker("章",selection:Binding(get:{key},set:{ refresh(select:$0) })) {
                ForEach(latest) { v in Text(v.title+"　v\(v.index)").tag(Optional(v.reel)) }
            }.frame(maxWidth:278)
            Spacer()
            if let name = board?.owner {
                Label(name+" が取得中",systemImage:"lock.fill").foregroundStyle(Ink.mark).lineLimit(1)
            }
            if let v = board?.history.first {
                Button("最新版を取得して編集") { download(team,v,lock:true) }.buttonStyle(QuietButton())
                    .disabled(ticket != nil || board?.owner != nil || author.isEmpty)
            }
        }
        Picker("ページ",selection:$section) {
            Text("版の履歴と比較").tag(0); Text("メッセージとマーカー").tag(1)
        }.pickerStyle(.segmented).labelsHidden()
        if let board, let v = active {
            if section == 0 {
                HStack {
                    Picker("版",selection:Binding(get:{v.id},set:{selected = $0;changes = nil})) {
                        ForEach(board.history) { x in Text("v\(x.index)　\(x.author)　\(x.date.formatted(date:.numeric,time:.shortened))").tag(x.id) }
                    }
                    Button("手元と比較") { compare(team,v) }.buttonStyle(QuietButton())
                    Button("コピーを開く") { download(team,v,lock:false) }.buttonStyle(QuietButton())
                }
                ToolHint("\(v.clips) クリップ ・ \(Timecode.smpte(v.duration,fps:p.fps))　\(v.note)")
                if let changes {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:4) {
                            if changes.isEmpty { Text("タイムラインに差はありません。") }
                            ForEach(changes.indices,id:\.self) { i in Text(changes[i]).textSelection(.enabled) }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(maxHeight:105)
                }
            } else {
                if let head = board.history.first {
                    HStack {
                        Text("v\(head.index) ・ \(Timecode.smpte(min(editor.playhead,head.duration),fps:p.fps))").monospacedDigit()
                        TextField("この位置のメッセージ",text:$text)
                        Toggle("マーカー",isOn:$mark)
                        Button("共有") { send(team,head) }.buttonStyle(QuietButton()).disabled(text.isEmpty)
                    }
                }
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:6) {
                        ForEach(board.messages) { msg in
                            HStack {
                                Button(Timecode.smpte(msg.frame,fps:p.fps)) {
                                    editor.playback.seek(min(max(0,p.duration-1),msg.frame)); dismiss()
                                }.buttonStyle(.plain).foregroundStyle(Ink.mark).monospacedDigit()
                                let version = board.history.first { $0.id == msg.version }?.index ?? 0
                                Text("v\(version)　\(msg.author)　\(msg.text)").textSelection(.enabled)
                                Spacer()
                                if let kind = msg.kind {
                                    Button("手元に追加") {
                                        editor.edit("共有マーカーを追加") { project in
                                            var marker = Marker(frame:msg.frame,kind:kind,name:msg.text)
                                            marker.id = msg.id; project.markers.append(marker)
                                        }
                                    }.buttonStyle(QuietButton()).disabled(p.markers.contains(where:{$0.id == msg.id}) || msg.frame > p.duration)
                                }
                            }
                        }
                    }
                }.frame(maxHeight:120)
            }
        }
    }

    private func refresh(select:UUID? = nil) {
        guard let team else { return }
        let preference = select ?? key
        generation += 1;let current = generation
        job.run("履歴を確認中") { _ in
            let (items,k,b) = try await Task.detached {
                let items = try team.list()
                let k = items.first(where:{$0.reel == preference})?.reel ?? items.first?.reel
                return (items,k,try k.map { try team.board($0) })
            }.value
            try Task.checkCancellation()
            guard current == generation else { return "" }
            latest = items;key = k;board = b;selected = nil;changes = nil
            return ""
        }
    }

    private func publish(_ team:TeamSpace) {
        let current = p, message = note, name = author
        job.run("素材と編集を照合中") { progress in
            var holder:TeamSpace.Checkout? = try ticket ?? team.createReel(author:name)
            let v = try await holder!.commit(current,note:message,progress:progress)
            editor.teamTicket = nil;editor.teamLocal = nil;holder = nil;note = ""
            let stats = ByteCountFormatter.string(fromByteCount:v.reused,countStyle:.file)
            let list = try team.list()
            latest = list;key = v.reel;board = try team.board(v.reel);selected = nil;changes = nil
            return "v\(v.index) を保存しました。既存素材 \(stats) を再利用しました。"
        }
    }
    private func download(_ team:TeamSpace,_ v:TeamSpace.Version,lock:Bool) {
        let rev = editor.revision, name = author
        job.run("共有した版を確認中") { progress in
            let holder = lock ? try team.checkout(v,author:name) : nil
            let other = try await team.fetch(v,progress:progress)
            try Task.checkCancellation()
            guard editor.revision == rev else { throw StudioError("作品が変更されました。もう一度取得してください。") }
            var id = UUID()
            try editor.apply("共有シーケンスを開く") { id = try $0.includeTeamRevision(other) }
            if let holder { editor.teamTicket = holder; editor.teamLocal = id }
            editor.didSwitchSequence(); dismiss()
            return ""
        }
    }
    private func compare(_ team:TeamSpace,_ v:TeamSpace.Version) {
        job.run("照合と比較") { progress in
            let other = try await team.fetch(v,progress:progress)
            changes = p.compareSequence(other.activeSequence)
            return ""
        }
    }
    private func send(_ team:TeamSpace,_ head:TeamSpace.Version) {
        job.perform {
            _ = try team.post(on:head,author:author,text:text,frame:min(editor.playhead,head.duration),marker:mark ? .note : nil)
            text = "";board = try team.board(head.reel)
            return ""
        }
    }
}

