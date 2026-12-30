import AppKit
import SwiftUI
import KomaCore
import KomaRender
import UniformTypeIdentifiers

/// 最初の画面は従来のまま、用途ごとに詳しい操作を検索できる。
enum EditTool: String, Identifiable, CaseIterable {
    case sequence, precision
    case review, sharedBin
    case shots
    case layout
    case dialogue
    case dub
    case mask, layers
    case stage
    case vectors
    case grade
    case grid
    case chart
    case patch
    case rides
    case aaf
    case wave
    case midi
    case arrange
    case units
    case spectrum
    case series
    case queue
    case audit
    case reconnect, offload
    case mediaLog
    case proxy
    case ingest
    case credentials
    case broadcast
    case capture
    case consolidate
    case replacement
    case team
    case roto
    case typography
    case retime
    case trim, attributes
    case keyboard
    case reel
    case keyer
    case flow
    case controls
    case portrait
    case matchmove
    case pins
    case paint
    case lens, bus
    case cinema, frame, script, changes, adr, aces, monitor, raw, spatial, remote, agent
    case handoff, captions, markers
    var id: String { rawValue }
    enum Area: String, CaseIterable {
        case edit = "構成・編集", image = "合成・色", audio = "音・字幕", share = "共有・納品"
    }
    var info: (area:Area, title:String, icon:String, keywords:String) {
        switch self {
        case .sequence: (.edit,"シーケンスと複合","square.stack.3d.up","ネスト 章 タイムライン 入れ子 展開 複合クリップ")
        case .precision: (.edit,"カットとテイク","scissors","スライド スリップ ロール J L 3点 4点 上書き 挿入 サブクリップ マッチフレーム")
        case .review: (.share,"コメントと版の比較","text.bubble","共有 レビュー 返信 解決 タイムライン 差分")
        case .sharedBin: (.share,"共有ビン","folder.badge.person.crop","共有素材 ライブラリ 共同編集 ロック")
        case .shots: (.edit,"シーンと自動構図","viewfinder","シーン検出 カット 追尾 縦横 オートリフレーム 顔")
        case .layout: (.edit,"マルチ画面","rectangle.split.2x2","画面分割 小窓 PIP レイアウト コラージュ 同時再生")
        case .dialogue: (.edit,"文字から編集","text.word.spacing","文字起こし つなぎ語 無音 間 カット 発話 話者 フィラー 抜粋")
        case .dub: (.audio,"吹き替えと読み上げ","waveform.and.person.filled","言語 字幕 ナレーション 合成音声 TTS 読み上げ")
        case .mask: (.image,"マスクと追跡","viewfinder.circle","被写体 切り抜き モザイク ぼかし 補完 除去 修復 トラッキング ロトスコープ")
        case .layers: (.image,"レイヤーとモーション","square.3.layers.3d","親子 マット アルファ 角 四隅 遠近変形 式 キーフレーム ブラー リピーター エクスプレッション")
        case .stage: (.image,"3D スタジオ","cube.transparent","GLB glTF USDZ OBJ STL PLY 立体文字 材質 テクスチャ メッシュ 影 照明 被写界深度 粒子 パーティクル")
        case .vectors: (.image,"曲線とベクター図形","scribble.variable","SVG パス モーション 文字 破線 曲線 ペン トリミング アニメーション")
        case .grade: (.image,"カラーノード","circle.hexagongrid","色補正 カラーグレーディング ホイール カーブ 色域 ウィンドウ 動画 LUT OCIO ACES CDL CUBE Log ノード 波形")
        case .grid: (.image,"カットの色合わせ","rectangle.grid.3x2","グリッド 比較 色見本 マッチ 自動カラー クリップ 一覧 参照")
        case .chart: (.image,"チャート補正","square.grid.3x3.fill","色見本 カラーチャート キャリブレーション 補正 RGB 色合わせ")
        case .patch: (.audio,"音の位置と配線","cable.connector","音声 ステレオ 左右 トラック チャンネル 選択 切り替え 極性 サンプル 同期 速度 音程 パッチ")
        case .rides: (.audio,"カーブ・音質","slider.horizontal.3","フェーダー ラッチ 残響 ゲート ディレイ リミッター リバーブ パン ミキサー オートメーション")
        case .aaf: (.share,"音響編集への受け渡し","waveform.badge.plus","オーディオ AAF Pro Tools ステム PCM サンプル 音声")
        case .wave: (.audio,"WAV・サラウンド","speaker.wave.3","音響 5.1 7.1 マルチチャンネル BWF RF64 ステム 24bit 波形")
        case .midi: (.audio,"MIDI・ピアノロール","pianokeys","作曲 音楽 楽器 BPM テンポ 拍子 キーボード MIDI 入力 ノート 量子化 クオンタイズ")
        case .arrange: (.audio,"曲の尺を合わせる","waveform.path","BGM 音楽 曲頭 曲尾 リミックス Remix 拍 長さ 調整 ループ")
        case .units: (.audio,"Audio Units","waveform.path.ecg","AU エフェクト 音質 ピッチ リバーブ プラグイン")
        case .spectrum: (.audio,"音の修復","waveform.and.magnifyingglass","ノイズ 雑音 ハム スペクトル スペクトログラム 周波数 倍音")
        case .series: (.share,"画像連番","square.stack.3d.down.right","連番 読込 書き出し TIFF PNG EXR アルファ 透過")
        case .queue: (.share,"納品とキュー","square.stack.3d.up.fill","待ち行列 書き出し 共有 分散 MXF DNxHR ProRes HEVC WebM AV1 HLS MP3 字幕 透過 タイムコード ロゴ 透かし 予約")
        case .audit: (.share,"品質検査","checkmark.seal","QC クリッピング ラウドネス 黒 静止 字幕 無音 白 検査 チェック 再生時間")
        case .reconnect: (.edit,"素材の再接続","link","オフライン 移動 リリンク SHA-256 照合 素材切れ relink")
        case .offload: (.share,"カードの複製と照合","sdcard","バックアップ 2か所 チェックサム SHA-256 取り込み コピー offload")
        case .mediaLog: (.edit,"素材台帳","list.bullet.rectangle","タグ 星 スマート分類 メタデータ 検索 CSV ALE ロギング テイク 区間 サブクリップ Smart Bin")
        case .proxy: (.edit,"プロキシ管理","bolt.horizontal.circle","軽量化 保存先 自動 透かし 代理 外部 Offline Proxy")
        case .ingest: (.edit,"素材の変換と字幕抽出","film.stack","MXF AVI MKV WebM TS 音声 マルチ 字幕 SCC MCC 変換 取り込み FFmpeg")
        case .credentials: (.share,"コンテンツ認証情報","checkmark.seal","C2PA 署名 検証 証明書 来歴 Content Credentials")
        case .broadcast: (.audio,"放送字幕・CC1","captions.bubble.fill","SCC CEA-608 closed captions pop on 字幕 MOV 放送")
        case .capture: (.edit,"画面・カメラ収録","record.circle","マイク 録音 会議 画面 録画 カメラ Webカメラ 共同 収録 同期 インタビュー 対談 収録室")
        case .consolidate: (.share,"使用区間を集める","scissors","素材 整理 余白 保存 ハンドル メディア管理 トリム アーカイブ consolidate")
        case .replacement: (.edit,"レンダーして置換","square.stack.3d.up.fill","固定映像 キャッシュ 中間レンダー プリレンダー 復元 解除 ProRes render replace")
        case .team: (.share,"共同編集","person.2.fill","チーム 共有 排他 ロック 共同制作 メッセージ 履歴 team checkout")
        case .roto: (.image,"切り抜きと修復","paintbrush.pointed","不要物 消去 背景 補完 マスク 手描き 白黒 マット ロト ブラシ rotoscope fill object repair matte")
        case .typography: (.image,"文字の動きと書式","textformat.size","タイポグラフィ アニメーション 可変フォント 字間 行 3D 文字 タイトル グラフィックス テロップ")
        case .retime: (.edit,"時間カーブと逆再生","point.topleft.down.to.point.bottomright.curvepath","速度 早送り スロー フリーズ リプレイ ボーメラン 逆再生 音付き タイムリマップ タイムワープ 変速 緩急")
        case .trim: (.edit,"複数点トリム","slider.horizontal.below.rectangle","同期 ロール リップル タイミング 境界 スリップ スライド トリム Shift T")
        case .attributes: (.edit,"属性を選んで貼り付け","doc.on.clipboard","同期 見た目 ペースト 効果 属性 まとめて コピー motion 音量")
        case .keyboard: (.edit,"キー割り当て","keyboard","キーボード ショートカット 配列 J K L 再生 早送り カスタム キー操作")
        case .reel: (.edit,"素材テープと配置","film.stack","ソーステープ 素材 下見 連続 書き込み 3点 4点 挿入 上書き ソースパッチ Source Tape stringout")
        case .keyer: (.image,"キーイングと色かぶり","eyedropper.halffull","クロマキー ルミナンスキー ルマキー 透過 キーイング 緑 青 グリーンバック スピル マット 背景差分 サンプル clean plate keyer chroma")
        case .flow: (.image,"合成ノード","point.3.connected.trianglepath.dotted","グラフ レイヤー コンポジット Fusion ノード 接続 分岐 合成 マット 影 変位 Warp Merge Keyer")
        case .controls: (.image,"プロパティをリンク","point.3.connected.trianglepath.dotted","エクスプレッション ピックウィップ 連動 スライダー 音からキー 複合 差し替え 強さ react audio keyframe controller essential override")
        case .portrait: (.image,"顔と視線","face.dashed","インタビュー 目線 視線補正 顔追跡 隠す 目隠し モザイク retouch eye contact face blur privacy")
        case .matchmove: (.image,"3D カメラ追跡","camera.metering.matrix","視差 空間 カメラトラッカー 特徴点 点群 3D camera solve matchmove sfm gltf")
        case .pins: (.image,"ピンと格子","point.3.connected.trianglepath.dotted","パペット ピン メッシュ ワープ 変形 人形 pin mesh warp puppet lattice grid deform アニメーション")
        case .paint: (.image,"ペイントとスタンプ","paintbrush.pointed","塗る ブラシ 消しゴム 補修 複製 スタンプ で描く 筆圧 paint retouch stamp clone brush write on")
        case .bus: (.audio,"サブミックスと音量推移","waveform.path","配線 バス 送る センド サブミックス ラウドネス メーター LUFS マスター ステム Fairlight bus send")
        case .lens: (.image,"レンズ補正","camera.aperture","ゆがみ 歪み 魚眼 広角 レンズ 光軸 樽糸巻き 直線 色収差 lens optics distortion chromatic fisheye")
        case .cinema: (.share,"映画館・配信のマスター","film","DCP IMF 映画館 上映 デジタルシネマ JPEG 2000 XYZ 配信 マスター SMPTE フラット スコープ")
        case .frame: (.edit,"画面とレンズの設定","aspectratio","DCI 4K 2K UHD 23.976 24 コマ数 解像度 アナモルフィック スクイーズ 2.39 1.85 シネスコ ビスタ 目安")
        case .script: (.edit,"脚本とテイク","text.book.closed","台本 シナリオ ScriptSync Fountain Final Draft FDX 台詞 セリフ テイク 照合 シーン")
        case .changes: (.share,"変更リスト","arrow.left.arrow.right.square","チェンジリスト change list conform 差分 版 音響 VFX ネガ編集 フィート EDL CSV")
        case .adr: (.audio,"アフレコ","waveform.badge.mic","ADR 吹き替え 録り直し 台詞 ストリーマー ビープ キュー テイク 声優")
        case .aces: (.image,"作品の色管理","circle.lefthalf.filled.righthalf.striped.horizontal","ACES OCIO Log カメラ 色空間 LogC S-Log3 V-Log C-Log Apple Log HDR SDR P3")
        case .monitor: (.image,"外部モニター","display.2","全画面 出力 HDR EDR PQ HLG P3 2 画面 プレビュー 試写 ディスプレイ")
        case .raw: (.edit,"カメラ RAW の現像","camera.filters","CinemaDNG DNG R3D RED ARRIRAW ARRI ARRICORE BRAW 現像 デベイヤー")
        case .remote: (.edit,"iPad コントローラ","ipad.landscape","リモート 遠隔 操作 ジョグ ホイール フェーダー タブレット コントロールパネル QR ペアリング")
        case .agent: (.edit,"AI エージェント","terminal","CLI コマンド 自動化 Claude Code Codex MCP スクリプト エージェント ターミナル 操作")
        case .spatial: (.audio,"立体音響","move.3d","Atmos アトモス ADM BWF オブジェクト ベッド 7.1.2 天井 イマーシブ 定位")
        case .handoff: (.share,"編集データの交換","arrow.left.arrow.right","XML Final Cut FCPXML OTIO EDL プロジェクト 変換")
        case .captions: (.audio,"字幕と言語","captions.bubble","SRT WebVTT TTML iTT Avid DS SubCap 字幕 スタイル 話者")
        case .markers: (.edit,"タイムコードと章","flag","CSV 概要欄 発言録 自動チャプター しおり 目次 ジャンプ マーカー")
        }
    }
    @MainActor @ViewBuilder var body: some View {
        switch self {
        case .sequence: SequenceTool()
        case .precision: PrecisionTool()
        case .review: ReviewTool()
        case .sharedBin: SharedBinTool()
        case .shots: ShotTool()
        case .layout: LayoutTool()
        case .dialogue: PaperTool()
        case .dub: DubbingTool()
        case .mask: LayerTool()
        case .layers: LayerTool(.layers)
        case .stage: StageTool()
        case .vectors: VectorTool()
        case .grade: ColorTool()
        case .grid: ShotGridTool()
        case .chart: ChartTool()
        case .patch: PatchTool()
        case .rides: MixTool()
        case .aaf: AudioArchiveTool()
        case .wave: WaveTool()
        case .midi: MidiTool()
        case .arrange: ArrangeTool()
        case .units: UnitTool()
        case .spectrum: SpectrumTool()
        case .series: ImageSeriesTool()
        case .queue: QueueTool()
        case .audit: AuditTool()
        case .reconnect: LinkTool()
        case .offload: OffloadTool()
        case .mediaLog: MediaDesk()
        case .proxy: ProxyTool()
        case .ingest: IngestTool()
        case .credentials: CredentialTool()
        case .broadcast: BroadcastCaptionTool()
        case .capture: CaptureTool()
        case .consolidate: ConsolidateTool()
        case .replacement: ReplacementTool()
        case .team: TeamTool()
        case .roto: PlateTool()
        case .typography: TypographyTool()
        case .retime: TimeMapTool()
        case .trim: TrimTool()
        case .attributes: AttributeTool()
        case .keyboard: KeyboardTool()
        case .reel: SourceTapeTool()
        case .keyer: KeyerTool()
        case .flow: CompositeTool()
        case .controls: ControllerTool()
        case .portrait: PortraitTool()
        case .matchmove: SurveyTool()
        case .pins: PinTool()
        case .paint: PaintTool()
        case .bus: BusTool()
        case .lens: LensTool()
        case .cinema: CinemaTool()
        case .frame: FrameTool()
        case .script: ScriptTool()
        case .changes: ChangeTool()
        case .adr: VoiceTool()
        case .aces: FlowTool()
        case .monitor: MonitorTool()
        case .remote: RemoteTool()
        case .agent: AgentTool()
        case .raw: RawTool()
        case .spatial: SpatialTool()
        case .handoff: HandoffTool()
        case .captions: CaptionTool()
        case .markers: MarkerTool()
        }
    }
}
extension Editor {
    func tools(_ tool: EditTool? = nil,reel:[UUID]? = nil) {
        guard !narrator.isBusy, busy == nil, sheet == nil else { return }
        playback.pause();source?.pause();reelIDs = reel
        sheet = .tools(tool)
    }
    @discardableResult func apply(_ label:String, _ run: (inout Project) throws -> Void) throws -> Bool {
        var copy = project
        try run(&copy)
        if copy == project { return false }
        edit(label) { $0 = copy }
        return true
    }
}

