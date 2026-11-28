# 2026-11-28 PR 05（AI 処理の境界とパイプライン）

- Domain: Transcript / TranscriptSegment / FrameObservation / SummaryResult を追加。
- UseCases: ExtractiveSummarizer（バイグラム頻度の抽出型、決定的、テスト付き）。
- Infrastructure: Transcribing / VisionObserving / Summarizing / Speaking の境界、
  Fake 群、ProcessingPipeline（ジョブ実行・再試行・要約の blocked 伝播、テスト付き）。
- App: SpeechTranscriberAdapter（SFSpeechRecognizer。生 PCM を WAV 化してから認識）、
  SpeechSynthesisAdapter（AVSpeechSynthesizer）。
- 検証範囲: パイプラインと要約は CI の単体テスト。App 側アダプタはコンパイル検証のみで、
  実音声での認識精度・読み上げは未検証。SpeechAnalyzer（iOS 26）への差し替えは将来。
