// Meta Wearables DAT 実アダプタ（PR 04 本体、SDK 1.1.0）。
//
// API は SDK 1.1.0 の .swiftinterface と公式サンプルで確認した実在の型だけを使う
// （docs/research/meta-dat-sdk.md）。ビルド検証は macos-26 CI（dat-build）のみ。
// 実機での動作は未検証（docs/hardware-validation.md）。
//
// 接続の流れ: Wearables.configure → createSession(AutoDeviceSelector)
// → session.start → 権限確認（カメラ）→ addCamera → stream.start。
// フレームは videoFramePublisher から受け、約 2 fps に間引いて JPEG 化し、
// iPhone カメラと同じ「JPEG フレーム列」形式で dataHandler へ渡す。
// 写真は photoDataPublisher で届く実バイトを別チャンクとして渡す。

import Foundation
import LifeLogInfrastructure
import MWDATCamera
import MWDATCore
import UIKit

public final class MetaDATCaptureAdapter: CaptureAdapter, @unchecked Sendable {
  private let wearables: any WearablesInterface
  private let lock = NSLock()
  private var handlers: [(CaptureEvent) -> Void] = []
  private var dataHandler: ((Data) -> Void)?
  private var session: DeviceSession?
  private var camera: Camera?
  private var tokens: [any AnyListenerToken] = []
  private var stateTask: Task<Void, Never>?
  private var connected = false
  private var streaming = false
  private var sequence = 0
  private var lastFrameAt: Date?

  /// フレーム間引きの間隔（秒）。フレーム列コンテナの想定（約 0.5 秒/枚）に合わせる。
  private let frameInterval: TimeInterval = 0.5

  public init(wearables: any WearablesInterface = Wearables.shared) {
    self.wearables = wearables
  }

  public var isConnected: Bool {
    lock.lock()
    defer { lock.unlock() }
    return connected
  }

  public var isStreaming: Bool {
    lock.lock()
    defer { lock.unlock() }
    return streaming
  }

  public func addEventHandler(_ handler: @escaping (CaptureEvent) -> Void) {
    lock.lock()
    handlers.append(handler)
    lock.unlock()
  }

  public func setDataHandler(_ handler: ((Data) -> Void)?) {
    lock.lock()
    dataHandler = handler
    lock.unlock()
  }

  private func emit(_ event: CaptureEvent) {
    lock.lock()
    let snapshot = handlers
    lock.unlock()
    for handler in snapshot {
      handler(event)
    }
  }

  private func deliverData(_ data: Data) {
    lock.lock()
    let handler = dataHandler
    lock.unlock()
    handler?(data)
  }

  // MARK: - Connection

  public func connect() throws {
    lock.lock()
    if connected {
      lock.unlock()
      throw CaptureError.alreadyConnected
    }
    lock.unlock()

    try Wearables.configure()
    let session = try wearables.createSession(
      deviceSelector: AutoDeviceSelector(wearables: wearables))
    try session.start()

    lock.lock()
    self.session = session
    connected = true
    lock.unlock()

    stateTask = Task { [weak self] in
      for await state in session.stateStream() {
        guard let self else { return }
        if state == .stopped {
          self.handleSessionStopped()
        }
      }
    }
    emit(.connected(deviceName: "Ray-Ban Meta"))
  }

  private func handleSessionStopped() {
    lock.lock()
    let wasStreaming = streaming
    streaming = false
    connected = false
    lock.unlock()
    if wasStreaming {
      emit(.streamingStopped)
    }
    emit(.disconnected(reason: "sessionStopped"))
  }

  public func disconnect() {
    if isStreaming {
      stopStreaming()
    }
    lock.lock()
    let session = self.session
    let tokens = self.tokens
    let task = stateTask
    self.session = nil
    self.camera = nil
    self.tokens = []
    stateTask = nil
    let wasConnected = connected
    connected = false
    lock.unlock()

    task?.cancel()
    session?.stop()
    for token in tokens {
      Task { await token.cancel() }
    }
    if wasConnected {
      emit(.disconnected(reason: "userRequested"))
    }
  }

  // MARK: - Streaming

