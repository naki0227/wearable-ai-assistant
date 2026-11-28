# 2026-11-28 PR 03 残り（ファイル入力・iPhone カメラ・履歴）

- FileImportCaptureAdapter: 既存ファイルをチャンクとして流し、通常の記録経路に載せる。テスト追加。
- PhoneCameraCaptureAdapter: AVCaptureVideoDataOutput のフレームを約0.5秒間隔で JPEG 化するフレームストリーム方式（kind=frame）。H.264 ファイル化は後続。
- 記録画面: iPhone ソースで音声/常時映像/スマホのみを選択可能にし、カメラ権限の要求を追加。
- 履歴画面: FileSessionStore から SessionRecord を読み、状態・区間数・欠落の有無のみ表示（実メディアは表示しない）。記録/履歴のタブ構成にした。
- 検証範囲: パッケージテストまで（初回提出時点では app-build が RecordingView の
  コンパイルエラーで失敗していた。レビューで発覚し修正済み）。
  実機での撮影・権限ダイアログは未検証。

## レビュー対応（PR #12）

- RecordingView のコンパイルエラーを修正（await の位置、三項演算子の型）。
- FileImport を非同期読みへ変更（専用キュー、停止・切断で中断、完了待ち API）。
  空ファイル・取り込み中のサイズ変化は失敗として表面化する。
- PhoneCameraCaptureAdapter にロックとスナップショット配送を導入し、
  未決定の権限はアダプタ側でも要求するようにした。
- 区間ファイルの形式を「JPEG フレーム列コンテナ」（ext=frames、
  mime=application/x-lifelog-frames）として明記した。
