# Koma 2 の編集設計と初回調査

Koma 3 の変更点、各社との機能差、対応範囲は [6 製品・61 項目の比較](FEATURE_MATRIX.md) を参照。以下は Koma 2 の設計時の記録。

2026年12月29日確認。対象は各社が公式に説明している操作とワークフロー。料金やベンダーの速度の宣伝値は比較対象から外した。実測は [Koma 内の検証](PERFORMANCE.md) に分けた。

## 1 本の作品を仕上げるときの着眼点

| 製品と参照した公式資料 | 操作を短くする仕組み | Koma に採用する考え方 |
| --- | --- | --- |
| Adobe Premiere [文字起こしと粗編集](https://helpx.adobe.com/premiere/desktop/edit-projects/edit-video-using-text-based-editing/overview-of-text-based-editing.html)・[自動ダッキング](https://helpx.adobe.com/premiere/desktop/add-audio-effects/adjust-volume-and-levels/automatically-duck-audio.html) | 発言を文字で見つけて粗編集できる。音楽の下げ幅とフェードを調整できる。 | 字幕や SRT から時間範囲を直接選び、文字の修正と映像を詰める操作を明示的に分ける。声が重なる間の音楽の下げ方は全体で調整する。 |
| After Effects [キーフレーム補間](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/animation-keyframes/keyframe-interpolation.html)・[3D モデルの追加](https://helpx.adobe.com/after-effects/desktop/import-files/import-and-add-3d-models/import-3d-model.html) | 値の変化をグラフで見て調整でき、OBJ・GLB 等のモデルも合成できる。 | 既存のキーフレームにグラフを付ける。立体はカメラと照明を用意しておき、追加直後に結果が見えるようにする。 |
| Final Cut Pro [マグネティックタイムライン](https://support.apple.com/en-ca/guide/final-cut-pro/verb8fcfc133/mac)・[拍に合わせた編集](https://support.apple.com/en-mide/guide/final-cut-pro/ver65b55a2b7/mac)・[ロール別書き出し](https://support.apple.com/guide/final-cut-pro/export-roles-verb71cb7e5/mac) | 主映像の挿入で周辺を自動調整。拍の位置で編集し、音を役割ごとに納品できる。 | メインの自動詰めを保つ。拍をカットと動きで共有し、撮影音、声、音楽、効果音の区分をミックスから納品まで使い回す。 |
| Final Cut Pro [複数カメラのカット](https://support.apple.com/en-by/guide/final-cut-pro/ver23c76c9c/mac)・[映像と音の選択](https://support.apple.com/en-bn/guide/final-cut-pro/ver23c76d65/mac)・[プロキシの作成](https://support.apple.com/en-ge/guide/final-cut-pro/verb8e5f6fd/mac) | 再生しながら角度を切り替え、音声を別のカメラに固定できる。編集中に低負荷な映像を作れる。 | 2〜4 台の映像を同時に表示する。切り替えを普通のカットに変換し、音は独立した 1 本にする。軽量コピーはプレビューに限定する。 |
| Avid Media Composer [編集操作](https://www.avid.com/en/media-composer)・[ScriptSync](https://www.avid.com/products/media-composer-scriptsync-option) | トリムやスリップ、キーボード中心の精密編集に強い。台本から発話のテイクを探せる。 | I と O の区間指定、隣接カットの境界移動、字幕・クリップ・マーカーの検索を同じ時間軸で扱う。 |
| DaVinci Resolve [Fusion](https://www.blackmagicdesign.com/products/davinciresolve/fusion)・[Fairlight](https://www.blackmagicdesign.com/products/davinciresolve/fairlight) | 編集、2D・3D 合成、整音を同一プロジェクトで往復。トラックごとの EQ やダイナミクスを備える。 | 同じタイムライン上の図形・立体を直接編集する。音は役割ごとにまとめ、詳細は必要なときに開く。 |
| Descript [Text-based editing](https://www.descript.com/features) | 文字の削除や並べ替えを実際のカットに反映できる。 | 誰が触っても字幕の誤字だけを安全に修正でき、内容を切る場合は対象区間と影響を事前に確認できるようにする。 |

## Koma で重視すること

1. 新規作成で年、撮影日、写真を必須にしない。空の編集、素材から作る、仕組みを触って覚える入口を分ける。既存の一年のまとめは選択肢に残す。
2. ひとつの編集を繰り返し使う。たとえば自作のリズムを基準にカットと図形の動きをそろえ、声のある区間でだけ音楽を下げる。編集中の同じ場面から各調整へ移れることを優先する。
3. 入力、保存、再生、納品を一続きで検証する。元の映像を上書きしない。書き出し前に欠落素材を見つけ、変更は取り消せるようにする。
4. 大量クリップで再生中に繰り返す処理と、全体を変更したときだけ必要な処理を分離する。映像の見た目を変えるたびに音声まで作り直さない。

## Koma で短くした制作手順

**図表を含む動画を繰り返し作る。** [練習用の表](../examples/Orbit-versions.csv) では、各行が作品名・題字・物体色・数列を持つ。ホームで「モーションと 3D を試す」を開き、「ファイル」→「表から差し替え版を作る…」で表を選ぶ。3 件の MP4 と、あとから色やタイミングを変更できる 3 件の編集ファイルを一度に作れる。最初の編集ファイルはそのまま残る。1 回あたりの上限は 100 版、12 項目。一般的なスクリプトや任意の式を実行する機能は持たせていない。

**インタビューをまとめる。** 複数カメラを音で同期し、使うマイクを固定して絵を切り替える。字幕を読み込むか起こし、検索した発話の区間だけを確認してカットする。最後に縦横の動画、字幕、音の役割別 WAV をまとめて作る。それぞれの操作は同じ作品の時間を基準とする。字幕の誤字を直しても映像の長さは変わらない。

**映像に音と動きを合わせる。** 9 秒の練習作品に対して「ビートを作る…」から音を打ち込み、映像の終端に合わせる。拍マーカーはカット位置とグラフ・立体の反応に使える。MIDI では編集用に最後の小節まで残す。音を映像に合わせて切る位置と、音楽の編集に使う長さを別々に扱える。

手順と制限は [日本語ガイド](USER_GUIDE.md)、実際に確認した範囲は [検証記録](PERFORMANCE.md) にまとめた。

## 比較の限界

上記の一次資料が示すのは製品にある機能であり、どの製品が最速か、初心者でも迷わないかは判定できない。各社のハードウェア要件、メディア、プロキシ、キャッシュ状態、出力品質をそろえた実機試験や、操作時間・誤操作のユーザー試験は別に必要になる。特に After Effects の全対応形式や高度な合成、Avid の共同編集、Resolve のカラー管理・音響設備を一通り代替できるとは見なしていない。
