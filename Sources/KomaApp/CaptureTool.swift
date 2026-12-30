import SwiftUI
import KomaCore
import KomaRender

struct CaptureTool: View {
    @Environment(Editor.self) private var editor
    @State private var page = 0
    @State private var choice = CaptureChoice()
    @State private var screens: [CaptureSource] = []
    @State private var cameras: [(id:String,label:String)] = []
    @State private var mics: [(id:String,label:String)] = []
    @State private var sourceID = ""
    @State private var job = ToolTask()
    @State private var sync = SessionTake.Sync.wall
    @State private var layout = WallLayout.inset
    @State private var name = "収録"
    @State private var room: SessionRoom?
    @State private var fromLibrary = false
    private var hub: CaptureDesk { editor.capture }
    private var selected: [SessionTake] { hub.takes.filter(\.include) }
    private var canStart: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["KOMA_TEST_CAPTURE"] != nil { return true }
        #endif
        return !choice.mode.hasScreen || choice.source != nil
    }
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            Picker("収録",selection:$page) {
                Text("録画").tag(0); Text("同期と配置  \(hub.takes.count)").tag(1); Text("共同収録").tag(2)
            }.labelsHidden().pickerStyle(.segmented).disabled(hub.busy || job.working)
            if page == 0 {
                if hub.busy { live } else { setup }
                ToolHint(hub.warning,warning:true)
                ToolHint(hub.status)
            } else if page == 1 { editTakes }
            else { RecordingRoomTool(hub:hub,job:job,room:$room,page:$page).disabled(job.working) }
            ToolStatus(job)
        }.onAppear { hub.enter(editor) }
            .onDisappear { if hub.busy { hub.stop() } }
    }
    private var setup: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                Picker("入力",selection:$choice.mode) {
                    ForEach(StudioCaptureMode.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if choice.mode.hasScreen {
                    HStack {
                        Button(screens.isEmpty ? "共有可能な画面を調べる…" : "一覧を更新") {
                            job.run("画面を確認中") { _ in
                                do {
                                    let choices = try await CaptureSource.list()
                                    try Task.checkCancellation()
                                    screens = choices; sourceID = ""; choice.source = nil
                                    return "収録する画面かウインドウを指定してください。"
                                } catch is CancellationError { throw CancellationError() }
                                catch { throw StudioError("「システム設定」の画面収録の許可を確認してください。\(error.localizedDescription)") }
                            }
                        }.buttonStyle(QuietButton())
                        Picker("画面",selection:$sourceID) {
                            Text("選択してください").tag("")
                            ForEach(screens) { s in Text(s.label).tag(s.id) }
                        }.labelsHidden().onChange(of:sourceID) { choice.source = screens.first { $0.id == sourceID } }
                    }
                    HStack {
                        Toggle("カーソル",isOn:$choice.cursor)
                        Toggle("クリックを表示",isOn:$choice.clicks).disabled(!choice.cursor)
                        Toggle("システム音声",isOn:$choice.withSystem)
                        Spacer()
                        Picker("画面 fps",selection:$choice.fps) { Text("30").tag(30); Text("60").tag(60) }.frame(width:143)
                    }
                }
                if choice.mode.hasCamera { device("カメラ",items:cameras,selection:$choice.camera) }
                HStack {
                    Toggle("マイク",isOn:$choice.withMic)
                    if choice.withMic { device("入力",items:mics,selection:$choice.microphone) }
                    Spacer()
                    if choice.mode.hasCamera || choice.withMic {
                        Button("入力機器を調べる") {
                            cameras = CaptureChoice.devices(true); mics = CaptureChoice.devices(false)
                        }.buttonStyle(QuietButton())
                    }
                }
                HStack {
                    Picker("長辺の上限",selection:$choice.edge) {
                        Text("1280 px").tag(1280); Text("1920 px").tag(1920); Text("3840 px").tag(3840)
                    }
                    Picker("カウント",selection:$choice.delay) {
                        ForEach([0,3,5,10],id:\.self) { n in Text(n == 0 ? "すぐに" : "\(n) 秒").tag(n) }
                    }
                }
                HStack {
                    TextField("出演者・テイク名",text:$choice.person)
                    Button("保存先を変更…") { if let u = ToolFile.folder("収録先を指定します。",create:true) { choice.folder = u } }.buttonStyle(QuietButton())
                }
                ToolHint((choice.folder ?? CaptureDesk.base).path)
                ToolHint("画面とカメラを同時に使うと別ファイルになり、マイクはカメラ側に付きます。カメラは機器の対応解像度と fps で記録します。画面収録には通知やほかのアプリの音が含まれることがあります。")
            }.padding(.trailing,6)
        }.disabled(job.working)
        .safeAreaInset(edge:.bottom) {
            HStack {
                if let folder = hub.directory { Button("直前の収録を表示") { NSWorkspace.shared.open(folder) }.buttonStyle(QuietButton()) }
                Spacer()
                Button { job.status = ""; job.failure = ""; hub.begin(choice,editor:editor) } label:{
                    Label("録画を始める",systemImage:"record.circle")
                }.buttonStyle(MarkButton()).disabled(!canStart || job.working)
            }.padding(.top,6).background(Ink.canvas)
        }
    }
    private func device(_ name:String,items:[(id:String,label:String)],selection:Binding<String>) -> some View {
        Picker(name,selection:selection) {
            Text("システム既定").tag("")
            ForEach(items,id:\.id) { d in Text(d.label).tag(d.id) }
        }
    }
    private var live: some View {
        VStack(spacing:16) {
            Spacer()
            if case .countdown(let n) = hub.phase { Text("\(n)").font(.system(size:68,weight:.medium,design:.monospaced)).foregroundStyle(Ink.mark) }
            else if hub.phase == .recording {
                Label("録画中 ・ "+choice.mode.rawValue,systemImage:"record.circle.fill").font(.title3).foregroundStyle(Ink.warn)
                TimelineView(.periodic(from:.now,by:0.25)) { t in
                    let seconds = max(0,Int(t.date.timeIntervalSince(hub.firstStart ?? t.date)))
                    Text(String(format:"%02d:%02d:%02d",seconds/3600,seconds/60%60,seconds%60))
                        .font(.system(size:48,weight:.medium,design:.monospaced))
                }
            } else {
                ProgressView()
                Text(hub.phase == .finishing ? "録画ファイルを保存中" : hub.phase == .permissions ? "入力の許可を確認中" : "収録を準備中")
            }
            HStack {
                if hub.phase == .recording {
                    Button("合図を記録  \(hub.marks.count)") { hub.slate() }.buttonStyle(QuietButton()).keyboardShortcut("m",modifiers:[])
                }
                Button(hub.phase == .recording ? "停止して保存" : "中止") { hub.stop() }
                    .buttonStyle(MarkButton()).disabled(hub.phase == .finishing).keyboardShortcut(.cancelAction)
            }
            if let url = hub.directory { ToolHint(url.path) }
            Spacer()
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Ink.panel,in:RoundedRectangle(cornerRadius:8))
    }
    private var editTakes: some View {
        @Bindable var model = hub
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Button("収録メモを開く…") {
                    if let file = ToolFile.choose(["komarec"]) {
                        job.run("収録を読み込んでいます") { _ in
                            let list = try await SessionSheet.read(file)
                            try Task.checkCancellation(); hub.add(list)
                            return "\(list.count) 本の収録を確認しました。"
                        }
                    }
                }.buttonStyle(QuietButton())
                Button("素材棚から追加…") { fromLibrary = true }.buttonStyle(QuietButton()).popover(isPresented:$fromLibrary) { library }
                Spacer()
                Button("選択を反転") { for i in hub.takes.indices { hub.takes[i].include.toggle() } }.buttonStyle(QuietButton())
            }
            if hub.takes.isEmpty { ToolHint("録画を終えるか、既存の動画・音声・収録メモを選んでください。") }
            ScrollView {
                VStack(spacing:6) {
                    ForEach($model.takes) { $t in
                        let key = t.id
                        HStack {
                            Toggle("使う",isOn:$t.include).labelsHidden()
                            MediaThumb(item:t.item,time:t.marks.first).frame(width:58,height:45)
                            VStack(alignment:.leading) {
                                TextField("テイク",text:$t.person)
                                Text(t.began.formatted(date:.numeric,time:.standard)+"  ・  \(t.tracks) 音声").foregroundStyle(Ink.dim).font(.caption)
                            }
                            Toggle("消音",isOn:$t.muted)
                            VStack(alignment:.trailing) {
                                HStack {
                                    Text("合図（秒）").foregroundStyle(Ink.dim)
                                    TextField("なし",value:Binding<Double?>(get:{ t.marks.first },set:{ value in
                                        guard let v = value else { t.marks = []; return }
                                        guard v.isFinite,v >= 0,v < t.item.duration else { return }
                                        if t.marks.isEmpty { t.marks = [v] } else { t.marks[0] = v }
                                    }),format:.number.precision(.fractionLength(3))).frame(width:90)
                                }
                                HStack {
                                    Text("補正（コマ）").foregroundStyle(Ink.dim)
                                    TextField("0",value:$t.correction,format:.number).frame(width:63)
                                    Stepper("補正",value:$t.correction,in:-1_000_000...1_000_000).labelsHidden()
                                }
                            }
                            Button { hub.takes.removeAll { $0.id == key } } label: { Image(systemName:"minus.circle") }.buttonStyle(.plain).help("一覧から外す。元ファイルは残ります")
                        }.padding(8).background(Ink.panel,in:RoundedRectangle(cornerRadius:6))
                    }
                }.padding(.trailing,8)
            }
            ToolHint("最初の合図は各素材の先頭からの秒数です。収録開始日時は各 Mac の時計と録画開始通知に依存します。共通音や合図で調整してください。")
            HStack {
                Picker("同期",selection:$sync) { ForEach(SessionTake.Sync.allCases) { s in Text(s.rawValue).tag(s) } }
                Picker("配置",selection:$layout) { ForEach(WallLayout.allCases,id:\.self) { s in Text(s.rawValue).tag(s) } }
            }
            HStack {
                TextField("新しいシーケンス名",text:$name)
                Button("同期して \(selected.count) 本を配置") {
                    let list = selected
                    job.run("収録を同期しています") { _ in
                        let positions = try await SessionTake.offsets(list,fps:editor.project.fps,sync:sync)
                        try Task.checkCancellation()
                        try editor.apply("収録の同期と配置") { p in _ = try SessionTake.assemble(list,offsets:positions,layout:layout,name:name,into:&p) }
                        editor.selection = []; editor.playback.seek(0)
                        return "新しいシーケンスに映像と音声を別々に配置しました。"
                    }
                }.buttonStyle(MarkButton()).disabled(selected.isEmpty || name.isEmpty)
            }
        }.disabled(job.working)
    }
    private var library: some View {
        let present = Set(hub.takes.map(\.item.path))
        let list = editor.project.media.filter { $0.kind != .photo && !$0.isMissing && !present.contains($0.path) && !BuiltInAudio.isBuiltIn($0.path) }
        return ScrollView {
            LazyVStack(alignment:.leading) {
                if list.isEmpty { ToolHint("追加できる素材がありません。") }
                ForEach(list) { m in
                    Button(m.name) {
                        fromLibrary = false
                        job.run("音声を確認中") { _ in
                            guard let e = await AssetStore.shared.load(m.path) else { throw StudioError("素材を確認できません。") }
                            try Task.checkCancellation()
                            hub.add([SessionTake(person:m.name,item:m,began:m.createdAt ?? .now,tracks:e.streams.count,marks:m.useFrom.map { [$0] } ?? [])])
                            return m.createdAt == nil ? "収録日時が不明です。手動で位置を調整してください。" : ""
                        }
                    }.buttonStyle(QuietButton())
                }
            }
        }.padding(14).frame(width:300,height:270).foregroundStyle(Ink.text).background(Ink.panel)
    }
}
