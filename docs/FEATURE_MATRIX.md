# Koma 3.3 の機能比較と残る差

2026 年 12 月 30 日。Koma 2 の[初回調査](PRODUCT_RESEARCH.md)に続き、各社が公開している操作・受け渡し・仕上げ工程から **61 項目** を選び、Koma の実装と照合した。比較対象には旧版のリリースノート、有料オプションや上位版での機能を含む。製品をまたいで同じ操作を扱う行もある。全製品の機能総数や優劣を表す件数には使えない。

**拡張 27 件、新規 17 件、一部 17 件**。新規は Koma 2 にない作業手順、拡張は既存手順を広げたもの、一部は比較した工程に未実装の主要部分や手動の代替が残るもの。各行の制約も併せて確認する。独自エンジン・AI の精度の同等性や専用ファイルの完全互換は確認していない。

**表の使い方**　項目名で各社の資料を開ける。章番号は[日本語ガイド](USER_GUIDE.md)とアプリ内ヘルプで共通。制作ツールは Command + K で検索する。関連テストへのリンクは機能の一部分を検証するコード。実行条件、実測値、未検証の範囲は[性能と検証記録](PERFORMANCE_3.md)にまとめた。

## 先に把握したい制限

- **共同制作**　共有ディスクで章ごとに編集権を管理する。クラウド上の同時編集、内蔵の会議機能、NEXIS 専用の連携は備えていない。
- **受け渡し**　カットと素材参照、内蔵 PCM の音声、字幕が中心。各社のプロジェクトや固有のエフェクトを往復する場合は、確認用の完成映像も渡す。
- **色と立体**　OCIO の LUT 変換、HDR の入力と納品、モデルの対応部分を扱う。作品単位の ACES 管理と外部画面への HDR 表示を備えるが、DeckLink などの専用出力カードには対応しない。任意のシェーダーやリグを再現する用途には制約がある。
- **音**　プロジェクトの通常ミックスと、個別 WAV を納品するためのステレオ 16 バスは別系統。オブジェクト音響は ADM BWF で渡せるが、Atmos の最終マスターと高度な多チャンネル配線には専用の仕上げ環境が必要。
- **自動処理**　自動構図、話者の候補、追跡、視線補正、章名などの結果は人が確認する。声や口元の再生成は含まない。

## Adobe Premiere Pro

