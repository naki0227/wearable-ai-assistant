import Foundation
import LifeLogDomain
import LifeLogUseCases

/// 1 区間の処理に使う入力。`DueJobRunner` が保存先から読み直して渡す。
public struct SegmentProcessingInput: Sendable {
  public var audioData: Data?
  public var frameDataList: [Data]
  public var baseOffsetMs: Int64
  /// 要約ジョブを再開するときに使う、保存済みの文字起こし。
  public var transcript: Transcript?

  public init(
    audioData: Data? = nil,
    frameDataList: [Data] = [],
    baseOffsetMs: Int64 = 0,
    transcript: Transcript? = nil
  ) {
    self.audioData = audioData
    self.frameDataList = frameDataList
    self.baseOffsetMs = baseOffsetMs
    self.transcript = transcript
  }
}

/// 処理パイプライン。1セグメントについて 文字起こし → 要約、画像観測 を
/// ジョブとして実行し、再試行ポリシーに従って失敗を扱う。
/// ジョブの最終状態と成果物を返す。途中状態（retryScheduled を含む）は
/// onJobUpdate で都度通知するので、永続化と復旧は呼び出し側がそれで行う。
///
/// 処理の中で待つのは合計 maxInlineWaitSeconds まで。それを超える再試行は
/// retryScheduled と nextRetryAt を通知して一度抜け、期限が来たら `DueJobRunner` が
/// `resume(job:input:)` で同じジョブ（ID と試行回数を引き継ぐ）として再開する。
/// iOS はバックグラウンドのアプリを止めるため、長い待ちを処理の中に持たない。
public final class ProcessingPipeline: @unchecked Sendable {
  public struct Outcome: Sendable {
    public var jobs: [ProcessingJob]
    public var transcript: Transcript?
    public var observations: [FrameObservation]
    public var summary: SummaryResult?
  }

  private let transcriber: any Transcribing
  private let observer: (any VisionObserving)?
  private let summarizer: any Summarizing
  private let retryPolicy: RetryPolicy
  private let sleep: @Sendable (Double) async -> Void
  private let now: @Sendable () -> Date
  private let onJobUpdate: (@Sendable (ProcessingJob) -> Void)?
  private let maxInlineWaitSeconds: Double

  public init(
    transcriber: any Transcribing,
    observer: (any VisionObserving)? = nil,
    summarizer: any Summarizing = ExtractiveSummarizerService(),
    retryPolicy: RetryPolicy = RetryPolicy(),
    sleep: @escaping @Sendable (Double) async -> Void = { seconds in
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    },
    now: @escaping @Sendable () -> Date = { Date() },
    onJobUpdate: (@Sendable (ProcessingJob) -> Void)? = nil,
    maxInlineWaitSeconds: Double = 10
  ) {
    self.transcriber = transcriber
    self.observer = observer
    self.summarizer = summarizer
    self.retryPolicy = retryPolicy
    self.sleep = sleep
    self.now = now
    self.onJobUpdate = onJobUpdate
    self.maxInlineWaitSeconds = maxInlineWaitSeconds
  }

  public func processSegment(
    segmentID: UUID,
    audioData: Data?,
    frameDataList: [Data] = [],
    baseOffsetMs: Int64 = 0
  ) async -> Outcome {
    var outcome = Outcome(jobs: [], transcript: nil, observations: [], summary: nil)
    if let audioData {
      await runTranscriptionAndSummary(
        segmentID: segmentID, audioData: audioData, baseOffsetMs: baseOffsetMs,
        existing: nil, into: &outcome)
    }
    if let observer, !frameDataList.isEmpty {
      await runVision(
        segmentID: segmentID, observer: observer, frames: frameDataList, existing: nil,
        into: &outcome)
    }
    return outcome
  }

  /// retryScheduled のジョブを、同じ ID と試行回数のまま再開する。
  /// 文字起こしが成功すれば、続けて要約も実行する。
  /// 再開に必要な入力が無ければ、ジョブを inputMissing で終端失敗にする。
  public func resume(job: ProcessingJob, input: SegmentProcessingInput) async -> Outcome {
    var outcome = Outcome(jobs: [], transcript: nil, observations: [], summary: nil)
    switch job.stage {
    case .transcription:
      guard let audioData = input.audioData else {
        outcome.jobs.append(failInputMissing(job))
        return outcome
      }
      await runTranscriptionAndSummary(
        segmentID: job.segmentID, audioData: audioData, baseOffsetMs: input.baseOffsetMs,
        existing: job, into: &outcome)
    case .summary:
      guard let transcript = input.transcript else {
        outcome.jobs.append(failInputMissing(job))
        return outcome
      }
      let (summaryJob, summary) = await runJob(
        stage: .summary, segmentID: job.segmentID, existing: job
      ) {
        try await summarizer.summarize(transcript: transcript)
      }
      outcome.jobs.append(summaryJob)
      outcome.transcript = transcript
      outcome.summary = summary
    case .vision:
      guard let observer, !input.frameDataList.isEmpty else {
        outcome.jobs.append(failInputMissing(job))
        return outcome
      }
      await runVision(
        segmentID: job.segmentID, observer: observer, frames: input.frameDataList,
        existing: job, into: &outcome)
    }
    return outcome
  }

