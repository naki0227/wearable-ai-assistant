import XCTest

@testable import LifeLogInfrastructure

final class CaptureAdapterTests: XCTestCase {
  func testConnectStartFramesAndPhoto() throws {
    let adapter = FakeCaptureAdapter()
    var events: [CaptureEvent] = []
    adapter.addEventHandler { events.append($0) }

    try adapter.connect()
    try adapter.startStreaming()
    XCTAssertTrue(adapter.emitFrame(byteCount: 100))
    XCTAssertTrue(adapter.emitFrame(byteCount: 120))
    let photoBytes = try adapter.capturePhoto()
    adapter.stopStreaming()
    adapter.disconnect()

    XCTAssertEqual(photoBytes, 2048)
    XCTAssertEqual(
      events,
      [
        .connected(deviceName: "Mock Glasses"),
        .streamingStarted,
        .frameReceived(sequence: 1, byteCount: 100),
        .frameReceived(sequence: 2, byteCount: 120),
        .photoCaptured(byteCount: 2048),
        .streamingStopped,
        .disconnected(reason: "userRequested"),
      ]
    )
  }

  func testStartWithoutConnectionThrows() {
    let adapter = FakeCaptureAdapter()
    XCTAssertThrowsError(try adapter.startStreaming()) { error in
      XCTAssertEqual(error as? CaptureError, .notConnected)
    }
  }

  func testDoubleConnectThrows() throws {
    let adapter = FakeCaptureAdapter()
    try adapter.connect()
    XCTAssertThrowsError(try adapter.connect()) { error in
      XCTAssertEqual(error as? CaptureError, .alreadyConnected)
    }
  }

  func testPermissionDeniedEmitsEventAndThrows() throws {
    let adapter = FakeCaptureAdapter(
      configuration: .init(cameraPermissionGranted: false)
    )
    var events: [CaptureEvent] = []
    adapter.addEventHandler { events.append($0) }
    try adapter.connect()
    XCTAssertThrowsError(try adapter.startStreaming()) { error in
      XCTAssertEqual(error as? CaptureError, .permissionDenied(.camera))
    }
    XCTAssertEqual(events.last, .permissionDenied(.camera))
    XCTAssertFalse(adapter.isStreaming)
  }

  func testStreamFailureReasonSurfaces() throws {
    let adapter = FakeCaptureAdapter(
      configuration: .init(streamFailureReason: "thermalHot")
    )
    var events: [CaptureEvent] = []
    adapter.addEventHandler { events.append($0) }
    try adapter.connect()
    XCTAssertThrowsError(try adapter.startStreaming()) { error in
      XCTAssertEqual(error as? CaptureError, .streamFailed(reason: "thermalHot"))
    }
    XCTAssertEqual(events.last, .streamFailed(reason: "thermalHot"))
  }

  func testDisconnectMidStreamStopsFrames() throws {
    let adapter = FakeCaptureAdapter()
    var events: [CaptureEvent] = []
    adapter.addEventHandler { events.append($0) }
    try adapter.connect()
    try adapter.startStreaming()
    XCTAssertTrue(adapter.emitFrame(byteCount: 10))
    adapter.simulateDisconnect(reason: "bluetoothLost")
    XCTAssertFalse(adapter.isStreaming)
    XCTAssertFalse(adapter.isConnected)
    XCTAssertFalse(adapter.emitFrame(byteCount: 10))
    XCTAssertEqual(events.last, .disconnected(reason: "bluetoothLost"))
  }

  func testPhotoRequiresStreaming() throws {
    let adapter = FakeCaptureAdapter()
    try adapter.connect()
    XCTAssertThrowsError(try adapter.capturePhoto()) { error in
      XCTAssertEqual(error as? CaptureError, .notStreaming)
    }
  }
}

extension CaptureAdapterTests {
  func testConcurrentEmitsAndReadsAreConsistent() throws {
    let adapter = FakeCaptureAdapter()
    let collectLock = NSLock()
    var sequences: [Int] = []
    adapter.addEventHandler { event in
      if case .frameReceived(let sequence, _) = event {
        collectLock.lock()
        sequences.append(sequence)
        collectLock.unlock()
      }
    }
    try adapter.connect()
    try adapter.startStreaming()
    DispatchQueue.concurrentPerform(iterations: 500) { _ in
      adapter.emitFrameData(Data([1]))
      _ = adapter.isStreaming
      _ = adapter.isConnected
    }
    XCTAssertEqual(sequences.count, 500)
    XCTAssertEqual(Set(sequences), Set(1...500))
    adapter.stopStreaming()
    adapter.disconnect()
  }
}