| No. | 公式資料と比較した工程 | Koma 2 からの変更 | Koma 3 の操作と制約 | ガイド | 関連テスト |
| ---: | --- | --- | --- | ---: | --- |
| 1 | [軽量素材の設定と識別](https://helpx.adobe.com/premiere/desktop/organize-media/ingest-proxy-workflow/create-proxies.html) | 拡張 | 長辺・H.264 / ProRes Proxy / LT・保存先を指定。透かし、音の複製、読み込み時の自動作成。 | 26 | [PreviewFiles](../Tests/KomaRenderTests/PreviewFilesTests.swift) |
| 2 | [複数カメラの同期](https://helpx.adobe.com/premiere/desktop/edit-projects/set-up-multi-camera-sequences-for-editing/create-a-multi-camera-source-sequence.html) | 拡張 | 音、イン点・アウト点、撮影日時、埋め込みタイムコード。ファイル日時は目安。 | 6 | [MulticamFlex](../Tests/KomaRenderTests/MulticamFlexTests.swift) |
| 3 | [字幕の翻訳とスタイル](https://helpx.adobe.com/premiere-pro/using/translate-captions.html) | 拡張 | 元のタイミングを保って言語トラックを複製。対応言語は Mac の翻訳機能に依存。 | 32 | [TimedText](../Tests/KomaCoreTests/TimedTextTests.swift) |
| 4 | [焼き込み・別ファイル・選択字幕](https://helpx.adobe.com/premiere/desktop/render-and-export/export-files/export-caption-tracks.html) | 拡張 | 書き出し設定で切り替え。選択字幕は対応コンテナと FFmpeg が必要。 | 32 | [DeliveryFormat](../Tests/KomaRenderTests/DeliveryFormatTests.swift) |
| 5 | [カット一覧と自動色合わせ](https://helpx.adobe.com/premiere/desktop/correct-color/color-mode-fundamentals/color-mode-basics.html) | 拡張 | グリッドで基準画を選び、一括補正。6×4 の色票から補正を計算。 | 41 | [ShotGallery](../Tests/KomaRenderTests/ShotGalleryTests.swift) |
| 6 | [CMX 3600 EDL](https://helpx.adobe.com/premiere/desktop/render-and-export/export-files/export-a-project-as-an-edl-file.html) | 新規 | 主映像のカットを交換。1〜999 件、24 時間未満。レイヤーや固有の効果は対象外。 | 46 | [Interchange](../Tests/KomaCoreTests/InterchangeTests.swift) |
| 7 | [精密トリム](https://helpx.adobe.com/premiere/desktop/edit-projects/trim-clips/edit-in-trim-mode.html) | 拡張 | 直前・直後の比較、複数点選択、ロール・リップル・スリップ・スライド、同期操作と試写。 | 29 | [LinkedTrim](../Tests/KomaCoreTests/LinkedTrimTests.swift) |
| 8 | [話数を分けた共同制作](https://helpx.adobe.com/premiere/desktop/collaborate-with-others/collaborate-using-productions/about-productions.html) | 一部 | シーケンス単位の貸し出しと返却、共通ビン、版の照合。Productions のファイルは開けない。 | 45 | [TeamSpace](../Tests/KomaRenderTests/TeamSpaceTests.swift) |
| 9 | [背景色の選択と色かぶり](https://helpx.adobe.com/premiere/desktop/add-video-effects/effects-and-transitions-library/apply-and-customize-chromakey-using-the-ultra-key-effect.html) | 拡張 | 画面からの複数色採取、しきい値、マット、境界処理、色かぶりとキーの時間変化。 | 34 | [ScreenKeyer](../Tests/KomaRenderTests/ScreenKeyerTests.swift) |
| 10 | [ミキサーからバスへの送り](https://helpx.adobe.com/au/premiere-pro/using/advanced-mixing.html) | 一部 | 役割からステレオバスへ、前段から後段へ送って WAV に出す。動画の通常ミックスは独立。 | 43 | [BusDelivery](../Tests/KomaRenderTests/BusDeliveryTests.swift) |

## Adobe After Effects

| No. | 公式資料と比較した工程 | Koma 2 からの変更 | Koma 3 の操作と制約 | ガイド | 関連テスト |
| ---: | --- | --- | --- | ---: | --- |
| 11 | [動く対象の切り抜き](https://helpx.adobe.com/after-effects/using/object-matte.html) | 新規 | 被写体マスク、前後追跡と手描き修正。隠れや交差では手直しが必要。 | 33 | [Plate](../Tests/KomaRenderTests/PlateTests.swift) |
| 12 | [不要物の除去](https://helpx.adobe.com/pl/after-effects/using/content-aware-fill.html) | 一部 | 前後のフレームと背景画像で補完。隠れたままの背景や大きな視差には参照素材が必要。 | 33 | [Plate](../Tests/KomaRenderTests/PlateTests.swift) |
| 13 | [3D レンダラーと材質](https://helpx.adobe.com/after-effects/desktop/work-with-3d-composition/advanced-3d-renderer/advanced-3d-renderer.html) | 拡張 | Metal 描画、GLB / glTF、骨格・モーフ、光、影、被写界深度。独自材質や交差する半透明面には差がある。 | 39 | [ModelMotion](../Tests/KomaRenderTests/ModelMotionTests.swift) |
| 14 | [OCIO と ACES](https://helpx.adobe.com/after-effects/using/opencolorio-aces-color-management.html) | 一部 | 素材を ACEScct にそろえて色を整え、SDR・P3・HDR に出し分ける。変換は格子の表で行う。CDL 読込、CC 出力。 | 52 | [ColorGraph](../Tests/KomaRenderTests/ColorGraphTests.swift) |
| 15 | [書き出しと来歴](https://helpx.adobe.com/after-effects/desktop/render-and-export/export-with-content-credentials/export-videos-with-content-credentials.html) | 一部 | キューと完成後の C2PA 署名・検証を分離。本人の証明書と鍵が必要。外部情報・失効のオンライン取得はしない。 | 49 | [Credential](../Tests/KomaRenderTests/CredentialTests.swift) |
| 16 | [キーの境界とマットの調整](https://helpx.adobe.com/after-effects/using/keying-effects.html) | 拡張 | 白黒の締め、縮小、ぼかし、点ノイズ除去、色かぶりの確認。Keylight の設定ファイルは扱わない。 | 34 | [ScreenKeyer](../Tests/KomaRenderTests/ScreenKeyerTests.swift) |
| 17 | [プリコンポーズと事前レンダー](https://helpx.adobe.com/ro/after-effects/using/precomposing-nesting-pre-rendering.html) | 新規 | 複合を共有して中身を更新、独立展開、映像を ProRes に固定して解除。音は編集可能。 | 28 | [RenderReplacement](../Tests/KomaRenderTests/RenderReplacementTests.swift) |
| 18 | [プロパティ同士の連動](https://helpx.adobe.com/after-effects/desktop/work-with-expressions/expression-basics/expression-basics.html) | 新規 | 端子を結ぶ操作、数式、公開スライダーと使用箇所ごとの上書き。数式は Koma の対応範囲。 | 36 | [Control](../Tests/KomaRenderTests/ControlTests.swift) |
| 19 | [使用素材をまとめる](https://helpx.adobe.com/ro/after-effects/using/footage-items.html) | 一部 | シーケンスとテイクから使用区間を余白付きで収集。切出し困難な素材は全体を残す。 | 46 | [Consolidation](../Tests/KomaRenderTests/ConsolidationTests.swift) |

## Apple Final Cut Pro

| No. | 公式資料と比較した工程 | Koma 2 からの変更 | Koma 3 の操作と制約 | ガイド | 関連テスト |
| ---: | --- | --- | --- | ---: | --- |
| 20 | [プロキシと編集用変換](https://support.apple.com/en-sg/guide/final-cut-pro/verb8e5f6fd/mac) | 拡張 | 代理映像の作成・外部ファイル接続、ProRes などへの変換と原本の再接続。 | 26 | [InputMedia](../Tests/KomaRenderTests/InputMediaTests.swift) |
| 21 | [マルチカムの音の選択](https://support.apple.com/en-gb/guide/final-cut-pro/ver23c76d65/mac) | 拡張 | 音を 1 台に固定、ほかの音を追加、映像選択に追従、消音。 | 6 | [MulticamFlex](../Tests/KomaRenderTests/MulticamFlexTests.swift) |
| 22 | [動く面に映像を合成](https://support.apple.com/en-ie/guide/final-cut-pro/ver2a942843b/12.4/mac/26.6) | 新規 | 四隅を合わせた遠近変形、追跡、親子付けとマット。平面や遮蔽の状態に依存。 | 33 | [Planar](../Tests/KomaRenderTests/PlanarTests.swift) |
| 23 | [部分的な色補正](https://support.apple.com/en-jo/guide/final-cut-pro/verca9e937d/mac) | 拡張 | ホイール、カーブ、色域、追跡する範囲指定と分岐・合流。 | 41 | [ColorGraph](../Tests/KomaRenderTests/ColorGraphTests.swift) |
| 24 | [ロール別の納品](https://support.apple.com/en-bw/guide/final-cut-pro/verb71cbcbe/mac) | 拡張 | 撮影音・声・BGM・効果音をステムや複数チャンネルの WAV に出力。役割は 4 種類。 | 46 | [Wave](../Tests/KomaRenderTests/WaveTests.swift) |
| 25 | [Final Cut XML](https://support.apple.com/en-ca/guide/final-cut-pro/verdbd66ae/mac) | 新規 | FCPXML 1.10 でカットと素材参照を交換。独自効果やすべてのライブラリ情報は引き継がない。 | 46 | [Interchange](../Tests/KomaCoreTests/InterchangeTests.swift) |
| 26 | [条件に合う素材を自動分類](https://support.apple.com/en-ca/guide/final-cut-pro/ver2833eb5b/mac) | 新規 | 評価、採否、ラベル、素材種別やキーワードの条件を保存し、素材の追加や変更を反映。 | 25 | [Logging](../Tests/KomaCoreTests/LoggingTests.swift) |
| 27 | [主映像に接続するクリップ](https://support.apple.com/en-ke/guide/final-cut-pro/ver7a77ef9e/mac) | 拡張 | 主映像上の接続位置を指定、時刻を固定、複合化。トラック単位の同期も選べる。 | 29 | [LinkedTrim](../Tests/KomaCoreTests/LinkedTrimTests.swift) |
| 28 | [エフェクトや属性を選んで転写](https://support.apple.com/en-gb/guide/final-cut-pro/ver3029fc422/mac) | 拡張 | 見た目・動き・音・キーフレームなどをまとめて選択し、対象を絞って反映。 | 29 | [AttributeTransfer](../Tests/KomaCoreTests/AttributeTransferTests.swift) |
| 29 | [クロマキーとルミナンスキー](https://support.apple.com/en-bw/guide/final-cut-pro/ver40b0069e/mac) | 拡張 | 色域・スクリーン・輝度・背景差分を選択。白黒のマットも確認できる。 | 34 | [ScreenKeyer](../Tests/KomaRenderTests/ScreenKeyerTests.swift) |
| 30 | [音量・効果の時間変化](https://support.apple.com/en-bw/guide/final-cut-pro/ver717f5914/mac) | 拡張 | クリップの音量キー、役割ごとの音量・左右・効果送りを記録。AU の全パラメーター自動化は未対応。 | 42 | [Automation](../Tests/KomaRenderTests/AutomationTests.swift) |

## Avid Media Composer

| No. | 公式資料と比較した工程 | Koma 2 からの変更 | Koma 3 の操作と制約 | ガイド | 関連テスト |
| ---: | --- | --- | --- | ---: | --- |
| 31 | [共有ビンとロック](https://resources.avid.com/SupportFiles/attach/Media_Composer/2026/2026.8/Media_Composer_v2026.8_What's_New.pdf) | 新規 | 共有フォルダーで編集権を取得。別の人は確定済みの版を読める。NEXIS 専用連携は未対応。 | 25 | [SharedWork](../Tests/KomaCoreTests/SharedWorkTests.swift) |
| 32 | [文字起こしから SubCap へ](https://www.avid.com/resource-center/avid-media-composer-launches-new-features-202410) | 新規 | 文字起こしと字幕編集から Avid DS テキストを入出力。タイムコードは非ドロップフレーム。 | 32 | [BusDelivery](../Tests/KomaRenderTests/BusDeliveryTests.swift) |
| 33 | [二次色補正](https://www.avid.com/products/media-composer-symphony-option) | 拡張 | 色と形で領域を指定。複数ノードに分けて肌や空を独立して調整。 | 41 | [ColorGraph](../Tests/KomaRenderTests/ColorGraphTests.swift) |
| 34 | [Pro Tools セッション](https://resources.avid.com/SupportFiles/attach/WhatsNew_MediaComposer_v22.12.pdf) | 一部 | 内蔵 PCM の音声 AAF、BWF、ADM BWF を提供。23.976 などの速度を保つ。ネイティブ PTX の生成・読込、プラグイン状態の移行は未対応。 | 46 | [AudioArchive](../Tests/KomaRenderTests/AudioArchiveTests.swift) |
| 35 | [録り直しと細かな音ずれ補正](https://www.avid.com/media-composer/comparison) | 拡張 | I / O 内の録音、テイク、48 kHz のサンプル単位の移動、トラックと左右の入力指定。 | 42 | [SoundDesign](../Tests/KomaRenderTests/SoundDesignTests.swift) |
| 36 | [変換・素材整理の並行作業](https://www.avid.com/media-composer/comparison) | 一部 | 納品の待ち行列、プロキシ、変換と使用範囲の収集。変換・収集のすべてを同じキューに統合していない。 | 48 | [RenderQueue](../Tests/KomaRenderTests/RenderQueueTests.swift) |
| 37 | [同期ロックと複数点のトリム](https://resources.avid.com/SupportFiles/attach/WhatsNew_MediaComposer_v8.5.pdf) | 拡張 | 行の同期と時刻固定、同時刻の編集点の一括選択。ロックされた行を保護。 | 29 | [LinkedTrim](../Tests/KomaCoreTests/LinkedTrimTests.swift) |
| 38 | [素材の任意列と絞り込み](https://resources.avid.com/SupportFiles/attach/WhatsNew_MediaComposer_v8.5.pdf) | 新規 | 素材ごとに最大 64 列、列名と値で検索、CSV 更新、ALE、使用箇所の表示。 | 25 | [Logging](../Tests/KomaCoreTests/LoggingTests.swift) |
| 39 | [キーとペイント・追跡](https://resources.avid.com/SupportFiles/attach/Media_Composer_Effects_and_CC_Guide_2024.x.pdf#page=210) | 拡張 | キー抽出、ペン、複製スタンプ、期間指定とマスク追従。各社独自エフェクトの互換性はない。 | 38 | [Paint](../Tests/KomaRenderTests/PaintTests.swift) |
| 40 | [高解像度素材に戻した放送納品](https://www.avid.com/media-composer/color-grading) | 一部 | 原本の探索と SHA-256 照合、DNxHR / MPEG-2 4:2:2 MXF。IMF App 2E を作成。AS-11 の適合保証はない。 | 48 | [DeliveryFormat](../Tests/KomaRenderTests/DeliveryFormatTests.swift) |

## Blackmagic Design DaVinci Resolve

| No. | 公式資料と比較した工程 | Koma 2 からの変更 | Koma 3 の操作と制約 | ガイド | 関連テスト |
| ---: | --- | --- | --- | ---: | --- |
| 41 | [カラーノードと HDR](https://www.blackmagicdesign.com/jp/products/davinciresolve/color) | 一部 | 分岐・合流、範囲追跡、HLG / PQ 納品。外部モニターに HDR を表示。スコープは SDR。校正した HDR 監視環境での照合は未実施。 | 41 | [Master](../Tests/KomaRenderTests/MasterTests.swift) |
| 42 | [動くマットをファイル化](https://www.blackmagicdesign.com/jp/products/davinciresolve/whatsnew) | 新規 | 修正したマスクを白黒または透明度付き ProRes で出力。再利用できる。 | 33 | [Plate](../Tests/KomaRenderTests/PlateTests.swift) |
| 43 | [最大 25 台のマルチカム](https://www.blackmagicdesign.com/jp/products/davinciresolve/edit) | 拡張 | 2〜25 台の映像を切り替える。25 台は構成上限。実際の切替操作は 4 台で検証。 | 6 | [MulticamFlex](../Tests/KomaRenderTests/MulticamFlexTests.swift) |
| 44 | [放送字幕と多形式の受け渡し](https://www.blackmagicdesign.com/jp/products/davinciresolve/edit) | 一部 | SRT / WebVTT / TTML / iTT、SCC・CC1、対応ストリームの抽出。IMF は作成のみで、読み込みは未対応。 | 32 | [BroadcastCaption](../Tests/KomaRenderTests/BroadcastCaptionTests.swift) |
| 45 | [タイムライン比較と共同編集](https://www.blackmagicdesign.com/jp/products/davinciresolve/edit) | 新規 | 章ごとの編集権、版、位置付きメッセージ、共有マーカーと差分。共有ディスクを利用。 | 45 | [TeamSpace](../Tests/KomaRenderTests/TeamSpaceTests.swift) |
| 46 | [レンダーキューと分担](https://www.blackmagicdesign.com/jp/products/davinciresolve/media) | 新規 | ローカル・共有キュー、再登録とジョブ単位の分担。同じ Mac の 2 プロセスで検証。途中の再実行はジョブ先頭から。 | 48 | [RenderQueue](../Tests/KomaRenderTests/RenderQueueTests.swift) |
| 47 | [トリムとソースの連続下見](https://www.blackmagicdesign.com/jp/products/davinciresolve/edit) | 拡張 | 素材テープで範囲を選び置き、挿入・上書き・長さ合わせ。複数点でトリム。 | 29 | [SourceReelRender](../Tests/KomaRenderTests/SourceReelRenderTests.swift) |
| 48 | [条件別・作品共通の素材棚](https://www.blackmagicdesign.com/jp/products/davinciresolve/media) | 新規 | スマート分類と共通ビンを保存し、検索結果のみ別の作品へ追加。外部素材は同一パスが必要。 | 25 | [SharedWork](../Tests/KomaCoreTests/SharedWorkTests.swift) |
| 49 | [ノードベースの合成](https://www.blackmagicdesign.com/products/davinciresolve/fusion) | 一部 | 33 種の処理、10 作例、分岐、マスク、出力選択と保存。Fusion の 3D ノード、スクリプト、プラグインは非互換。 | 35 | [CompositePass](../Tests/KomaRenderTests/CompositePassTests.swift) |
| 50 | [多チャンネルのバス](https://www.blackmagicdesign.com/jp/products/davinciresolve/fairlight) | 一部 | ステレオ 16 バスの納品と別系統の 5.1 / 7.1 WAV。オブジェクトは 32 個まで ADM BWF に出力。36 チャンネルのバスは未対応。 | 43 | [BusDelivery](../Tests/KomaRenderTests/BusDeliveryTests.swift) |
| 51 | [ラウドネス推移の表示](https://www.blackmagicdesign.com/jp/products/davinciresolve/fairlight) | 拡張 | 全編と短時間、True Peak、音量推移のグラフと CSV。グラフから時刻へ移動。 | 43 | [BusDelivery](../Tests/KomaRenderTests/BusDeliveryTests.swift) |

## Descript

| No. | 公式資料と比較した工程 | Koma 2 からの変更 | Koma 3 の操作と制約 | ガイド | 関連テスト |
| ---: | --- | --- | --- | ---: | --- |
| 52 | [遠隔の参加者別収録](https://www.descript.com/rooms) | 一部 | 各 Mac で収録して選んだテイクを共有・照合・同期。通話アプリと共有場所は別途必要。 | 27 | [SessionRoom](../Tests/KomaRenderTests/SessionRoomTests.swift) |
| 53 | [緑背景を使わない切り抜き](https://www.descript.com/features) | 新規 | 端末上で前景を抽出し、追跡とマスク補正で背景を交換。細い髪や高速な動きは要確認。 | 33 | [Plate](../Tests/KomaRenderTests/PlateTests.swift) |
| 54 | [声の修正と多言語化](https://www.descript.com/features) | 一部 | 翻訳、話者別のシステム音声、尺に合わせた吹き替え。本人の声の複製や口元の再生成は未対応。 | 32 | [SpeechRender](../Tests/KomaRenderTests/SpeechRenderTests.swift) |
| 55 | [シーン別のレイアウト](https://help.descript.com/getting-started/get-started-with-descript) | 拡張 | カット検出、自動構図、分割・小窓からシーケンスを作成。外部ストック素材の契約・検索は含まない。 | 30 | [ShotTools](../Tests/KomaRenderTests/ShotToolsTests.swift) |
| 56 | [別の編集環境で仕上げる](https://help.descript.com/export-and-share/timeline-exports) | 新規 | 映像は FCPXML / OTIO / EDL、音声は AAF で交換。各社の専用プロジェクト形式は対象外。 | 46 | [Interchange](../Tests/KomaCoreTests/InterchangeTests.swift) |
| 57 | [話者に合わせた自動切り替え](https://help.descript.com/visuals/automatic-multicam) | 新規 | 同期した別マイクの音を分析。複数人が同じマイクの場合は手動切替。 | 6 | [SpeakerSwitch](../Tests/KomaRenderTests/SpeakerSwitchTests.swift) |
| 58 | [視線の調整](https://www.descript.com/features) | 一部 | 顔追跡と瞳位置の小幅な補正。閉じた目や横顔は対象外。顔の再生成は行わない。 | 38 | [Portrait](../Tests/KomaRenderTests/PortraitTests.swift) |
| 59 | [音量の自動化](https://help.descript.com/effects-animations-transitions/volume-automation-and-keyframes) | 拡張 | 手動・タッチ・ラッチ・上書きとサンプル時刻の指定。書いた点を再編集。 | 42 | [Automation](../Tests/KomaRenderTests/AutomationTests.swift) |
| 60 | [配信向け音量と章の情報](https://help.descript.com/export-and-share/video-gif) | 拡張 | 目標 LUFS の設定、対応形式への章と字幕の記録、完成ファイルの再測定。 | 49 | [DeliveryFormat](../Tests/KomaRenderTests/DeliveryFormatTests.swift) |
| 61 | [文字から章と概要欄を作る](https://www.descript.com/features) | 一部 | 発言の間と話者から区切りを選び、見出しを編集して時刻付き概要欄と発言録を保存。自由文の要約生成は未対応。 | 31 | [BusDelivery](../Tests/KomaRenderTests/BusDeliveryTests.swift) |

## 映画の仕上げ（3.1 で追加）

上の 61 項目とは別に、映画の工程に必要な機能を追加した。件数には含めない。

| 工程 | Koma 3.1 の操作 | 残る制約 | ガイド | 関連テスト |
| --- | --- | --- | ---: | --- |
| 上映用の画面とコマ数 | DCI 2K / 4K、23.976・29.97・59.94、上映の枠、アナモルフィックの復元 | 作品ごとに 1 つのコマ数 | 50 | [FrameRate](../Tests/KomaCoreTests/FrameRateTests.swift) |
| カメラ RAW | CinemaDNG を現像。RED と ARRI は各社のツールを呼び出す | RED と ARRI は実素材で未確認。Blackmagic RAW などは未対応 | 51 | [SpatialRaw](../Tests/KomaRenderTests/SpatialRawTests.swift) |
| 作品の色管理 | 素材を ACEScct にそろえ、ACES 1.3 / 2.0 で SDR・P3・HDR に出し分ける | 変換は格子の表による近似 | 52 | [SpatialRaw](../Tests/KomaRenderTests/SpatialRawTests.swift) |
| 脚本との連動 | 台本の台詞と話し声を照合し、選んだテイクをつなぐ | 音声認識の精度に依存 | 53 | [Production](../Tests/KomaCoreTests/ProductionTests.swift) |
| アフレコ | 合図、台詞の表示、テイク、差し替え、一覧の出力 | 口の動きへの自動合わせはない | 54 | [Production](../Tests/KomaCoreTests/ProductionTests.swift) |
| 立体音響 | 7.1.2 のベッドとオブジェクト、7.1.4 の試聴、ADM BWF | dbmd は入らない。ドルビーの公式ツールでは未確認 | 55 | [SpatialRaw](../Tests/KomaRenderTests/SpatialRawTests.swift) |
| 変更リスト | 版の間の挿入・移動・削除を CSV と EDL に出力 | メインの映像トラックが対象 | 56 | [Production](../Tests/KomaCoreTests/ProductionTests.swift) |
| 外部モニター | 再生に合わせて SDR・P3・HLG・PQ を表示 | 専用の出力カードは未対応 | 57 | — |
| DCP と IMF | SMPTE DCP の 2K / 4K と 5.1、IMF App 2E の SDR / PQ | 暗号化、IMF の読み込み、Dolby Vision のマスターは未対応。劇場の機器では未確認 | 58 | [CinemaPackage](../Tests/KomaRenderTests/CinemaPackageTests.swift) |

## 手元のコントローラ（3.2 で追加）

別売りの操作卓の代わりに、iPad アプリ「Koma Control」から同じ Mac の Koma を操作できる。上の 61 項目には数えない。第 59 章。

| 画面 | できること | 残る制約 |
| --- | --- | --- |
| 編集 | 再生、ジョグ、分割と切り詰め、イン・アウト、並び全体と再生画面の確認 | 編集は Mac で行う。iPad だけでは作品を開けない |
| 色 | 影・中間・光のホイール、14 種の調整 | ノードと範囲の指定は Mac で行う。iPad の映像は確認用の縮小版 |
| 音 | 4 種の音と全体の音量、左右、消音、ソロ | 音量計はなく、音も Mac から鳴る |
| ボタン | 編集の操作を選んで並べる | 自分で作った一連の操作の登録はできない |

## AI エージェントからの操作（3.3 で追加）

Claude Code や Codex などが、`koma-cli agent` で作品を読み、編集し、絵を確かめられる。上の 61 項目には数えない。第 60 章。

| 作業 | できること | 残る制約 |
| --- | --- | --- |
| 読む | 構成、素材、直したい所、部品の一覧、1 コマと一覧の画像、文字起こし、声のある区間 | 動きと音の仕上がりは、書き出して人が確かめる |
| 編集する | 39 種の操作をまとめて反映。失敗すれば何も変えない | 3D、合成ノード、マスクの追跡などの制作ツールには専用の操作がない |
| 開いている作品 | 画面にすぐ反映し、1 回分を ⌘Z で戻せる | 受け付けは最初は切れている。制作ツールなどの画面を開いている間は編集できない |

## 比較した工程から広げた操作

- **映像に立体を合わせる**　同じシーケンスでレンズ推定、追跡点の除外、基準面の指定から 3D の配置へ進める。再投影の誤差値と合成結果を確認する。第 39〜40 章。
- **映像の一部を手で動かす**　自由なピンや格子で絵を曲げ、手の動きをキーとして記録する。ペイント、複製スタンプ、追従や時間指定を併用できる。第 37〜38 章。
- **音楽と映像を連動させる**　手元の MIDI をテンポや拍子付きで開き、鍵盤から入力する。拍のマーカーをカットと動きに使い、音量を動きのキーに変換できる。第 16・36・44 章。
- **同じ設計から複数版を作る**　題字、グラフ、物体色を表から差し替え、編集できる作品ごと保存する。第 19 章。

参照した追加資料には [After Effects のペイントとスタンプ](https://helpx.adobe.com/after-effects/desktop/drawing-painting-and-paths/paint-tools-and-paint-strokes/paint-tools-brush-clone-stamp.html)、[レンズなどの変形効果](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/distort-effects.html)、[OpenCV のカメラ校正モデル](https://docs.opencv.org/4.13.0/d9/d0c/group__calib3d.html)も含む。
