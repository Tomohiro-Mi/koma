import SwiftUI
import KomaCore
import KomaRender

struct QueueTool:View {
    @Environment(Editor.self) private var editor
    @State private var job=ToolTask()
    @State private var sharedRequest:ShareRequest?
    @State private var confirm=false
    private struct ShareRequest { let spec:OutputRecipe;let p:Project;let size:String;let count:Int }
    private var desk:QueueDesk { editor.renders }
    private var p:Project { editor.project }
    var body:some View {
        @Bindable var desk=desk
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Picker("操作",selection:$desk.chooseList) {
                    if editor.isOpen { Text("納品の設定").tag(false) }
                    Text("キュー　\(desk.waiting)").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:234)
                Spacer()
                if let root=desk.queue?.root {
                    Button {
                        NSWorkspace.shared.open(root)
                    } label: {
                        Label(desk.shared ? root.deletingLastPathComponent().lastPathComponent : "この Mac",
                              systemImage:desk.shared ? "person.2" : "desktopcomputer").lineLimit(1)
                    }.buttonStyle(QuietButton()).help(root.path)
                }
                Menu {
                    Button("この Mac のキュー") { Task { await desk.use() } }
                    Button("共有キューの場所を選ぶ…") { chooseShared() }
                } label: { Text("場所") }.fixedSize().disabled(desk.active)
            }.disabled(job.working)
            if desk.chooseList || !editor.isOpen { JobList(desk:desk) }
            else {
                DeliverySettings(spec:$desk.current,job:job).disabled(job.working)
                let s=desk.current
                HStack {
                    if editor.cutRange != nil {
                        Toggle("I / O",isOn:Binding(get:{s.settings.range != nil},set:{desk.current.settings.range=$0 ? editor.cutRange : nil}))
                    }
                    if !s.format.sound {
                        let size=s.native.size(for:p.settings)
                        Text("\(Int(size.width)) × \(Int(size.height))").foregroundStyle(Ink.dim).monospacedDigit()
                    }
                    Text(Timecode.smpte((s.settings.range?.count ?? p.duration),fps:p.fps)).monospacedDigit()
                    Spacer()
                    if desk.shared {
                        Button("素材を確認して共有…") { request() }.buttonStyle(MarkButton())
                    } else {
                        Button("キューに追加…") { local(start:false) }.buttonStyle(QuietButton())
                        Button("今すぐ開始…") { local(start:true) }.buttonStyle(MarkButton()).disabled(desk.active)
                    }
                }.disabled(desk.queue == nil || job.working || p.duration==0 || (s.needsBridge && !OutputRecipe.hasBridge))
            }
            ToolStatus(job)
            if !desk.issue.isEmpty { ToolHint(desk.issue,warning:true) }
            else if !desk.message.isEmpty && !job.working && job.status.isEmpty { ToolHint(desk.message) }
        }
        .task {
            if !editor.isOpen { desk.chooseList=true }
            if desk.queue==nil { await desk.use() }
            else { await desk.reload() }
            if desk.current.settings.range != nil { desk.current.settings.range=editor.cutRange }
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
                if desk.shared || desk.chooseList { await desk.reload() }
            }
        }
        .confirmationDialog("この共有フォルダにジョブを置きますか？",isPresented:$confirm,presenting:sharedRequest) { request in
            Button("作品と素材をコピー") { submit(request.p,request.spec,nil,start:false) }
            Button("キャンセル",role:.cancel) {}
        } message:{ request in
            Text("「\(request.p.name)」の編集中の状態と参照中の素材・LUT \(request.count) 件（\(request.size)）をコピーします。フォルダを読める人はこれらを閲覧できます。\n\(desk.queue?.root.path ?? "")")
        }
    }
    private func request() {
        let snapshot=RenderQueue.snapshot(p),spec=desk.current
        job.run("参照する素材を確認中") { _ in
            try spec.check(snapshot)
            let collection=try await ProjectCollection.prepare(snapshot)
            try Task.checkCancellation()
            sharedRequest=ShareRequest(spec:spec,p:snapshot,size:ByteCountFormatter.string(fromByteCount:collection.bytes,countStyle:.file),count:collection.files.count)
            confirm=true;return ""
        }
    }
    private func chooseShared() {
        let panel=NSOpenPanel()
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.canCreateDirectories=true
        panel.message="信頼するメンバーだけが書き込める共有ディスクを選んでください。「Koma Render Queue」を作成または開きます。"
        if let path=panel.ask() {
            let folder=path.lastPathComponent=="Koma Render Queue" ? path : path.appendingPathComponent("Koma Render Queue",isDirectory:true)
            Task { await desk.use(folder) }
        }
    }
    private func local(start:Bool) {
        let spec=desk.current
        let title=spec.name.isEmpty ? p.name : spec.name
        let url=spec.directory ? ToolFile.newDirectory(title+" 納品") : ToolFile.destination(title,spec.format.suffix)
        if let url { submit(p,spec,url,start:start) }
    }
    private func submit(_ snapshot:Project,_ spec:OutputRecipe,_ url:URL?,start:Bool) {
        guard let store=desk.queue else { return }
        desk.issue="";desk.message=""
        job.run(desk.shared ? "共有フォルダに素材を集めています" : "登録中") { progress in
            let ticket=try await store.submit(snapshot,recipe:spec,to:url,progress:progress)
            await desk.reload()
            desk.chooseList=true
            if start { desk.start(ticket.id) }
            return ""
        }
    }
}

