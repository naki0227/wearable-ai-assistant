# 2026-11-28 PR 05（AI 処理の境界とパイプライン）

- Domain: Transcript / TranscriptSegment / FrameObservation / SummaryResult を追加。
- UseCases: ExtractiveSummarizer（バイグラム頻度の抽出型、決定的、テスト付き）。
- Infrastructure: Transcribing / VisionObserving / Summarizing / Speaking の境界、
  Fake 群、ProcessingPipeline（ジョブ実行・再試行・要約の blocked 伝播、テスト付き）。
- App: SpeechTranscriberAdapter（SFSpeechRecognizer。生 PCM を WAV 化してから認識）、
  SpeechSynthesisAdapter（AVSpeechSynthesizer）。
- 検証範囲: パイプラインと要約は CI の単体テスト。App 側アダプタはコンパイル検証のみで、
  実音声での認識精度・読み上げは未検証。SpeechAnalyzer（iOS 26）への差し替えは将来。

## レビュー対応（PR #13）

- 認識コールバックの continuation は ResumeOnceBox で一度だけ再開する。
  認識タスクは保持し、120秒タイムアウトとキャンセル伝播を入れた。
- 認識は端末内必須（requiresOnDeviceRecognition）を明示した。計画書の
  「端末内処理・クラウドへ自動フォールバックしない」に合わせる判断。
- WAV のコピー長を確保フレーム数に合わせ、空データは空の結果で返す。
- 読み上げはセマフォで直列化し、継続は発話単位で管理する。
- パイプラインに onJobUpdate を追加し retryScheduled を観測可能にした。
  Vision は部分結果を保持し、errorCode は型名に統一した。
- 要約スコアを密度（文長正規化）に変え、重複文は1つだけ採用する。