@MainActor @Observable final class ToolDraft {
    var dirty = false
    var caution = false
    var label = "編集内容"
    private var next:(() -> Void)?
    func proceed(_ action:@escaping ()->Void) {
        if dirty { next = action; caution = true }
        else { action() }
    }
    func discard() {
        dirty = false
        let act = next;next = nil
        act?()
    }
}

struct ToolsWindow: View {
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ToolDraft()
    @State private var selected: EditTool
    @AppStorage("starredEditTools") private var favorites = ""
    @AppStorage("recentEditTools") private var history = ""
    @State private var targetVersion = 0
    @State private var expanded = false
    @AppStorage("lastEditTool") private var recent = ""
    private let focusSearch: Bool
    init(_ tool: EditTool?) {
        _selected = State(initialValue:tool ?? EditTool(rawValue:UserDefaults.standard.string(forKey:"lastEditTool") ?? "") ?? .sequence)
        focusSearch = tool == nil
    }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Label("制作ツール", systemImage:"square.grid.2x2").font(.system(size:15,weight:.semibold))
                Text("⌘K").font(.system(size:11,weight:.medium)).foregroundStyle(Ink.dim)
                IconButton(symbol:expanded ? "arrow.down.right.and.arrow.up.left":"arrow.up.left.and.arrow.down.right",name:expanded ? "標準の幅に戻す":"ツールを広く表示") { expanded.toggle() }
                Spacer()
                Text(editor.isOpen ? editor.project.name : "").lineLimit(1).foregroundStyle(Ink.dim)
                IconButton(symbol:"questionmark.circle", name:"ユーザーガイド") { GuideWindow.shared.show() }
                Button("閉じる") { draft.proceed { dismiss() } }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton()).disabled(editor.capture.busy)
            }.padding(.horizontal,16).frame(height:48).background(Ink.panel)
            Divider()
            HStack(spacing:0) {
                if !expanded {
                    ToolNavigator(selected:selected,hasProject:editor.isOpen,focus:focusSearch,favorites:$favorites,history:$history,choose:change)
                        .disabled(editor.capture.busy)
                    Divider()
                }
                VStack(alignment:.leading,spacing:14) {
                    HStack(spacing:10) {
                        Text(selected.info.title).font(.system(size:18,weight:.bold)).lineLimit(1).minimumScaleFactor(0.87)
                        let highlighted = ToolNavigator.codes(favorites).contains(selected)
                        Button { favorites = ToolNavigator.toggle(selected,in:favorites) } label:{
                            Image(systemName:highlighted ? "star.fill":"star").foregroundStyle(highlighted ? Ink.warn:Ink.dim)
                        }.buttonStyle(.plain).help(highlighted ? "お気に入りから外す":"お気に入りに追加")
                        if draft.dirty { Text("未反映").font(.caption).foregroundStyle(Ink.warn) }
                        Spacer(minLength:4)
                        if let kind = selected.targetKind {
                            ToolTarget(kind:kind) { targetVersion += 1 }
                        }
                    }
                    selected.body.id(selected.rawValue+"-"+String(targetVersion))
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).padding(20)
            }
        }
        .font(.system(size:13)).foregroundStyle(Ink.text).background(Ink.canvas)
        .frame(width:min(expanded ? 1440:970,(NSScreen.main?.visibleFrame.width ?? 1100)-64),height:min(expanded ? 1040:640,max(500,(NSScreen.main?.visibleFrame.height ?? 820)-108)))
        .onChange(of:selected,initial:true) {
            recent = selected.rawValue
            history = ToolNavigator.recent(selected,in:history)
        }
        .environment(draft)
        .interactiveDismissDisabled(draft.dirty || editor.capture.busy)
        .confirmationDialog("未反映の\(draft.label)を破棄しますか？",isPresented:$draft.caution) {
            Button("破棄して続ける",role:.destructive) { draft.discard() }
            Button("編集を続ける",role:.cancel) {}
        }
    }
    private func change(_ tool:EditTool) {
        guard !editor.capture.busy else { return }
        if tool != selected { draft.proceed { draft.dirty = false;selected = tool } }
    }
}

