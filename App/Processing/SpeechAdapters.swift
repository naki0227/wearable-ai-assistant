import AVFoundation
import Foundation
import LifeLogDomain
import LifeLogInfrastructure
import Speech

/// continuation を一度だけ再開するための箱。認識コールバックは最終結果の
/// 後にもエラーで呼ばれ得るため、二重 resume（ランタイムトラップ）を防ぐ。
private final class ResumeOnceBox<T>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<T, Error>?
  private var resumed = false
  private var task: SFSpeechRecognitionTask?

  func setContinuation(_ continuation: CheckedContinuation<T, Error>) {
    lock.lock()
    self.continuation = continuation
    lock.unlock()
  }

  func setTask(_ task: SFSpeechRecognitionTask) {
    lock.lock()
    self.task = task
    lock.unlock()
  }

  func resume(returning value: T) {
    finish { $0.resume(returning: value) }
  }

  func resume(throwing error: Error) {
    finish { $0.resume(throwing: error) }
  }

  func cancel() {
    lock.lock()
    let task = self.task
    lock.unlock()
    task?.cancel()
    resume(throwing: CancellationError())
  }

  private func finish(_ body: (CheckedContinuation<T, Error>) -> Void) {
    lock.lock()
    guard !resumed, let continuation else {
      lock.unlock()
      return
    }
    resumed = true
    self.continuation = nil
    lock.unlock()
    body(continuation)
  }
}

/// 単純な非同期セマフォ（読み上げの直列化用）。
private final class AsyncSemaphore: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Int
  private var waiters: [CheckedContinuation<Void, Never>] = []

  init(value: Int) {
    self.value = value
  }

  func wait() async {
    await withCheckedContinuation { continuation in
      lock.lock()
      if value > 0 {
        value -= 1
        lock.unlock()
        continuation.resume()
      } else {
        waiters.append(continuation)
        lock.unlock()
      }
    }
  }

  func signal() {
    lock.lock()
    if waiters.isEmpty {
      value += 1
      lock.unlock()
    } else {
      let waiter = waiters.removeFirst()
      lock.unlock()
      waiter.resume()
    }
  }
}

/// 音声認識アダプタ固有のエラー。待っても直らない失敗は NonRetryableError に
/// して、パイプラインが無駄な再試行をしないようにする。
enum SpeechTranscriptionError: Error, NonRetryableError {
  case recognizerUnavailable
  case onDeviceRecognitionUnavailable
}

/// SFSpeechRecognizer による文字起こしアダプタ（コンパイル検証済み・実機未検証）。
///
/// 計画書の方針に従い、認識は端末内で必須とし、クラウドへは送らない
/// （requiresOnDeviceRecognition = true、非対応環境では失敗にする）。
/// 区間ファイルは生 PCM（audio/L16）のため、認識前に WAV へ包み直す。
/// 将来の SpeechAnalyzer（iOS 26）への差し替え先として Transcribing 境界の背後に置く。
final class SpeechTranscriberAdapter: Transcribing {
  private let locale: Locale
  private let sampleRate: Double
  private let channels: AVAudioChannelCount
  private let timeoutSeconds: UInt64 = 120

  init(locale: Locale = Locale(identifier: "ja_JP"), sampleRate: Double = 16_000, channels: AVAudioChannelCount = 1) {
    self.locale = locale
    self.sampleRate = sampleRate
    self.channels = channels
  }

