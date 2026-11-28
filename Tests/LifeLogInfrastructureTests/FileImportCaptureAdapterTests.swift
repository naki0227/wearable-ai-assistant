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
    var received = Data()
    var events: [CaptureEvent] = []
    adapter.addEventHandler { events.append($0) }
    adapter.setDataHandler { received.append($0) }

    try adapter.connect()
    try adapter.startStreaming()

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
}