private struct JobList:View {
    @Bindable var desk:QueueDesk
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                if desk.active {
                    if let job=desk.working {
                        Text(job.title).lineLimit(1)
                        ProgressView(value:job.progress).frame(width:154)
                        Text(job.progress,format:.percent.precision(.fractionLength(0))).monospacedDigit()
                    } else { Text(desk.waitingForMore ? "共有ジョブを待ち受けています" : "次のジョブを準備中") }
                    Spacer()
                    Button("停止・保留") { desk.stop() }.buttonStyle(QuietButton())
                } else {
                    Button("待機中を開始") { desk.start() }.buttonStyle(MarkButton()).disabled(desk.waiting==0)
                    if desk.shared {
                        Button("この Mac で待ち受ける") { desk.start(continuous:true) }.buttonStyle(QuietButton())
                    }
                    Spacer()
                    Button("更新") { Task { await desk.reload() } }.buttonStyle(QuietButton())
                }
            }
            if desk.shared {
                ToolHint("同じ共有ディスクにあるジョブを複数の Mac に振り分けます。信頼できるフォルダだけを使ってください。クラウドの同期フォルダは排他ロックを共有できません。",warning:true)
            }
            if desk.rows.isEmpty {
                VStack(spacing:12) {
                    Image(systemName:"tray").font(.system(size:30)).foregroundStyle(Ink.dim)
                    Text("登録されたジョブはありません").fontWeight(.medium)
                    Text("「納品の設定」で形式を選び、キューに追加します。").foregroundStyle(Ink.dim)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:7) {
                        ForEach(desk.rows) { row in item(row) }
                    }
                }
            }
            ToolHint("ツールを閉じても処理は続きます。停止中のジョブは、再開時にそのジョブの先頭から作り直します。")
        }
    }
    private func item(_ row:RenderQueue.Ticket) -> some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(row.state.rawValue).foregroundStyle(row.state == .failed ? Ink.warn : row.state == .running ? Ink.mark : Ink.dim)
                    .frame(width:66,alignment:.leading)
                Text(row.title).fontWeight(.medium).lineLimit(1).help(row.title)
                Spacer()
                Text(row.format.label).lineLimit(1).foregroundStyle(Ink.dim)
                Text(Timecode.smpte(row.frames,fps:row.fps)).monospacedDigit().foregroundStyle(Ink.dim)
                if row.state == .done {
                    IconButton(symbol:"folder",name:"Finder で表示") { desk.reveal(row) }
                } else if row.state == .running {
                    IconButton(symbol:"pause.fill",name:"保留") { desk.command(row,.pause) }
                } else if row.canRetry {
                    Button("再登録") { desk.command(row,.resume) }.buttonStyle(QuietButton())
                } else {
                    IconButton(symbol:"play.fill",name:"このジョブだけ開始",isEnabled:!desk.active) { desk.start(row.id) }
                }
                rowMenu(row)
            }
            HStack {
                if !row.machine.isEmpty { Text(row.machine).lineLimit(1);Text(String(format:"%.1f 秒",row.elapsed)).monospacedDigit() }
                if row.state == .running { ProgressView(value:row.progress).frame(width:96) }
                if row.state == .failed || row.state == .hold || row.state == .running {
                    Text(row.detail).lineLimit(2).foregroundStyle(row.state == .failed ? Ink.warn : Ink.dim).help(row.detail)
                } else if let output=desk.queue?.destination(row) {
                    Text(output.path).lineLimit(1).truncationMode(.middle).help(output.path)
                }
            }.font(.caption).foregroundStyle(Ink.dim)
        }.padding(.vertical,7).padding(.horizontal,12).background(Ink.panel,in:RoundedRectangle(cornerRadius:8))
    }
    private func rowMenu(_ row:RenderQueue.Ticket) -> some View {
        Menu {
            if row.state == .waiting || row.state == .running {
                Button("保留") { desk.command(row,.pause) }
                Button("中止") { desk.command(row,.cancel) }
            }
            if row.state == .waiting || row.state == .hold {
                Button("上へ") { desk.command(row,.earlier) }
                Button("下へ") { desk.command(row,.later) }
            }
            Button("この出力設定を読み込む") { desk.load(row) }
            if row.state != .running {
                if row.state != .done && !desk.shared {
                    Button("保存先を変更…") {
                        let url=row.directory ? ToolFile.newDirectory(row.title) : ToolFile.destination(row.title,row.format.suffix)
                        if let url { desk.command(row,.redirect(url)) }
                    }
                    if row.canRetry { Button("現在の素材で再登録を許可") { desk.command(row,.acceptSources) } }
                }
                Button("履歴から外す") { desk.command(row,.remove) }
            }
        } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
    }
}
