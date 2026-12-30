# Koma 3

macOS 用の動画編集アプリです。カメラの切り替え、字幕でのカット、色補正、モーションと 3D、整音、ビート作りを同じタイムラインで行えます。

[日本語ガイド](docs/USER_GUIDE.md) · [PDF 版](output/pdf/Koma-User-Guide-ja.pdf) · [6 製品・61 項目の機能比較](docs/FEATURE_MATRIX.md) · [性能と検証範囲](docs/PERFORMANCE_3.md)

![編集できる 9 秒の作品 Orbit](docs/guide/editor.png)

## 最初に試す

1. ホームの「モーションと 3D を試す」で、練習用の作品を開きます。外部素材は不要です。スペースで再生・停止し、右側で立体の色やカメラを変えられます。
2. 「ファイル」→「表から差し替え版を作る…」で「例を入れる」を押すと、3 行の表から題字、3D の色、グラフを変えられます。行番号を押して確認し、必要なら MP4 も一緒に保存します。[練習用の CSV](examples/Orbit-versions.csv) も使えます。
3. 自分の動画を始めるときは「新規プロジェクト」で画面比とフレームレートを選びます。縦型ショート、インタビュー、素材を選んで始める入口もあります。「ヘルプ」→「Koma ユーザーガイド」は編集中も横に置けます。

[Motion Lab](examples/Practice/MotionLab.koma) には「合成ノード」「ピンと格子」「文字の動きと書式」の練習が 3 秒ずつ入っています。ZIP では `Examples/Practice` に完成例と設定もあります。[3 つの練習の手順](docs/START_HERE.txt)を参照してください。

![作品の始め方](docs/guide/home.png)

## 目的から探す

作品を開いて **Command + K** を押すと、制作ツールを用途やキーワードで検索できます。基本の編集はこれまでの画面から始められます。よく使うものは星を付けて「お気に入り」に残せます。各手順の章番号はアプリの「ヘルプ」と PDF で共通です。

| やりたいこと | ツールと操作例 | ガイド |
| --- | --- | --- |
| 収録・整理 | カードの二重コピーと照合、台帳とスマート分類、共通ビン、画面とカメラの別収録、同期 | 24〜27 |
| 長編の編集 | 章と複合、素材テープ、複数点トリム、ロール・スリップ、速度の反転と静止、属性ペースト | 28〜30 |
| 対談の編集 | 発話の検索と抜粋、字幕の分割・翻訳・吹き替え、マイク別の話者切替、概要欄と章 | 6・31〜32 |
| 合成とモーション | マスク追跡、修復、色・輝度キー、合成ノード、式と制御値、SVG、ピンと格子、スタンプ | 33〜38 |
| 実写に 3D を重ねる | 立体文字とモデル、材質、影、被写界深度、粒子、レンズ補正とカメラ追跡 | 39〜40 |
| 色を仕上げる | 色票の補正、カット比較、ノードと範囲の追跡、CDL、OCIO からの変換表、HLG・PQ 納品 | 41 |
| 整音・音楽 | スペクトル修復、Audio Units、音量カーブ、16 バスの WAV 納品、MIDI 記録、曲の長さ調整 | 42〜44 |
| 共同制作・納品 | 章の編集権と履歴、XML・EDL・OTIO・音声 AAF、画像連番、共有キュー、品質検査、C2PA | 45〜49 |
| 映画を仕上げる | 23.976 と DCI の画面、カメラ RAW、ACES の色管理、脚本とテイク、アフレコ、立体音響、変更リスト、外部モニター、DCP・IMF | 50〜58 |
| AI エージェントに任せる | `koma-cli agent` で作品を読み、編集し、絵を確かめる | 60 |
| 手元で操作する | iPad を、ジョグ、色のホイール、フェーダー、ボタンを備えたコントローラにする | 59 |

![輪郭と発光を元映像に重ねる例](docs/guide/graph.png)

## iPad で操作する

![iPad の Koma Control](docs/guide/ipad-edit.png)

![色のホイールとつまみ](docs/guide/ipad-color.png)

