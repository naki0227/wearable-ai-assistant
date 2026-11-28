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

  public init(observations: [FrameObservation] = [FrameObservation(label: "desk", confidence: 0.9)])
  {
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
