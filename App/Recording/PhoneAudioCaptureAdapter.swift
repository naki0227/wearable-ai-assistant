// iPhone 内蔵マイクの音声アダプタ（PR 03）。
// AVAudioEngine の入力タップから PCM (Float32, チャンネル 0) をチャンクとして流す。
// 区間ファイルは生 PCM のため、再生・文字起こし形式への変換は PR 05 で扱う。
// マイク権限のプロンプトはエンジン開始時に OS が出す。拒否済みの場合は開始前に弾く。

import AVFoundation
import LifeLogInfrastructure

final class PhoneAudioCaptureAdapter: CaptureAdapter {
  private let engine = AVAudioEngine()
  private var handlers: [(CaptureEvent) -> Void] = []
  private var dataHandler: ((Data) -> Void)?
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
    let format = input.outputFormat(forBus: 0)
    input.removeTap(onBus: 0)
    input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
      guard let self, let channel = buffer.floatChannelData?[0] else { return }
      let data = Data(
        bytes: channel,
        count: Int(buffer.frameLength) * MemoryLayout<Float>.size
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
    isStreaming = false
    emit(.streamingStopped)
  }

  func capturePhoto() throws -> Int {
    throw CaptureError.streamFailed(reason: "photoNotSupportedOnAudioAdapter")
  }
}