iPad アプリ「Koma Control」で、再生とジョグ、カット、色、音量を手元から操作できます。iPadOS 26 以降が対象です。App Store では配布していないため、Xcode で自分の iPad に入れます。

```sh
scripts/install-ipad.sh      # iPad をケーブルでつないで実行
```

Mac では Command + K →「iPad コントローラ」で受け付けを入れ、表示された QR を iPad で読み取ります。通信は暗号化され、QR を読み取った iPad だけがつながります。受け付けは最初は切れています。手順は[ガイドの第 59 章](docs/USER_GUIDE.md)にあります。

## できること

**素材から自動編集**

写真と動画を入れてテンプレートを選ぶと、題字、切り替え、色、音を含むタイムラインができます。紹介、製品トレーラー、縦型プロモ、作品集、解説、ステージ映像から始められます。一年のまとめでは月別の整理もできます。素材なしで作れば、あとから差し込める空き枠が並びます。すべてのクリップは作成後も編集できます。

| 部品 | 数 |
| --- | --- |
| テンプレート（作品づくり、一年のまとめ、縦型ショート、旅行、思い出、テーマ別） | 36 |
| モーショングラフィックス | 12 |
| 3D の基本形（モデル読み込みは別） | 7 |
| ビート作成用の音色 | 12 |
| 見た目のテーマ | 12 |
| 題字 | 59 |
| 切り替え | 50 |
| エフェクト | 30 |
| フィルター | 30 |
| フィルム | 17 |
| 飾り（枠、光、紙吹雪、花火など） | 25 |
| BGM（映像の長さに合わせてその場で合成） | 12 |
| 効果音 | 23 |

**編集する**

- 映像と音声の複数トラック。メインは自動ですき間を詰め、上に載せた題字も一緒に動く
- 分割、端の調整、速度変更と速度カーブ、逆再生、キーフレーム、グループ、マーカー
- プレビュー上で直接つかんで移動、拡大縮小、回転。中央と端に吸い付く
- LUT（.cube）、クロマキー、切り抜き、合成モード、調整レイヤー
- 縦横の変更（16:9、9:16、1:1、4:5、21:9、4:3）
- 話し声からの自動字幕、SRT の読み書き、無音カット、BGM の自動音量下げ、拍の検出
- 200 回までの取り消しと自動保存

**会話・複数カメラ・長尺の編集**

- 「台本・一覧」で字幕、クリップ、マーカーを検索。発言の時間へ移動して字幕を直したり、確認後に映像と音をまとめて詰めたりできます。
- 2〜25 台を音、イン点、アウト点、日時、タイムコードで同期できます。音での照合は先頭 75 秒、前後 15 秒の範囲です。マイクを固定したり、映像に追従したり、複数の音を混ぜたりできます。
- 素材を分類し、必要な動画に任意の対応サイズの軽量ファイルを作れます。最終出力では元のファイルを使用します。

![複数カメラの切り替え](docs/guide/multicam.png)

**モーションと 3D**

- 棒・折れ線グラフ、名前と肩書き、自由な線、拍に反応する図形を追加できます。ベジェ曲線で動きの速さや緩急を調整できます。
- 立体は Metal で描画し、複数の物体、質感、カメラ、照明を調整できます。OBJ は形状を作品に埋め込みます。上限は 16 MB・10 万三角形で、OBJ の外部材質には対応していません。GLB・glTF の対応モデルではテクスチャや骨格アニメーションも使えます。
- 「表から差し替え版を作る…」では CSV・TSV・表の貼り付け・直接入力に対応します。1 回に 100 版、12 項目まで。元の作品はそのまま残ります。

![表から版を作る](docs/guide/variants.png)

**プロジェクトの保存先**

起動画面かテンプレート作成画面の「保存先」で、今回作る動画のフォルダーを選べます。既定は「ムービー/Koma」です。編集を止めて約1.5秒後に .koma ファイルを更新します。

