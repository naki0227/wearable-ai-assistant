import AVFoundation
import Foundation
import LifeLogDomain
import LifeLogInfrastructure
import Speech

/// SFSpeechRecognizer による文字起こしアダプタ（コンパイル検証済み・実機未検証）。
///
/// 区間ファイルは生 PCM（audio/L16）のため、認識前に WAV へ包み直してから
/// ファイルベースの認識リクエストへ渡す。将来の SpeechAnalyzer（iOS 26）
/// への差し替え先として Transcribing 境界の背後に置く。
final class SpeechTranscriberAdapter: Transcribing {
  private let locale: Locale
  private let sampleRate: Double
  private let channels: AVAudioChannelCount

  init(locale: Locale = Locale(identifier: "ja_JP"), sampleRate: Double = 16_000, channels: AVAudioChannelCount = 1) {
    self.locale = locale
    self.sampleRate = sampleRate
    self.channels = channels
  }

  func transcribe(segmentID: UUID, audioData: Data, baseOffsetMs: Int64) async throws
    -> Transcript
  {
    guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
      throw CaptureError.streamFailed(reason: "speechRecognizerUnavailable")
    }
    let wavURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("lifelog-transcribe-\(segmentID.uuidString).wav")
    defer { try? FileManager.default.removeItem(at: wavURL) }
    try writeWAV(pcmData: audioData, to: wavURL)

    let request = SFSpeechURLRecognitionRequest(url: wavURL)
    request.shouldReportPartialResults = false
    let result: SFSpeechRecognitionResult = try await withCheckedThrowingContinuation {
      continuation in
      recognizer.recognitionTask(with: request) { result, error in
        if let error {
          continuation.resume(throwing: error)
        } else if let result, result.isFinal {
          continuation.resume(returning: result)
        }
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

  /// 生 PCM（Int16 リトルエンディアン）を WAV ファイルに書き出す。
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
    let frameCount = AVAudioFrameCount(pcmData.count / MemoryLayout<Int16>.size / Int(channels))
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
      throw CaptureError.streamFailed(reason: "audioBufferUnavailable")
    }
    buffer.frameLength = frameCount
    if let channelData = buffer.int16ChannelData {
      pcmData.withUnsafeBytes { raw in
        if let base = raw.baseAddress {
          memcpy(channelData[0], base, pcmData.count)
        }
      }
    }
    try file.write(from: buffer)
  }
}

/// AVSpeechSynthesizer による読み上げアダプタ（コンパイル検証済み・実機未検証）。
final class SpeechSynthesisAdapter: NSObject, Speaking, AVSpeechSynthesizerDelegate {
  private let synthesizer = AVSpeechSynthesizer()
  private var continuation: CheckedContinuation<Void, Error>?

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  func speak(text: String) async throws {
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = AVSpeechSynthesisVoice(language: "ja-JP")
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      self.continuation = continuation
      synthesizer.speak(utterance)
    }
  }

  func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
  ) {
    continuation?.resume()
    continuation = nil
  }

  func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance
  ) {
    continuation?.resume(throwing: CaptureError.streamFailed(reason: "speechCancelled"))
    continuation = nil
  }
}
