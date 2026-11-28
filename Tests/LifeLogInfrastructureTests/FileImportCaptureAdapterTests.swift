import XCTest

@testable import LifeLogInfrastructure

final class FileImportCaptureAdapterTests: XCTestCase {
  private var tempFile: URL!

  override func setUp() {
    super.setUp()
    tempFile = FileManager.default.temporaryDirectory
      .appendingPathComponent("lifelog-import-\(UUID().uuidString).bin")
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: tempFile)
    super.tearDown()
  }

  func testStreamsFileInChunks() throws {
    let content = Data("0123456789".utf8)
    try content.write(to: tempFile)
    let adapter = FileImportCaptureAdapter(fileURL: tempFile, chunkSize: 4)
    let collectLock = NSLock()
    var received = Data()
    var events: [CaptureEvent] = []
    adapter.addEventHandler { event in
      collectLock.lock()
      events.append(event)
      collectLock.unlock()
    }
    adapter.setDataHandler { chunk in
      collectLock.lock()
      received.append(chunk)
      collectLock.unlock()
    }

    try adapter.connect()
    try adapter.startStreaming()
    XCTAssertTrue(adapter.waitForImportCompletion(timeout: 5))

    XCTAssertEqual(received, content)
    XCTAssertEqual(
      events,
      [
        .connected(deviceName: tempFile.lastPathComponent),
        .streamingStarted,
        .frameReceived(sequence: 1, byteCount: 4),
        .frameReceived(sequence: 2, byteCount: 4),
        .frameReceived(sequence: 3, byteCount: 2),
      ]
    )
    XCTAssertTrue(adapter.isStreaming)
    adapter.stopStreaming()
    adapter.disconnect()
    XCTAssertFalse(adapter.isConnected)
  }

  func testMissingFileFailsConnect() {
    let adapter = FileImportCaptureAdapter(fileURL: tempFile)
    XCTAssertThrowsError(try adapter.connect()) { error in
      XCTAssertEqual(error as? CaptureError, .streamFailed(reason: "fileNotFound"))
    }
  }

  func testEmptyFileFailsWithStreamFailed() throws {
    try Data().write(to: tempFile)
    let adapter = FileImportCaptureAdapter(fileURL: tempFile, chunkSize: 4)
    var events: [CaptureEvent] = []
    adapter.addEventHandler { events.append($0) }
    try adapter.connect()
    try adapter.startStreaming()
    XCTAssertTrue(adapter.waitForImportCompletion(timeout: 5))
    XCTAssertFalse(adapter.isStreaming)
    XCTAssertEqual(
      events,
      [
        .connected(deviceName: tempFile.lastPathComponent),
        .streamingStarted,
        .streamFailed(reason: "emptyFile"),
      ]
    )
  }

  func testDoubleDisconnectEmitsOnce() throws {
    try Data("abcd".utf8).write(to: tempFile)
    let adapter = FileImportCaptureAdapter(fileURL: tempFile, chunkSize: 4)
    var disconnectCount = 0
    adapter.addEventHandler { event in
      if case .disconnected = event {
        disconnectCount += 1
      }
    }
    adapter.disconnect()
    try adapter.connect()
    adapter.disconnect()
    adapter.disconnect()
    XCTAssertEqual(disconnectCount, 1)
  }

  func testDoubleStartThrows() throws {
    try Data("0123456789".utf8).write(to: tempFile)
    let adapter = FileImportCaptureAdapter(fileURL: tempFile, chunkSize: 4)
    try adapter.connect()
    try adapter.startStreaming()
    XCTAssertThrowsError(try adapter.startStreaming()) { error in
      XCTAssertEqual(error as? CaptureError, .streamFailed(reason: "alreadyStreaming"))
    }
    XCTAssertTrue(adapter.waitForImportCompletion(timeout: 5))
    adapter.disconnect()
  }
}