編集中は上部の「保存済み」か「ファイル」→「自動保存先を変更…」でファイル名と場所を指定できます。元ファイルとその履歴は残り、新しいファイルで履歴が始まります。「別のファイルに保存…」（⌘⇧S）はコピーだけを作ります。どちらも写真や動画などの素材は移動しません。

移動用は「素材ごとコピー…」で、作品と外部ファイルを新しいフォルダーにまとめられます。Koma 1・2 の作品を初めて更新するときは、隣の「Koma 1 バックアップ」または「Koma 2 バックアップ」に旧ファイルを退避します。新形式で保存した作品は Koma 3 で開きます。

**素材を選ぶ**

- 下見：並べる前に素材を大きく再生し、使う範囲を決めてから、再生位置、最後、上のトラックへ入れる
- 使う場面をずらす：並べたあとも、長さと位置を変えずに、映っている場面だけを前後に動かせる
- 似た写真のまとめ：続けて撮った写真や重複を 1 組にし、ぶれや顔の写りから選んだ 1 枚だけを棚に出す。選び直すと、タイムラインで使っている所も入れ替わる。写真そのものは消さない

**声を整える**

- 雑音を減らす、声をはっきりさせる：クリップごとに強さを選べる
- 音量差をそろえる：クリップごとにばらつく音の大きさを、聞こえ方の基準でそろえる
- ナレーション：映像を見ながらその場で録る。録り直しができ、声が鳴っている間は BGM が小さくなる

**音声と音楽を組み立てる**

- 撮影音、声、音楽、効果音の役割ごとに音量、左右バランス、EQ、コンプレッサー、ミュートとソロを調整します。LUFS とピークを測定し、役割別の WAV を同じ長さで保存できます。
- ビートエディターは 8 レーン、16 ステップ × 1〜4 小節で、ピアノロール、強弱、スウィング、映像尺に合わせる機能を備えます。MIDI は小節単位で保存します。

![音程を打ち込む](docs/guide/piano.png)

**前の状態に戻す**

編集中の状態を 5 分おきに残します。時刻を選び、絵を見て確かめてから、戻すか、別の動画として開けます。戻したあとも取り消せます。1 日以内のものはすべて、古いものは間引いて 90 日分を残します。動画のファイルが壊れて開けないときは、最後に残した状態を別の動画として開きます。

**動きを整える**

- 手ぶれ補正：強さを選べる。端が見えないよう少しだけ拡大する。歩きながらのパンはそのまま残し、細かい揺れだけを消す
- なめらかなスロー：足りないコマを作って、遅くしてもカクつかないようにする。逆再生や速度カーブとも組み合わせられる
- 静止：再生位置のコマで絵を止める。止める長さは自由に変えられる
- エフェクトの時間変化：強さにキーフレームを打てる。「だんだん強く」「最初だけ」「いまの位置で一瞬」などのひな形つき

手ぶれ補正となめらかなスローは、映しながら裏で用意し、できたところで画面に反映します。結果は残しておくので、次からは待ちません。

**色を整える**

- 波形、RGB パレード、ベクトルスコープを見ながら補正できます。基準の 1 コマを保存し、境界を動かして調整後と比べられます。スコープは SDR プレビューの一部の画素を測る目安です。
- 色合わせ：カットごとにばらつく明るさと色かぶりを、選んだクリップにそろえる。メイン全体のばらつきを一度にならすこともできる。あとから強さを変えられ、外せば元に戻る
- トーンカーブ：全体と赤、緑、青。後ろに明るさの分布が出る。ひな形 10 種
- 特定の色だけ：赤、橙、黄、緑、水色、青、紫、桃ごとに、色合い、鮮やかさ、明るさを変える。画面をクリックして色を選べる。「空を濃く」「肌を明るく」「赤だけ残す」などのひな形 10 種
- フィルム：カラーネガ、映画用、リバーサル、白黒、8ミリなど 17 種と、仕上げ 4 種（スキャン、印画紙、映画のプリント、色あせたプリント）。色の強さ、粒子、粒の大きさ、赤いにじみ（ハレーション）、揺れ、ちらつきを別々に変えられる
- 明るさや色温度などの基本の調整、影と中間と光のカラーホイール、フィルター

