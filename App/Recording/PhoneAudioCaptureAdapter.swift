// iPhone 内蔵マイクの音声アダプタ（PR 03）。
// AVAudioEngine の入力タップから受けた音声を、AVAudioConverter で
// mono / Int16 PCM（宣言どおり audio/L16）へ変換してチャンクとして流す。
// 出力形式はパイプライン標準の 16 kHz / mono / Int16 PCM に統一する
// （SpeechTranscriberAdapter の想定と一致させる。入力レートからは再サンプルする）。
// マイク権限の要求は呼び出し側（RecordingView）が開始前に行い、
// ここでは拒否済みの場合に開始を弾く。変換できない形式は無言で捨てず、
// streamFailed イベントと型付きエラーで表面化させる。

import AVFoundation
import LifeLogInfrastructure

final class PhoneAudioCaptureAdapter: CaptureAdapter {
  private let engine = AVAudioEngine()
  private var handlers: [(CaptureEvent) -> Void] = []
  private var dataHandler: ((Data) -> Void)?
  private var converter: AVAudioConverter?
  private var targetFormat: AVAudioFormat?
  private var sequence = 0
  private(set) var isConnected = false
  private(set) var isStreaming = false

  func addEventHandler(_ handler: @escaping (CaptureEvent) -> Void) {
    handlers.append(handler)
  }

  func setDataHandler(_ handler: ((Data) -> Void)?) {
    dataHandler = handler
  }

  private func emit(_ event: CaptureEvent) {
    for handler in handlers {
      handler(event)
    }
  }

  func connect() throws {
    guard !isConnected else { throw CaptureError.alreadyConnected }
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playAndRecord, mode: .default, options: [.duckOthers])
    try session.setActive(true)
    isConnected = true
    emit(.connected(deviceName: "iPhone"))
  }

  func disconnect() {
    if isStreaming {
      stopStreaming()
    }
    try? AVAudioSession.sharedInstance().setActive(
      false, options: [.notifyOthersOnDeactivation])
    guard isConnected else { return }
    isConnected = false
    emit(.disconnected(reason: "userRequested"))
  }

  func startStreaming() throws {
    guard isConnected else { throw CaptureError.notConnected }
    if AVAudioApplication.shared.recordPermission == .denied {
      emit(.permissionDenied(.microphone))
      throw CaptureError.permissionDenied(.microphone)
    }
    let input = engine.inputNode
    let inputFormat = input.outputFormat(forBus: 0)
    guard
      let target = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16_000,
        channels: 1,
        interleaved: true
      ),
      let converter = AVAudioConverter(from: inputFormat, to: target)
    else {
      emit(.streamFailed(reason: "audioFormatUnsupported"))
      throw CaptureError.streamFailed(reason: "audioFormatUnsupported")
    }
    self.converter = converter
    self.targetFormat = target
    input.removeTap(onBus: 0)
    input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) {
      [weak self] buffer, _ in
      guard let self, let converter = self.converter, let target = self.targetFormat
      else { return }
      guard
        let out = AVAudioPCMBuffer(
          pcmFormat: target, frameCapacity: AVAudioFrameCount(buffer.frameLength) + 1024)
      else { return }
      var consumed = false
      var conversionError: NSError?
      let status = converter.convert(to: out, error: &conversionError) { _, inStatus in
        if consumed {
          inStatus.pointee = .noDataNow
          return nil
        }
        consumed = true
        inStatus.pointee = .haveData
        return buffer
      }
      if status == .error {
        self.emit(.streamFailed(reason: "audioConversionFailed"))
        return
      }
      guard let channel = out.int16ChannelData?[0] else { return }
      let data = Data(
        bytes: channel,
        count: Int(out.frameLength) * MemoryLayout<Int16>.size
      )
      self.dataHandler?(data)
      self.sequence += 1
      self.emit(.frameReceived(sequence: self.sequence, byteCount: data.count))
    }
    engine.prepare()
    try engine.start()
    isStreaming = true
    emit(.streamingStarted)
  }

  func stopStreaming() {
    guard isStreaming else { return }
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    converter = nil
    targetFormat = nil
    isStreaming = false
    emit(.streamingStopped)
  }

  func capturePhoto() throws -> Int {
    throw CaptureError.streamFailed(reason: "photoNotSupportedOnAudioAdapter")
  }
}
