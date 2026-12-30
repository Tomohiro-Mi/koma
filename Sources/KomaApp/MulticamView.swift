import KomaCore
import KomaRender
import SwiftUI

extension Editor {
    func openMulticam(_ movies: [MediaItem]) {
        guard sheet == nil, isOpen, busy == nil, !narrator.isBusy else { return }
        guard let session = Multicam(movies, fps: project.fps), movies.allSatisfy({ !$0.isMissing }) else {
            toast = "読み込める動画を 2〜25 本選んでください"; return
        }
        closePreview(); SoundPlayer.shared.stop(); playback.pause()
        sheet = .multicam(session)
    }
}

struct MulticamView: View {
    private let editor: Editor, projectID: UUID, at: Int
    @State private var session: Multicam
    @State private var undo = [Multicam]()
    @State private var redo = [Multicam]()
    @State private var player = Playback()
    @State private var output = false
    @State private var automatic = false
    // macOS はシート内の最初の入力欄に自動でフォーカスする。数値を選んだときだけ
    // 入力欄にして、表示直後やシーク後は数字キーをカメラ操作に使う。
    @State private var editingCamera: Int?
    @FocusState private var offsetFocus: Int?
    @State private var syncing: Task<Void, Never>?
    @State private var notice: String?
    @Environment(\.dismiss) private var dismiss

    init(editor: Editor, session: Multicam) {
        self.editor = editor; projectID = editor.project.id; at = editor.playhead
        _session = State(initialValue: session)
    }