![フィルムの見本](docs/film.jpg)

フィルムの色は、露光、現像の特性曲線、層どうしの抑え合い、焼き付けの順に計算しています。名前のフィルムの傾向に寄せた近似で、実物を測ったものではなく、各メーカーとも関係ありません。

**書き出す**

H.264、HEVC、ProRes 422、GIF、音声のみの M4A に対応。形式に応じて 4K、60 fps や、−14 LUFS を目標にした音量調整を選べます。I / O で選んだ区間だけの出力もできます。まとめて書き出すと、横長・縦長・正方形・4:5 の MP4、SRT、役割別 WAV を同じフォルダーに保存できます。

「納品とキュー」から 18 種の出力設定を選べます。サブミックスは専用ツールから WAV に書き出します。HDR は「外部モニター」で対応する画面に映せます。最終判断には校正したモニターが必要です。映画館用の DCP と配信用の IMF は「映画館・配信のマスター」で作ります。

編集と描画は Mac 内で行います。収録で選択した画面、カメラ、マイクには macOS の許可が必要です。自動字幕の利用には macOS の対応言語データが必要で、初回はダウンロードが発生する場合があります。

## 動かす

この Mac 向けの ZIP は Apple シリコン、macOS 26 以降が対象です。展開したら `Koma.app` を開いてください。`Examples` に編集できる作品と書き出し例、`Tools` にコマンド版が入っています。アプリはローカル用のアドホック署名で、Apple の公証は受けていません。

ソースからビルドする場合は Xcode 26 以降を用意してください。macOS 27.3、Xcode 27.3、M3 の Mac で動作を確認しました。初回の標準ビルドでは、ハッシュを固定した OpenColorIO、pyaaf2、c2patool、DCP・IMF 用の部品とライセンスを取得して同梱します。キャッシュは `KOMA_VENDOR_DIR` で指定できます。基本のビルドだけなら `KOMA_BUNDLE_TOOLS=0` を設定します。

- **追加の形式**　MXF、DNxHR、AV1、WebM、HLS、FLAC、AIFF、MP3、Opus、選択字幕の埋め込み・メタデータの書込などは FFmpeg を使用します。再検査やストリーム調査には ffprobe も必要です。`/opt/homebrew/bin`、`/usr/local/bin` などから探します。配布版には含めていません。
- **音声 AAF**　同梱の pyaaf2 と Mac 上の Python 3 を使用します。ツールのあるフォルダーごと保管してください。PTX は非対応です。
- **DCP・IMF**　作成に使う部品は同梱しています。暗号化（KDM）には対応していません。
- **カメラ RAW**　CinemaDNG はそのまま現像できます。RED は REDline、ARRI は ARRI Reference Tool CMD を別に用意してください。
- **C2PA**　署名には本人の証明書と鍵を選びます。秘密鍵はアプリ、作品、配布 ZIP に含めません。

```sh
# Koma のソースのルートで実行
scripts/build-app.sh release --install   # ~/Applications/Koma.app に入ります
open ~/Applications/Koma.app
```

`--install` を付けて更新すると、以前のアプリを `~/Library/Application Support/Koma/Previous Versions/` に ZIP で保管します。`--install` を付けなければ、`~/Library/Caches/koma-app/` に組み立てるだけです。

初期設定では、作った動画のファイル（.koma）は `~/Movies/Koma/` に入ります。素材は元の場所を参照するので、移動したときは「フォルダーを選ぶ」でつなぎ直してください。写真アプリから選んだものは `~/Movies/Koma/写真アプリから/` に複製し、ナレーションは `~/Movies/Koma/録音/` に残します。前の状態は `~/Library/Application Support/Koma/versions/` にあります。

## キー操作

