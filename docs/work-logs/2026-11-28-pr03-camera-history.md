# 2026-11-28 PR 03 残り（ファイル入力・iPhone カメラ・履歴）

- FileImportCaptureAdapter: 既存ファイルをチャンクとして流し、通常の記録経路に載せる。テスト追加。
- PhoneCameraCaptureAdapter: AVCaptureVideoDataOutput のフレームを約0.5秒間隔で JPEG 化するフレームストリーム方式（kind=frame）。H.264 ファイル化は後続。
- 記録画面: iPhone ソースで音声/常時映像/スマホのみを選択可能にし、カメラ権限の要求を追加。
- 履歴画面: FileSessionStore から SessionRecord を読み、状態・区間数・欠落の有無のみ表示（実メディアは表示しない）。記録/履歴のタブ構成にした。
- 検証範囲: パッケージテストと app-build（コンパイル）まで。実機での撮影・権限ダイアログは未検証。
