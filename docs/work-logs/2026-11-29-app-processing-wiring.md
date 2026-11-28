# 2026-11-29 アプリ側の処理配線（PR #21 の残件）

## やったこと
- `FileProcessingJobStore`（Infrastructure）: 処理ジョブを jobs.json に ID で upsert し、文字起こしを transcripts/<segmentID>.json に保存する。`ProcessingPipeline` の onJobUpdate で都度保存する前提の境界。
- `SegmentInputLoader`（Infrastructure）: DueJobRunner の loadInput 実装。セッション記録から区間を探し、FileSegmentWriter の命名（segment-<3桁>.<ext>）で区間ファイルを読み、拡張子で音声 / フレーム列（JPEG コンテナを SOI/EOI で分割）/ 単一フレームに振り分ける。保存済み文字起こしと開始オフセットも返す。
- `AppProcessingService`（App）: 起動時・前面復帰時に runDueJobs、記録確定後に processSession（全区間を処理し文字起こしを保存）。BGProcessingTask の登録とスケジュールもここに置く。
- `RecordingViewModel` に onSessionFinalized フックを追加し、RecordingView から処理サービスへつないだ。

## 判断
- BGProcessingTask の実行には Info.plist の BGTaskSchedulerPermittedIdentifiers と UIBackgroundModes(processing) が必要。XcodeGen の生成 plist では配列キーを安全に追加できないため、登録コードのみ実装し、plist 登録は署名設定（Team ID 確定）と同時に有効化する。plist 未登録の環境では register が false を返すだけでアプリは落ちない。
- ジョブ保存は onJobUpdate の同期コールバックから行うため、ストアは NSLock で保護した同期 API にした。

## 検証
- 単体テスト追加: ProcessingJobStoreTests（4件）、SegmentInputLoaderTests（4件）。
- アプリ側は CI の app-build でコンパイル確認する。実機での BG 実行・再開は未検証（docs/hardware-validation.md の Background processing）。