| キー | 操作 |
| --- | --- |
| Command + K | 制作ツールを検索 |
| J / K / L | 逆再生 / 停止 / 順再生（標準配列） |
| Command + Option + G / T | シーケンスと複合 / 複数点トリム |
| Command + Option + F / V | 元のフレームを表示 / 属性を選んで貼り付け |
| Command + Option + E | 納品とキュー |
| スペース | 再生と停止 |
| ← → | 1 コマ移動（Shift で 10 コマ） |
| ↑ ↓ | 前後の切れ目へ |
| B | 選択中（なければメイン）を分割。Shift で全トラック |
| Q / W | 再生位置より前 / 後ろを切り落とす |
| Delete | 削除（Shift ですき間も詰める） |
| M | マーカー |
| N | 吸い付きの入り切り |
| , / . | クリップを 1 コマずらす |
| Option + ← → | 使う場面を 1 コマずらす（Shift で 10 コマ） |
| Shift + Z | 全体を表示 |
| Command + Shift + F | 再生位置のコマで絵を止める |
| Command + D / G | 複製 / グループ |
| Command + Shift + V | 見た目だけを貼り付け |
| Command + Shift + R | ナレーションを録る |
| I / O / X / Esc | 範囲の始点 / 終点 / クリップ全体 / 解除 |
| Option + [ / ] | 直前のカットとの境界を左右に移動 |
| Command + F | 台本・一覧を検索 |
| Command + Option + B | ビートを作る |
| Command + Shift + M | ミキサー |
| Command + E / Command + Shift + E | 書き出し / まとめて書き出し |
| Command + Shift + / | ユーザーガイド |

素材の下見中は、次のキーが使えます。

| キー | 操作 |
| --- | --- |
| スペース | 再生と停止 |
| I / O | 使う範囲の始まり / 終わり |
| Return | 再生位置に入れる（Shift で最後に入れる） |
| ↑ ↓ | 前後の素材へ |
| F | お気に入り |
| Esc | 下見を閉じる |

## コマンドで使う

ZIP の `Tools/koma-cli` を使うと、画面を開かずに作れます。`scripts/build-app.sh release` で自分でビルドした場合の既定の場所は `~/Library/Caches/koma-build-release/release/koma-cli` です。次の例ではコマンドのあるフォルダーを PATH に追加しています。

```sh
# 配布 ZIP の展開先で使う場合
export PATH="$PWD/Tools:$PATH"
koma-cli templates                                  # テンプレートの一覧
koma-cli studio --out Orbit.koma                     # 外部素材のいらない練習作品
koma-cli variants Orbit.koma                         # 差し替えられる項目を表示
koma-cli variants Orbit.koma --table Examples/Orbit-versions.csv --out . --mp4
koma-cli render Orbit.koma --out Orbit.mp4 --short 1080
koma-cli auto profile ~/Pictures --out intro.koma --music none
koma-cli exchange intro.koma --out rough.otio       # カットと素材参照を渡す
koma-cli conform rough.otio --out check.koma        # 新しい作品で開く
koma-cli deliver intro.koma --format h264 --out Preview --qc --sidecars
koma-cli quality intro.koma --out report.json --csv findings.csv
koma-cli dcp intro.koma --out "Intro DCP" --title Intro --frame flat   # 映画館用
koma-cli imf intro.koma --out "Intro IMF" --title Intro   # 配信マスター
koma-cli atmos intro.koma --out intro-adm.wav       # 立体音響の受け渡し
koma-cli changes before.koma intro.koma --out changes.csv   # 版の間の変更
koma-cli collect intro.koma --out .                  # 素材付きの控えを新規作成
koma-cli auto yearStandard ~/Pictures/2026 --out year.koma
koma-cli match year.koma                            # 色のばらつきをそろえる（--to 名前 で、そのクリップに寄せる）
koma-cli film year.koma portra400                   # メイン全体にフィルムをかける（none で外す）
koma-cli render year.koma --out year.mp4 --short 1080
```

## AI エージェントから使う

Claude Code や Codex などから、作品を読み、編集し、絵を見て確かめるための `koma-cli agent` があります。結果はすべて JSON で返ります。使い方はコマンド自身が説明するので、エージェントには次の 1 行を渡せば始められます。

```sh
~/Applications/Koma.app/Contents/Helpers/koma-cli agent guide
```