  func transcribe(segmentID: UUID, audioData: Data, baseOffsetMs: Int64) async throws
    -> Transcript
  {
    if audioData.isEmpty {
      // 空区間は認識対象なしとして扱い、無駄な再試行を避ける。
      return Transcript(segmentID: segmentID, segments: [])
    }
    guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
      throw SpeechTranscriptionError.recognizerUnavailable
    }
    guard recognizer.supportsOnDeviceRecognition else {
      throw SpeechTranscriptionError.onDeviceRecognitionUnavailable
    }
    let wavURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("lifelog-transcribe-\(segmentID.uuidString)-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: wavURL) }
    try writeWAV(pcmData: audioData, to: wavURL)

    let request = SFSpeechURLRecognitionRequest(url: wavURL)
    request.shouldReportPartialResults = false
    request.requiresOnDeviceRecognition = true

    let result = try await withThrowingTaskGroup(of: SFSpeechRecognitionResult.self) { group in
      group.addTask {
        try await self.recognizeOnce(recognizer: recognizer, request: request)
      }
      group.addTask {
        try await Task.sleep(nanoseconds: self.timeoutSeconds * 1_000_000_000)
        throw CaptureError.streamFailed(reason: "speechTimeout")
      }
      do {
        let first = try await group.next()!
        group.cancelAll()
        return first
      } catch {
        group.cancelAll()
        throw error
      }
    }
    let segments = result.bestTranscription.segments.map { segment in
      TranscriptSegment(
        startOffsetMs: baseOffsetMs + Int64(segment.timestamp * 1_000),
        endOffsetMs: baseOffsetMs + Int64((segment.timestamp + segment.duration) * 1_000),
        text: segment.substring
      )
    }
    return Transcript(segmentID: segmentID, segments: segments)
  }

  private func recognizeOnce(
    recognizer: SFSpeechRecognizer,
    request: SFSpeechURLRecognitionRequest
  ) async throws -> SFSpeechRecognitionResult {
    let box = ResumeOnceBox<SFSpeechRecognitionResult>()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        box.setContinuation(continuation)
        let task = recognizer.recognitionTask(with: request) { result, error in
          if let error {
            box.resume(throwing: error)
          } else if let result, result.isFinal {
            box.resume(returning: result)
          }
        }
        box.setTask(task)
      }
    } onCancel: {
      box.cancel()
    }
  }

  /// 生 PCM（Int16 リトルエンディアン）を WAV ファイルに書き出す。
  /// コピー長は確保したフレーム数に合わせる（奇数バイトで溢れさせない）。
  private func writeWAV(pcmData: Data, to url: URL) throws {
    guard
      let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: sampleRate,
        channels: channels,
        interleaved: true
      )
    else {
      throw CaptureError.streamFailed(reason: "audioFormatUnavailable")
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let bytesPerFrame = MemoryLayout<Int16>.size * Int(channels)
    let frameCount = AVAudioFrameCount(pcmData.count / bytesPerFrame)
    guard frameCount > 0,
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)
    else {
      throw CaptureError.streamFailed(reason: "audioBufferUnavailable")
    }
    buffer.frameLength = frameCount
    if let channelData = buffer.int16ChannelData {
      pcmData.withUnsafeBytes { raw in
        if let base = raw.baseAddress {
          memcpy(channelData[0], base, Int(frameCount) * bytesPerFrame)
        }
      }
    }
    try file.write(from: buffer)
  }
}

/// AVSpeechSynthesizer による読み上げアダプタ（コンパイル検証済み・実機未検証）。
/// 発話は直列化し、継続は発話単位で管理する（並行呼び出しで失われない）。
final class SpeechSynthesisAdapter: NSObject, Speaking, AVSpeechSynthesizerDelegate {
  private let synthesizer = AVSpeechSynthesizer()
  private let semaphore = AsyncSemaphore(value: 1)
  private let lock = NSLock()
  private var continuations: [ObjectIdentifier: CheckedContinuation<Void, Error>] = [:]

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  func speak(text: String) async throws {
    await semaphore.wait()
    defer { semaphore.signal() }
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = AVSpeechSynthesisVoice(language: "ja-JP")
    let key = ObjectIdentifier(utterance)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      lock.lock()
      continuations[key] = continuation
      lock.unlock()
      synthesizer.speak(utterance)
    }
  }

  private func finish(_ utterance: AVSpeechUtterance, error: Error?) {
    lock.lock()
    let continuation = continuations.removeValue(forKey: ObjectIdentifier(utterance))
    lock.unlock()
    if let error {
      continuation?.resume(throwing: error)
    } else {
      continuation?.resume()
    }
  }

  func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
  ) {
    finish(utterance, error: nil)
  }

  func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance
  ) {
    finish(utterance, error: CaptureError.streamFailed(reason: "speechCancelled"))
  }
}
