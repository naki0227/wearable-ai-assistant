import Foundation
import LifeLogDomain
import LifeLogUseCases

/// このエラーを投げると、パイプラインは再試行せずにジョブを失敗にする。
/// 認識器が使えない・権限がない等、待っても直らない失敗に使う。
public protocol NonRetryableError: Error {}

/// 音声認識の決定的な失敗。App 側の Speech アダプタが投げる。
/// 利用者の対処がケースごとに違うため、errorCode でも区別する。
public enum SpeechTranscriptionError: Error, NonRetryableError, Sendable {
  case recognizerUnavailable
  case onDeviceRecognitionUnavailable
  case audioFormatUnavailable
}

/// 文字起こしの境界。実装は Speech フレームワーク（App 側）や Fake（テスト）。
/// 実装はどのスレッドから呼ばれても安全でなければならない。
public protocol Transcribing: Sendable {
  func transcribe(segmentID: UUID, audioData: Data, baseOffsetMs: Int64) async throws
    -> Transcript
}

/// 画像観測の境界。実装は Vision（App 側）や Fake（テスト）。
public protocol VisionObserving: Sendable {
  func observe(frameData: Data) async throws -> [FrameObservation]
}

/// 要約の境界。抽出型（UseCases）が標準実装。
public protocol Summarizing: Sendable {
  func summarize(transcript: Transcript) async throws -> SummaryResult
}

/// 読み上げの境界。実装は AVSpeechSynthesizer（App 側）や記録用 Fake（テスト）。
public protocol Speaking: Sendable {
  func speak(text: String) async throws
}

/// 抽出型要約を Summarizing 境界へ適合させる標準実装。
public struct ExtractiveSummarizerService: Summarizing {
  private let summarizer = ExtractiveSummarizer()
  private let maxSentences: Int

  public init(maxSentences: Int = 3) {
    self.maxSentences = maxSentences
  }

  public func summarize(transcript: Transcript) async throws -> SummaryResult {
    summarizer.summarize(transcript, maxSentences: maxSentences)
  }
}

public enum FakeProcessingError: Error, Sendable {
  case stub
}

/// テスト・先行開発用の文字起こし Fake。固定文を1区間として返す。
/// この Fake の成功は実音声認識の成功ではない（計画書の報告ルール）。
public struct FakeTranscriber: Transcribing {
  public var text: String
  public var shouldFail: Bool

  public init(text: String = "これはテスト用の文字起こしです。", shouldFail: Bool = false) {
    self.text = text
    self.shouldFail = shouldFail
  }

  public func transcribe(segmentID: UUID, audioData: Data, baseOffsetMs: Int64) async throws
    -> Transcript
  {
    if shouldFail { throw FakeProcessingError.stub }
    return Transcript(
      segmentID: segmentID,
      segments: [
        TranscriptSegment(
          startOffsetMs: baseOffsetMs, endOffsetMs: baseOffsetMs + 1_000, text: text)
      ]
    )
  }
}

/// テスト・先行開発用の画像観測 Fake。
public struct FakeVisionObserver: VisionObserving {
  public var observations: [FrameObservation]

  public init(observations: [FrameObservation] = [FrameObservation(label: "desk", confidence: 0.9)]) {
    self.observations = observations
  }

  public func observe(frameData: Data) async throws -> [FrameObservation] {
    observations
  }
}

/// 読み上げの記録用 Fake（テスト）。
public final class RecordingSpeaker: Speaking, @unchecked Sendable {
  private let lock = NSLock()
  private var _spokenTexts: [String] = []

  public var spokenTexts: [String] {
    lock.lock()
    defer { lock.unlock() }
    return _spokenTexts
  }

  public init() {}

  public func speak(text: String) async throws {
    lock.lock()
    _spokenTexts.append(text)
    lock.unlock()
  }
}

/// 処理パイプライン。1セグメントについて 文字起こし → 要約、画像観測 を
/// ジョブとして実行し、再試行ポリシーに従って失敗を扱う。
/// ジョブの最終状態と成果物を返す。途中状態（retryScheduled を含む）は
/// onJobUpdate で都度通知するので、永続化と復旧は呼び出し側がそれで行う。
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

  public init(
    transcriber: any Transcribing,
    observer: (any VisionObserving)? = nil,
    summarizer: any Summarizing = ExtractiveSummarizerService(),
    retryPolicy: RetryPolicy = RetryPolicy(),
    sleep: @escaping @Sendable (Double) async -> Void = { seconds in
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    },
    now: @escaping @Sendable () -> Date = { Date() },
    onJobUpdate: (@Sendable (ProcessingJob) -> Void)? = nil
  ) {
    self.transcriber = transcriber
    self.observer = observer
    self.summarizer = summarizer
    self.retryPolicy = retryPolicy
    self.sleep = sleep
    self.now = now
    self.onJobUpdate = onJobUpdate
  }

  public func processSegment(
    segmentID: UUID,
    audioData: Data?,
    frameDataList: [Data] = [],
    baseOffsetMs: Int64 = 0
  ) async -> Outcome {
    var outcome = Outcome(jobs: [], transcript: nil, observations: [], summary: nil)

    if let audioData {
      let (job, transcript) = await runJob(stage: .transcription, segmentID: segmentID) {
        try await transcriber.transcribe(
          segmentID: segmentID, audioData: audioData, baseOffsetMs: baseOffsetMs)
      }
      outcome.jobs.append(job)
      outcome.transcript = transcript
      if let transcript {
        let (summaryJob, summary) = await runJob(stage: .summary, segmentID: segmentID) {
          try await summarizer.summarize(transcript: transcript)
        }
        outcome.jobs.append(summaryJob)
        outcome.summary = summary
      } else {
        var blocked = ProcessingJob(
          id: UUID(), segmentID: segmentID, stage: .summary, status: .blocked)
        blocked.errorCode = "transcriptionFailed"
        onJobUpdate?(blocked)
        outcome.jobs.append(blocked)
      }
    }

    if let observer, !frameDataList.isEmpty {
      // 途中フレームまでの観測は、ジョブが最終失敗しても部分結果として残す。
      var partialObservations: [FrameObservation] = []
      let (visionJob, observations) = await runJob(stage: .vision, segmentID: segmentID) {
        partialObservations = []
        for frame in frameDataList {
          partialObservations.append(
            contentsOf: try await observer.observe(frameData: frame))
        }
        return partialObservations
      }
      outcome.jobs.append(visionJob)
      outcome.observations = observations ?? partialObservations
    }

    return outcome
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
    operation: () async throws -> T
  ) async -> (ProcessingJob, T?) {
    var job = ProcessingJob(id: UUID(), segmentID: segmentID, stage: stage, status: .running)
    onJobUpdate?(job)
    var attempt = 0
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
          await sleep(delay)
          job.status = .running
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
