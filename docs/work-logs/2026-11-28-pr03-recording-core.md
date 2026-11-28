# 作業報告 — PR 03 先行分: 区間 writer・記録協調役・記録 UI・iPhone 音声

- 日時: 2026年11月28日 18時台（JST）
- 目的: 計画書 第11節 PR 03 のうち、記録の中核（区間分割とファイル確定、状態遷移との接続）と
  最小の記録 UI、iPhone 音声入力を実装する。

## 変更内容

- UseCases: `SegmentRotator`（単調時計の経過 ms から区間番号を決める純粋ロジック）とテスト。
- Infrastructure:
  - `CaptureAdapter` に実データの受け渡し（setDataHandler）を追加し、Fake に対応する
    `emitFrameData` を用意。
  - `FileSegmentWriter`: 1区間1ファイル（segment-000.<ext>）、閉じる時点で SHA-256 と
    サイズを確定。書き込み失敗は型付きエラー。
  - `RecordingCoordinator`: 状態遷移・入力・writer・永続化を接続。300秒境界で区間を
    自動確定し、停止時に manifest を構築する。途中切断は interrupted として記録し、
    区間に gapReason を残す。
- App: 記録画面（ソース/モード選択、開始・停止、状態表示）と
  `PhoneAudioCaptureAdapter`（AVAudioEngine の入力タップから PCM を流す）。
  Mock ソースでは1秒ごとに疑似データを流し、区間確定を目視できる。
- project.yml にマイク/カメラの用途説明を追加。

## 検証

- パッケージのテストは CI（swift test）、アプリは app-build ジョブでコンパイル確認する。
- iPhone 実機での録音・権限プロンプト・バックグラウンド挙動は未検証
  （シミュレータ/実機での確認は到着後の検証項目）。

## 未実施（PR 03 の残り）

- iPhone カメラ映像（AVCaptureSession + AVAssetWriter への接続）。
- ファイル入力（fileImport ソース）と履歴画面。
- 区間ファイルは生 PCM（audio/L16）のため、再生・文字起こし向け形式化は PR 05 で扱う。

## 追記: コードレビュー（PR #8）への対応

独立レビューで高4件・中5件・低1件の指摘を受け、同一 PR 内で修正した。

- Coordinator の内部状態を専用直列キューへ寄せ、データ/イベントはキュー投入のみにした。
  並行投入（1,000回）の合計バイト数を保つテストを追加。
- 複数境界を一度に跨ぐ場合は境界ごとに区間を閉じ、データの無い区間は
  gapReason "noDataReceived" を付けて残す（650秒ジャンプのテスト追加）。
  なおチャンク自体を境界で分割はしない（チャンク単位の粒度。バッファの時刻分割は今後の課題）。
- 開始はロールバック可能にし（writer/アダプタの後始末と .failed 遷移）、
  データハンドラはアダプタ開始前に登録する形へ変更。
- stop() のクローズ失敗時は .failed へ遷移して保存し、.stopping に固まらないようにした。
- 書き込み失敗は記録の失敗として扱い、アダプタ停止と .failed 遷移に結び付けた。
- Coordinator に onStateChange と currentManifest() を追加し、中断・失敗が UI に伝わるようにした。
- sessionID の一致を Coordinator 開始時に検証する（LifeLogError.sessionIDMismatch）。
- iPhone アダプタは AVAudioConverter で mono Int16 PCM へ変換し、宣言（audio/L16）と一致させた。
  マイク権限の要求は RecordingView の開始前に AVAudioApplication で行う。