  private func runTranscriptionAndSummary(
    segmentID: UUID,
    audioData: Data,
    baseOffsetMs: Int64,
    existing: ProcessingJob?,
    into outcome: inout Outcome
  ) async {
    let (job, transcript) = await runJob(
      stage: .transcription, segmentID: segmentID, existing: existing
    ) {
      try await transcriber.transcribe(
        segmentID: segmentID, audioData: audioData, baseOffsetMs: baseOffsetMs)
    }
    outcome.jobs.append(job)
    outcome.transcript = transcript
    if let transcript {
      let (summaryJob, summary) = await runJob(
        stage: .summary, segmentID: segmentID, existing: nil
      ) {
        try await summarizer.summarize(transcript: transcript)
      }
      outcome.jobs.append(summaryJob)
      outcome.summary = summary
    } else if job.status == .failed {
      // 文字起こしが終端失敗したときだけ要約を blocked にする。
      // 後回し（retryScheduled）のときは、再開して成功した時点で要約ジョブを作る。
      var blocked = ProcessingJob(
        id: UUID(), segmentID: segmentID, stage: .summary, status: .blocked)
      blocked.errorCode = "transcriptionFailed"
      onJobUpdate?(blocked)
      outcome.jobs.append(blocked)
    }
  }

  private func runVision(
    segmentID: UUID,
    observer: any VisionObserving,
    frames: [Data],
    existing: ProcessingJob?,
    into outcome: inout Outcome
  ) async {
    // 途中フレームまでの観測は、ジョブが最終失敗しても部分結果として残す。
    var partialObservations: [FrameObservation] = []
    let (visionJob, observations) = await runJob(
      stage: .vision, segmentID: segmentID, existing: existing
    ) {
      partialObservations = []
      for frame in frames {
        partialObservations.append(contentsOf: try await observer.observe(frameData: frame))
      }
      return partialObservations
    }
    outcome.jobs.append(visionJob)
    outcome.observations = observations ?? partialObservations
  }

  private func failInputMissing(_ job: ProcessingJob) -> ProcessingJob {
    var failed = job
    failed.status = .failed
    failed.errorCode = "inputMissing"
    failed.nextRetryAt = nil
    onJobUpdate?(failed)
    return failed
  }

  /// 永続化しても原因を区別できる安定したコードにする。
  /// CaptureError.streamFailed は理由まで含める。
  private static func errorCode(for error: Error) -> String {
    if let speechError = error as? SpeechTranscriptionError {
      switch speechError {
      case .recognizerUnavailable:
        return "speechRecognizerUnavailable"
      case .onDeviceRecognitionUnavailable:
        return "onDeviceRecognitionUnavailable"
      case .audioFormatUnavailable:
        return "audioFormatUnavailable"
      }
    }
    if let captureError = error as? CaptureError {
      switch captureError {
      case .streamFailed(let reason):
        return "streamFailed:\(reason)"
      case .permissionDenied(let permission):
        return "permissionDenied:\(permission.rawValue)"
      case .notConnected:
        return "notConnected"
      case .notStreaming:
        return "notStreaming"
      case .alreadyConnected:
        return "alreadyConnected"
      }
    }
    return String(describing: type(of: error))
  }

  private func runJob<T>(
    stage: ProcessingStage,
    segmentID: UUID,
    existing: ProcessingJob?,
    operation: () async throws -> T
  ) async -> (ProcessingJob, T?) {
    var job =
      existing
      ?? ProcessingJob(id: UUID(), segmentID: segmentID, stage: stage, status: .running)
    job.status = .running
    job.nextRetryAt = nil
    onJobUpdate?(job)
    // 再開時は、これまでに終わった試行の回数を引き継ぐ。
    var attempt = job.attempts
    var waitedInline = 0.0
    while true {
      if Task.isCancelled {
        // キャンセルは失敗ではない。再試行予定に戻し、試行回数も増やさない
        // （バックグラウンド移行などで止めたジョブが終端失敗にならないように）。
        job.status = .retryScheduled
        job.attempts = attempt
        job.errorCode = "cancelled"
        job.nextRetryAt = nil
        onJobUpdate?(job)
        return (job, nil)
      }
      attempt += 1
      do {
        let value = try await operation()
        job.status = .succeeded
        job.attempts = attempt
        job.nextRetryAt = nil
        job.errorCode = nil
        onJobUpdate?(job)
        return (job, value)
      } catch {
        if Task.isCancelled || error is CancellationError {
          job.status = .retryScheduled
          job.attempts = attempt - 1
          job.errorCode = "cancelled"
          job.nextRetryAt = nil
          onJobUpdate?(job)
          return (job, nil)
        }
        job.attempts = attempt
        job.errorCode = Self.errorCode(for: error)
        if error is NonRetryableError {
          job.status = .failed
          job.nextRetryAt = nil
          onJobUpdate?(job)
          return (job, nil)
        }
        if retryPolicy.canRetry(completedAttempts: attempt) {
          job.status = .retryScheduled
          let delay = retryPolicy.delaySeconds(forAttempt: attempt)
          job.nextRetryAt = now().addingTimeInterval(delay)
          onJobUpdate?(job)
          guard waitedInline + delay <= maxInlineWaitSeconds else {
            // 長い待ちは処理の中で行わない。保存した状態のまま一度抜ける。
            return (job, nil)
          }
          await sleep(delay)
          waitedInline += delay
          job.status = .running
          job.nextRetryAt = nil
          onJobUpdate?(job)
        } else {
          job.status = .failed
          job.nextRetryAt = nil
          onJobUpdate?(job)
          return (job, nil)
        }
      }
    }
  }
}
