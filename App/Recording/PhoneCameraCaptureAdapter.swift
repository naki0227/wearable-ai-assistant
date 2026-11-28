import AVFoundation
import CoreImage
import Foundation
import LifeLogInfrastructure

/// iPhone カメラ入力アダプタ（実キャプチャ、コンパイル検証済み・実機未検証）。
///
/// v1 はフレームストリーム方式: AVCaptureVideoDataOutput のフレームを
/// 約 0.5 秒間隔で JPEG 化してデータとして流す（kind=video, ext=jpg）。
/// H.264 の動画ファイル化は後続で AVAssetWriter へ差し替える前提で、
/// 区間分割・manifest の経路は音声と同じ Coordinator を使う。
final class PhoneCameraCaptureAdapter: NSObject, CaptureAdapter {
  private let session = AVCaptureSession()
  private let sessionQueue = DispatchQueue(label: "wearablelifelog.camera.session")
  private let delegateQueue = DispatchQueue(label: "wearablelifelog.camera.frames")
  private let ciContext = CIContext()
  private var handlers: [(CaptureEvent) -> Void] = []
  private var dataHandler: ((Data) -> Void)?
  private var configured = false
  private var frameSequence = 0
  private var lastEmission = Date.distantPast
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
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .denied, .restricted:
      emit(.permissionDenied(.camera))
      throw CaptureError.permissionDenied(.camera)
    default:
      break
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
    isConnected = true
    emit(.connected(deviceName: "iPhone Camera"))
  }

  func disconnect() {
    if isStreaming {
      stopStreaming()
    }
    isConnected = false
    emit(.disconnected(reason: "userRequested"))
  }

  func startStreaming() throws {
    guard isConnected else { throw CaptureError.notConnected }
    isStreaming = true
    emit(.streamingStarted)
    sessionQueue.async { [session] in
      if !session.isRunning {
        session.startRunning()
      }
    }
  }

  func stopStreaming() {
    guard isStreaming else { return }
    isStreaming = false
    sessionQueue.async { [session] in
      if session.isRunning {
        session.stopRunning()
      }
    }
    emit(.streamingStopped)
  }

  /// フレームストリーム方式では単発写真は未対応（直近フレームが区間に入る）。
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
    dataHandler?(jpeg)
    emit(.frameReceived(sequence: frameSequence, byteCount: jpeg.count))
  }
}