    private var length: Int { session.duration }
    private var current: Multicam.Cut { session.current(at: player.frame) }
    private var canAlign: Bool { session.cuts.count == 1 && syncing == nil }
    private let keys = Array("123456789qwertyuiopasdfgh")
    private func cameraColor(_ i: Int) -> Color {
        let first = [Color(hex: 0x75B4DE),Color(hex: 0x76C9AA),Color(hex: 0xBC9AE4),Color(hex: 0xE99A70)]
        return i < 4 ? first[i] : Color(hue:(0.618*Double(i)).truncatingRemainder(dividingBy: 1), saturation:0.57, brightness:0.91)
    }
    private func time(_ f: Int) -> String { Timecode.string(frame: f, fps: session.fps) }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("マルチカム").font(.system(size: 19, weight: .bold))
                Text("共通区間  \(time(length))  ・  \(session.fps) fps").foregroundStyle(Ink.dim).monospacedDigit()
                Spacer()
                Picker("画面", selection: $output) {
                    Text("カメラを切り替える").tag(false)
                    Text("仕上がりを確認").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 270).disabled(syncing != nil || length == 0)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 10) {
                    monitor
                    cutBar
                    transport
                }.frame(width: 624).disabled(syncing != nil)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("録画開始のずれ").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if syncing != nil { ProgressView().controlSize(.small) }
                        else {
                            Button("音で同期") { sync() }.buttonStyle(QuietButton())
                                .disabled(!canAlign || !session.cameras[0].hasAudio || session.cameras.dropFirst().allSatisfy { !$0.hasAudio })
                                .help("1 番を基準に先頭 75 秒を照合します。ずれは前後 15 秒まで")
                        }
                    }
                    HStack {
                        Menu("同期方法") {
                            Button("素材のイン点") { align(.start) }
                            Button("素材のアウト点") { align(.end) }
                            Button("撮影日時・ファイル日時") { align(.recording) }
                            Button("埋め込みタイムコード") { alignTimecodes() }
                            Divider()
                            Button("先頭を揃える") { align(.zero) }
                        }.disabled(!canAlign)
                        Text("\(session.cameras.count) 台").foregroundStyle(Ink.dim)
                    }
                    ScrollView {
                        VStack(spacing:6) {
                            ForEach(session.cameras.indices, id: \.self) { cameraRow($0) }
                        }
                    }.frame(height: min(170, CGFloat(session.cameras.count * 34)))

                    Text(session.cuts.count > 1 ? "ずれを直すには、切り替えをリセットしてください。" : "1 番より後に録画を始めたカメラは、遅れたコマ数を正の値で入れます。")
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(Ink.dim).font(.system(size: 11))
                    Spacer(minLength: 1)
                    audioControls
                }.frame(width: 250).padding(14).background(Ink.raised, in: RoundedRectangle(cornerRadius: 8))
            }.fixedSize(horizontal: false, vertical: true)
            HStack {
                IconButton(symbol: "arrow.uturn.backward", name: "直前の操作を取り消す", isEnabled: !undo.isEmpty) { revert(false) }
                IconButton(symbol: "arrow.uturn.forward", name: "操作をやり直す", isEnabled: !redo.isEmpty) { revert(true) }
                Button("この切り替えを消す") { let f = player.frame; change { $0.removeCut(at: f) } }
                    .buttonStyle(QuietButton()).disabled(current.frame == 0 || output)
                Button("リセット") { change { $0.reset() } }.buttonStyle(QuietButton()).disabled(session.cuts.count == 1 && session.cuts[0].camera == 0)
                Spacer()
                Button("話者で切り替え…") { player.pause();automatic = true }.buttonStyle(QuietButton()).disabled(length == 0)
                Text("再生位置 \(time(at)) から配置").foregroundStyle(Ink.dim).monospacedDigit()
            }.disabled(syncing != nil)
            HStack {
                Text(notice ?? (output ? "映像の切り替えと音声を確認します。本編の既存のクリップは重ねずに試聴できます。" : "再生中に映像をクリックするか、\(String(keys.prefix(session.cameras.count)).uppercased()) のキーで次のカメラを選びます。"))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).foregroundStyle(notice == nil ? Ink.dim : Ink.text)
                Spacer()
                Button("キャンセル") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                Button("タイムラインに追加") { commit() }.buttonStyle(MarkButton()).disabled(length == 0 || syncing != nil)
            }.frame(minHeight: 32)
        }.font(.system(size: 12)).padding(20).frame(width: 958).background(Ink.panel).foregroundStyle(Ink.text)
            .onChange(of: offsetFocus) { _, focus in
                if focus == nil { editingCamera = nil }
            }
            .onAppear { player.player.isMuted = editor.playback.player.isMuted; refresh() }
            #if DEBUG
            .onAppear {
                TestDriver.shared?.cameraStatus = {
                    let cuts = session.cuts.map { "\($0.frame):\($0.camera + 1)" }.joined(separator: ",")
                    return "camera \(current.camera + 1) at \(player.frame)/\(length) offsets \(session.offsets) cuts \(cuts) settled \(player.isSettled)"
                }
            }
            .onDisappear { TestDriver.shared?.cameraStatus = nil }
            #endif
            .sheet(isPresented:$automatic) {
                SpeakerSwitchView(session) { next in
                    change { $0 = next }
                    output = true;seek(0)
                    notice = "\(next.cuts.count) カットの案です。音声の設定は維持しました。カメラを切り替える画面で調整できます。"
                }
            }
            .onChange(of: output) { refresh() }
            .onDisappear { syncing?.cancel(); player.dispose() }
    }

    private var monitor: some View {
        let rows = session.rows, columns = session.columns
        return ZStack {
            Color.black
            if length > 0 {
                PlayerSurface(player: player.player).allowsHitTesting(false)
                    .overlay(alignment:.bottomLeading) { ProxyNotice(playback:player) }
                if !output {
                    VStack(spacing: 0) {
                        ForEach(0..<rows, id: \.self) { row in
                            HStack(spacing: 0) {
                                ForEach(0..<columns, id: \.self) { col in
                                    let i = row*columns+col
                                    if session.cameras.indices.contains(i) { cameraButton(i) }
                                    else { Color.clear }
                                }
                            }
                        }
                    }.frame(width: 624, height: 351*Double(rows)/Double(columns))
                }
                if let msg = player.status {
                    Text(msg).padding(9).background(.black.opacity(0.8), in: Capsule()).allowsHitTesting(false)
                }
            } else {
                Text("全カメラに共通する映像がありません。\n録画開始のずれか、素材の使用範囲を調整してください。")
                    .foregroundStyle(Ink.dim).multilineTextAlignment(.center)
            }
        }.frame(width: 624, height: 351).clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func cameraButton(_ i: Int) -> some View {
        let active = current.camera == i
        return Button {
            editingCamera = nil
            let f = player.frame
            change { $0.select(i, at: f) }
        } label: {
            ZStack(alignment: .topLeading) {
                Color.clear
                Text(i < 9 ? "\(i+1)" : "\(i+1)  \(String(keys[i]).uppercased())").font(.system(size: 13, weight: .bold)).frame(width: i < 9 ? 25 : 58, height: 22)
                    .background(active ? Ink.mark : .black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(active ? Ink.onMark : .white).padding(8)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { Rectangle().strokeBorder(active ? Ink.mark : Ink.panel, lineWidth: active ? 3 : 1) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).keyboardShortcut(KeyEquivalent(keys[i]), modifiers: [])
            .accessibilityLabel("カメラ \(i+1) に切り替える").accessibilityAddTraits(active ? .isSelected : [])
    }

    private var cutBar: some View {
        GeometryReader { g in
            let width = g.size.width, unit = width / Double(max(length,1))
            ZStack(alignment: .leading) {
                Ink.canvas
                ForEach(session.cuts.indices, id: \.self) { i in
                    let cut = session.cuts[i]
                    let end = i+1 == session.cuts.count ? length : session.cuts[i+1].frame
                    let w = Double(end-cut.frame)*unit
                    cameraColor(cut.camera).opacity(cut == current ? 0.95 : 0.58)
                        .frame(width: max(0, w-1))
                        .overlay(alignment: .leading) { if w > 22 { Text("\(cut.camera+1)").bold().foregroundStyle(Ink.canvas).padding(.leading, 6) } }
                        .offset(x: Double(cut.frame)*unit)
                }
                Rectangle().fill(.white).frame(width: 2).offset(x: Double(player.frame)*unit)
            }.clipShape(RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in seek(Int(v.location.x/unit)) })
        }.frame(height: 25).accessibilityLabel("切り替え位置").accessibilityValue(time(player.frame))
    }

    private var transport: some View {
        HStack(spacing: 8) {
            IconButton(symbol: "backward.end.fill", name: "先頭へ") { seek(0) }
            IconButton(symbol: "backward.frame.fill", name: "1 コマ戻る") { seek(player.frame-1) }
            Button { editingCamera = nil; player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 19)
            }.buttonStyle(MarkButton()).keyboardShortcut(.space, modifiers: []).accessibilityLabel("再生または停止")
            IconButton(symbol: "forward.frame.fill", name: "1 コマ進む") { seek(player.frame+1) }
            Text(time(player.frame)).fontWeight(.medium).monospacedDigit()
            Slider(value: Binding(get: { Double(player.frame) }, set: { seek(Int($0)) }), in: 0...Double(max(1,length-1)), step: 1).controlSize(.small)
        }.disabled(length == 0)
    }

    private func cameraRow(_ i: Int) -> some View {
        HStack(spacing: 6) {
            Text("\(i+1)").fontWeight(.bold).foregroundStyle(cameraColor(i)).frame(width: 18)
            Text(session.cameras[i].name).lineLimit(1).truncationMode(.middle).help(session.cameras[i].name)
            Spacer(minLength: 0)
            if i == 0 {
                Text("基準").foregroundStyle(Ink.dim).frame(height: 24)
            } else {
                let offset = Binding<Int>(get: { session.offsets[i] }, set: { v in change { $0.align(i, frames: v) } })
                Group {
                    if editingCamera == i && canAlign {
                        TextField("コマ", value: offset, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                            .focused($offsetFocus, equals: i).onAppear { offsetFocus = i }
                            .onSubmit { editingCamera = nil }
                    } else {
                        Button { player.pause(); editingCamera = i } label: {
                            Text(String(session.offsets[i])).lineLimit(1).minimumScaleFactor(0.7)
                                .padding(.horizontal, 6).frame(width: 60, height: 23, alignment: .trailing)
                                .background(Ink.canvas, in: RoundedRectangle(cornerRadius: 5))
                                .overlay { RoundedRectangle(cornerRadius: 5).stroke(Ink.faint.opacity(0.45)) }
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help("クリックしてコマ数を入力。Return で確定します")
                    }
                }.frame(width: 60).disabled(!canAlign)
                    .accessibilityLabel("カメラ \(i+1) のずれ（コマ）").accessibilityValue(String(session.offsets[i]))
                Stepper("1 コマずつ調整", value: offset).labelsHidden().disabled(!canAlign)
            }
        }.monospacedDigit().frame(height: 28)
    }

    private func seek(_ value: Int) { editingCamera = nil; player.pause(); player.seek(value.clamped(to: 0...max(0,length-1))) }
    private func refresh() {
        player.pause()
        guard length > 0 else { player.close(); return }
        let f = min(player.frame, length-1)
        player.show(session.preview(output: output ? editor.project.settings : nil)); player.seek(f)
    }
    private func replace(with next: Multicam) {
        let rebuild = next.offsets != session.offsets || next.soundChannels != session.soundChannels || next.followsPicture != session.followsPicture || output
        session = next; notice = nil
        if rebuild { refresh() }
    }
    private func change(_ adjust: (inout Multicam) -> Void) {
        var next = session; adjust(&next)
        guard next != session else { return }
        undo.append(session); if undo.count > 100 { undo.removeFirst() }; redo = []
        replace(with: next)
    }
    private func revert(_ forward: Bool) {
        if forward, let s = redo.popLast() { undo.append(session); replace(with: s) }
        else if !forward, let s = undo.popLast() { redo.append(session); replace(with: s) }
    }
    private var audioControls: some View {
        Group {
            HStack {
                Text("音声の選択").font(.system(size:13,weight:.semibold))
                Spacer()
                Menu("追加でミックス") {
                    ForEach(session.cameras.indices, id:\.self) { i in
                        if session.cameras[i].hasAudio && session.sound != i {
                            Button { change { $0.mix(i) } } label: {
                                Label("\(i+1)　\(session.cameras[i].name)",systemImage:session.additionalSounds.contains(i) ? "checkmark.circle.fill" : "circle")
                            }
                        }
                    }
                }.fixedSize().disabled(session.sound == nil || syncing != nil)
            }
            Picker("使用する音声",selection:Binding(get:{
                session.followsPicture ? -2 : (session.sound ?? -1)
            },set:{ i in
                if i == -2 { change { $0.followPicture() } }
                else { change { $0.listen(to:i < 0 ? nil : i) } }
            })) {
                Text("映像の切り替えに追従").tag(-2)
                Text("音声なし").tag(-1)
                ForEach(session.cameras.indices,id:\.self) { i in
                    if session.cameras[i].hasAudio { Text("\(i+1)　\(session.cameras[i].name)").tag(i) }
                }
            }.labelsHidden().frame(maxWidth:.infinity).disabled(syncing != nil)
            Text(session.followsPicture ? "音の切り替えは「仕上がりを確認」で試聴できます。" : "\(session.cuts.count) カット　独立した音声 \(session.soundChannels.count) 本")
                .foregroundStyle(Ink.dim).font(.system(size:11))
        }
    }

    private func align(_ point:Multicam.SyncPoint) {
        var ok = false
        change { ok = $0.align(to:point) }
        notice = !ok ? "すべての素材で基準点を取得できません。" : (point == .recording ? "日時はファイルの作成日時の場合があります。同期結果を確認してください。" : "共通区間と各カメラの映像を確認してください。")
    }
    private func alignTimecodes() {
        player.pause(); notice = "素材のタイムコードを確認しています…"
        syncing = Task {
            var times = [Double](), missing = [String]()
            for (i,cam) in session.cameras.enumerated() {
                if let t = await CameraSync.clock(cam) { times.append(t) }
                else { missing.append(String(i+1)) }
                guard !Task.isCancelled else { return }
            }
            syncing = nil
            guard missing.isEmpty else {
                notice = "タイムコードを読めないカメラ（\(missing.joined(separator: "、")) 番）があり、変更していません。"
                return
            }
            change { $0.align(clock:times, wrap:true) }
            notice = "記録されたタイムコードを基準に、日付をまたぐ最短の差で合わせました。"
        }
    }

    private func sync() {
        player.pause(); notice = "録音を照合しています…"
        let snapshot = session
        syncing = Task {
            let result = await CameraSync.analyze(snapshot)
            guard !Task.isCancelled else { return }
            syncing = nil
            change { group in
                for (i, m) in result { group.align(i, frames: m.offset) }
            }
            let missing = session.cameras.indices.dropFirst().filter { result[$0] == nil }.map { String($0+1) }.joined(separator: "、")
            notice = missing.isEmpty ? "全カメラの録音が一致しました。ずれを確認してください。" : "\(missing) 番は同期位置を特定できず、変更していません。コマ数で調整できます。"
        }
    }
    private func commit() {
        guard editor.project.id == projectID else { notice = "編集先が変わりました。開き直してください。"; return }
        var ids = [UUID]()
        editor.edit("マルチカムで追加") { ids = session.place(in: &$0, at: at) }
        guard let first = ids.first else { notice = "配置できません。元の動画と共通区間を確認してください。"; return }
        player.pause(); editor.selection = [first]; editor.playback.seek(at)
        editor.toast = "\(ids.count) カットを追加しました"; dismiss()
    }
}