  public func startStreaming() throws {
    guard isConnected else { throw CaptureError.notConnected }
    if isStreaming { return }

    // 権限確認は非同期 API。プロトコルが同期のためセマフォで橋渡しする
    // （PhoneCameraCaptureAdapter と同じ方針。呼び出し側はメインスレッド以外）。
    let status = try runBlocking { [wearables] in
      var current = try await wearables.checkPermissionStatus(.camera)
      if current != .granted {
        current = try await wearables.requestPermission(.camera)
      }
      return current
    }
    guard status == .granted else {
      emit(.permissionDenied(.camera))
      throw CaptureError.permissionDenied(.camera)
    }

    lock.lock()
    let session = self.session
    lock.unlock()
    guard let session else { throw CaptureError.notConnected }

    let config = StreamConfiguration(
      videoCodec: .hvc1, resolution: .low, frameRate: 24)
    guard let camera = try session.addCamera(config: config) else {
      throw CaptureError.streamFailed(reason: "cameraUnavailable")
    }

    var newTokens: [any AnyListenerToken] = []
    newTokens.append(
      camera.stream.videoFramePublisher.listen { [weak self] frame in
        self?.handleVideoFrame(frame)
      })
    newTokens.append(
      camera.stream.photoDataPublisher.listen { [weak self] photo in
        guard let self else { return }
        self.deliverData(photo.data)
        self.emit(.photoCaptured(byteCount: photo.data.count))
      })
    newTokens.append(
      camera.stream.errorPublisher.listen { [weak self] error in
        guard let self else { return }
        if error == .permissionDenied {
          self.emit(.permissionDenied(.camera))
        } else {
          self.emit(.streamFailed(reason: Self.reason(for: error)))
        }
      })

    lock.lock()
    self.camera = camera
    tokens.append(contentsOf: newTokens)
    streaming = true
    sequence = 0
    lastFrameAt = nil
    lock.unlock()

    camera.stream.start()
    emit(.streamingStarted)
  }

  public func stopStreaming() {
    lock.lock()
    let camera = self.camera
    let tokens = self.tokens
    let wasStreaming = streaming
    self.camera = nil
    self.tokens = []
    streaming = false
    lock.unlock()

    camera?.stream.stop()
    camera?.stop()
    for token in tokens {
      Task { await token.cancel() }
    }
    if wasStreaming {
      emit(.streamingStopped)
    }
  }

  public func capturePhoto() throws -> Int {
    lock.lock()
    let camera = self.camera
    let streaming = self.streaming
    lock.unlock()
    guard streaming, let camera else { throw CaptureError.notStreaming }
    // 実バイトは photoDataPublisher から非同期に届き、photoCaptured イベントと
    // データチャンクで通知される。ここでは要求の受理だけを返す。
    guard camera.stream.capturePhoto(format: .jpeg) else {
      throw CaptureError.streamFailed(reason: "photoCaptureFailed")
    }
    return 0
  }

  // MARK: - Frames

  private func handleVideoFrame(_ frame: VideoFrame) {
    lock.lock()
    let now = Date()
    if let last = lastFrameAt, now.timeIntervalSince(last) < frameInterval {
      lock.unlock()
      return
    }
    lastFrameAt = now
    sequence += 1
    let currentSequence = sequence
    lock.unlock()

    guard let image = frame.makeUIImage(),
      let data = image.jpegData(compressionQuality: 0.7)
    else { return }
    deliverData(data)
    emit(.frameReceived(sequence: currentSequence, byteCount: data.count))
  }

  /// StreamError を manifest の gapReason にも使える安定した文字列へ写す。
  static func reason(for error: StreamError) -> String {
    switch error {
    case .thermalHot: return "thermalHot"
    case .batteryLow: return "batteryLow"
    case .peakPowerLimit: return "peakPowerLimit"
    case .hingesClosed: return "hingesClosed"
    case .deviceNotFound: return "deviceNotFound"
    case .deviceNotConnected: return "deviceNotConnected"
    case .timeout: return "timeout"
    case .videoStreamingError: return "videoStreamingError"
    case .audioStreamingError: return "audioStreamingError"
    case .photoCaptureFailed: return "photoCaptureFailed"
    case .permissionDenied: return "permissionDenied"
    case .internalError: return "internalError"
    default: return "streamError"
    }
  }

  // MARK: - Async bridge

  private func runBlocking<T: Sendable>(
    _ operation: @escaping @Sendable () async throws -> T
  ) throws -> T {
    let semaphore = DispatchSemaphore(value: 0)
    let box = BlockingResultBox<T>()
    Task {
      do {
        box.set(.success(try await operation()))
      } catch {
        box.set(.failure(error))
      }
      semaphore.signal()
    }
    semaphore.wait()
    return try box.get()
  }
}

private final class BlockingResultBox<T>: @unchecked Sendable {
  private let lock = NSLock()
  private var result: Result<T, Error>?

  func set(_ result: Result<T, Error>) {
    lock.lock()
    self.result = result
    lock.unlock()
  }

  func get() throws -> T {
    lock.lock()
    defer { lock.unlock() }
    guard let result else {
      throw CaptureError.streamFailed(reason: "blockingBridgeFailed")
    }
    return try result.get()
  }
}
