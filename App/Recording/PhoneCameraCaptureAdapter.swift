import AVFoundation
import CoreImage
import Foundation
import LifeLogInfrastructure

/// iPhone カメラ入力アダプタ（実キャプチャ、コンパイル検証済み・実機未検証）。
///
/// v1 はフレームストリーム方式: AVCaptureVideoDataOutput のフレームを
/// 約 0.5 秒間隔で JPEG 化してデータとして流す（kind=frame）。
/// 区間ファイルは「JPEG フレーム列コンテナ」: 1 区間ファイルに複数 JPEG が
/// 連結される形式で、フレームの切り出しは JPEG マーカーで行う（PR 05）。
/// 音声は含まない。H.264 の動画ファイル化は後続で AVAssetWriter へ差し替える。
///
/// 並行性: 状態とハンドラはロックで保護し、配送はスナップショットを
/// ロックの外で行う。フレーム系のカウンタは delegateQueue 専用。
/// セッションの開始・停止は sessionQueue で直列化されるため、状態遷移と
/// 実セッションの間には短い遅延があり得る（フレーム配送は状態を見て弾く）。
final class PhoneCameraCaptureAdapter: NSObject, CaptureAdapter {
  private let session = AVCaptureSession()
  private let sessionQueue = DispatchQueue(label: "wearablelifelog.camera.session")
  private let delegateQueue = DispatchQueue(label: "wearablelifelog.camera.frames")
  private let ciContext = CIContext()
  private let lock = NSLock()
  private var handlers: [(CaptureEvent) -> Void] = []
  private var dataHandler: ((Data) -> Void)?
  private var configured = false
  private var _isConnected = false
  private var _isStreaming = false
  // 以下は delegateQueue 専用
  private var frameSequence = 0
  private var lastEmission = Date.distantPast

  var isConnected: Bool {
    lock.lock()
    defer { lock.unlock() }
    return _isConnected
  }

  var isStreaming: Bool {
    lock.lock()
    defer { lock.unlock() }
    return _isStreaming
  }

  func addEventHandler(_ handler: @escaping (CaptureEvent) -> Void) {
    lock.lock()
    handlers.append(handler)
    lock.unlock()
  }

  func setDataHandler(_ handler: ((Data) -> Void)?) {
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

  func connect() throws {
    lock.lock()
    let already = _isConnected
    lock.unlock()
    guard !already else { throw CaptureError.alreadyConnected }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      break
    case .notDetermined:
      // 同期プロトコルへの橋渡しとして、許可ダイアログの結果を待つ。
      let semaphore = DispatchSemaphore(value: 0)
      var granted = false
      AVCaptureDevice.requestAccess(for: .video) { result in
        granted = result
        semaphore.signal()
      }
      semaphore.wait()
      guard granted else {
        emit(.permissionDenied(.camera))
        throw CaptureError.permissionDenied(.camera)
      }
    default:
      emit(.permissionDenied(.camera))
      throw CaptureError.permissionDenied(.camera)
    }
    if !configured {
      session.beginConfiguration()
      session.sessionPreset = .medium
      guard
        let device = AVCaptureDevice.default(
          .builtInWideAngleCamera, for: .video, position: .back),
        let input = try? AVCaptureDeviceInput(device: device),
        session.canAddInput(input)
      else {
        session.commitConfiguration()
        throw CaptureError.streamFailed(reason: "cameraUnavailable")
      }
      session.addInput(input)
      let output = AVCaptureVideoDataOutput()
      output.videoSettings = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
      ]
      output.alwaysDiscardsLateVideoFrames = true
      output.setSampleBufferDelegate(self, queue: delegateQueue)
      guard session.canAddOutput(output) else {
        session.commitConfiguration()
        throw CaptureError.streamFailed(reason: "cameraOutputUnavailable")
      }
      session.addOutput(output)
      session.commitConfiguration()
      configured = true
    }
    lock.lock()
    _isConnected = true
    lock.unlock()
    emit(.connected(deviceName: "iPhone Camera"))
  }

  func disconnect() {
    if isStreaming {
      stopStreaming()
    }
    lock.lock()
    let wasConnected = _isConnected
    _isConnected = false
    lock.unlock()
    if wasConnected {
      emit(.disconnected(reason: "userRequested"))
    }
  }

  func startStreaming() throws {
    guard isConnected else { throw CaptureError.notConnected }
    lock.lock()
    _isStreaming = true
    lock.unlock()
    emit(.streamingStarted)
    sessionQueue.async { [session] in
      if !session.isRunning {
        session.startRunning()
      }
    }
  }

  func stopStreaming() {
    lock.lock()
    guard _isStreaming else {
      lock.unlock()
      return
    }
    _isStreaming = false
    lock.unlock()
    sessionQueue.async { [session] in
      if session.isRunning {
        session.stopRunning()
      }
    }
    emit(.streamingStopped)
  }

  /// フレームストリーム方式では単発写真は未対応（フレームが区間に入る）。
  func capturePhoto() throws -> Int {
    throw CaptureError.streamFailed(reason: "photoUsesFrameStream")
  }
}

extension PhoneCameraCaptureAdapter: AVCaptureVideoDataOutputSampleBufferDelegate {
  func captureOutput(
    _ output: AVCaptureOutput,
    didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    guard isStreaming else { return }
    let now = Date()
    guard now.timeIntervalSince(lastEmission) >= 0.5 else { return }
    guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    let image = CIImage(cvPixelBuffer: pixelBuffer)
    guard
      let jpeg = ciContext.jpegRepresentation(
        of: image, colorSpace: CGColorSpaceCreateDeviceRGB(),
        options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.6]
      )
    else { return }
    lastEmission = now
    frameSequence += 1
    lock.lock()
    let handler = dataHandler
    lock.unlock()
    handler?(jpeg)
    emit(.frameReceived(sequence: frameSequence, byteCount: jpeg.count))
  }
}