struct ToolBlock<Content:View>: View {
    let title:String
    @ViewBuilder let content: () -> Content
    init(_ title:String,@ViewBuilder content:@escaping () -> Content) { self.title = title; self.content = content }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if !title.isEmpty { Text(title).font(.system(size:13,weight:.semibold)) }
            content()
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading).background(Ink.panel,in:RoundedRectangle(cornerRadius:9))
    }
}
struct ToolHint: View {
    var value: String
    var warning: Bool
    init(_ value:String,warning:Bool = false) { self.value = value; self.warning = warning }
    var body: some View {
        Text(value).font(.system(size:12)).lineSpacing(3).foregroundStyle(warning ? Ink.warn : Ink.dim)
                .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
        .frame(height:value.isEmpty ? 0 : nil).accessibilityHidden(value.isEmpty)
    }
}
@MainActor enum ToolFile {
    static func choose(_ extensions:[String],message:String = "") -> URL? {
        let p = NSOpenPanel()
        p.message = message
        p.allowedContentTypes = extensions.map { UTType(filenameExtension:$0) ?? .data }
        return p.ask()
    }
    static func destination(_ name:String,_ ext:String) -> URL? {
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension:ext) ?? .data]
        p.nameFieldStringValue = name.replacingOccurrences(of:"/",with:"-") + "." + ext
        return p.ask()
    }
    static func save(_ data: Data,_ name:String,_ ext:String) throws -> String? {
        guard let url = destination(name,ext) else { return nil }
        try ExchangeFiles.write(data,to:url,extension:ext,replace:true)
        return "「\(url.lastPathComponent)」を保存しました。"
    }
}