```sh
koma-cli agent inspect year.koma                     # 構成、クリップの id、素材、直したい所
koma-cli agent catalog titles --search 字幕          # 使える部品を調べる
koma-cli agent apply year.koma --ops ops.json --dry-run   # 反映せずに試す
koma-cli agent sheet year.koma --out check.png       # 時刻つきのコマを 1 枚に並べて確かめる
koma-cli agent apply --live --ops ops.json --label "字幕を直す"   # いま開いている作品を編集する
```

- 編集は `[{"op":"add",…},{"op":"title",…}]` のようにまとめて渡します。1 つでも失敗すれば、何も変わりません。操作の一覧は `koma-cli agent schema` で見られます。
- `.koma` ファイルを直接編集するときは、変える前の状態を「前の状態に戻す」に残します。
- `--live` は、起動中の Koma で開いている作品を操作します。Command + K →「AI エージェント」で受け付けを入れてください。最初は切れています。1 回分の編集を ⌘Z で戻せます。つながるのは、同じ Mac で同じ利用者が動かすプログラムだけです。
- 書き出しは `koma-cli render` や `koma-cli deliver` を使います。

手順は[ガイドの第 60 章](docs/USER_GUIDE.md)にもあります。

![AI エージェントの受け付け](docs/guide/agent.png)

## 作り

| 場所 | 役割 |
| --- | --- |
| `Sources/KomaCore` | タイムラインのモデルと編集、テンプレート、色の計算、曲と効果音の合成、拍の検出 |
| `Sources/KomaRender` | Metal と Core Image による描画、AVFoundation での再生と書き出し、写りの判定、似た写真の判定、色合わせ、声の処理、字幕起こし |
| `Sources/KomaApp` | SwiftUI と AppKit の画面 |
| `Sources/koma-cli` | コマンド |

プレビューと書き出しでは描画処理を共有します。プレビュー画質や軽量ファイル、書き出し時の画面比などによって細部は変わります。ユーザーガイドの原稿は `docs/USER_GUIDE.md` です。PDF の再生成には Python 3、ReportLab、pypdf と日本語の TrueType フォントを使います。

```sh
KOMA_TEST_LIMIT=1200 scripts/test.sh  # 大きな初回ビルドを含むモデル・描画テスト
bash scripts/test-extended.sh     # FFmpeg、usdzip、音声、色、AAF、納品と共有キュー
swift build --scratch-path "${KOMA_BUILD_DIR:-$HOME/Library/Caches/koma-build}"  # 画面試験用
KOMA_SMOKE_TOOLS=all python3 scripts/test-capture.py   # 模擬収録と全ツールの開閉
python3 scripts/test-edit-pro.py  # JKL、マッチフレーム、素材テープと取り消し
python3 scripts/test-autosave.py  # デバッグ版で自動保存先の変更と復元
python3 scripts/test-agent.py     # デバッグ版で、エージェントからの操作と断り方を検証
python3 scripts/test-studio.py    # 一時素材で編集画面・書き出し・再読込を検証
python3 scripts/test-long-export.py  # Release 版と ffmpeg、ffprobe で 5 分・300 カットを検証
python3 scripts/test-feature-length.py --minutes 120 --yes  # 2 時間・約 1,400 カットの負荷試験。時間と空き容量に注意
python3 scripts/benchmark-studio.py > runs.csv  # 編集と軽量ファイルの所要時間を計測
python3 scripts/build-guide.py    # IPAexゴシックを自動検索。手動指定は --font /path/to/ipaexg.ttf
scripts/build-app.sh release      # PDF を同梱したアプリとコマンド版を用意
python3 scripts/build-matrix.py   # 6 製品の比較を検索できる out/Koma-Comparison.html を作成
scripts/package-app.sh            # 作品と書き出し例を含む ZIP を out に作成
python3 scripts/check-package.py "/path/to/Koma 3.3.0"  # 展開先の署名、ガイド、練習作品と全フレームを確認
scripts/sheets.sh 出力先 "transitions titles"   # 見本の一覧画像
```
