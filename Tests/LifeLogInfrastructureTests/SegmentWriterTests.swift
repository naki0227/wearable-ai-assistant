import XCTest

@testable import LifeLogInfrastructure

final class SegmentWriterTests: XCTestCase {
  private var tempDir: URL!

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("lifelog-writer-tests-\(UUID().uuidString)")
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: tempDir)
    super.tearDown()
  }

  private func makeWriter() -> FileSegmentWriter {
    FileSegmentWriter(
      sessionID: UUID(),
      directory: tempDir,
      kind: .audio,
      fileExtension: "pcm",
      mimeType: "audio/L16"
    )
  }

  func testWriteAndCloseComputesHashAndSize() throws {
    let writer = makeWriter()
    try writer.openSegment(sequence: 0, startOffsetMs: 0)
    try writer.append(Data("hello".utf8))
    let finished = try writer.closeSegment(endOffsetMs: 5_000)
    let result = try XCTUnwrap(finished)
    XCTAssertEqual(result.segment.sequence, 0)
    XCTAssertEqual(result.segment.durationMs, 5_000)
    XCTAssertEqual(result.segment.status, .finalized)
    XCTAssertEqual(result.artifact.sizeBytes, 5)
    // SHA-256("hello")
    XCTAssertEqual(
      result.artifact.sha256,
      "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
    )
    XCTAssertEqual(result.artifact.relativePath, "segment-000.pcm")
    let fileURL = tempDir.appendingPathComponent("segment-000.pcm")
    XCTAssertEqual(try Data(contentsOf: fileURL), Data("hello".utf8))
  }

  func testAppendWithoutOpenSegmentThrows() throws {
    let writer = makeWriter()
    XCTAssertThrowsError(try writer.append(Data("x".utf8))) { error in
      XCTAssertEqual(error as? SegmentWriterError, .noOpenSegment)
    }
  }

  func testDoubleOpenThrows() throws {
    let writer = makeWriter()
    try writer.openSegment(sequence: 0, startOffsetMs: 0)
    XCTAssertThrowsError(try writer.openSegment(sequence: 1, startOffsetMs: 300_000)) { error in
      XCTAssertEqual(error as? SegmentWriterError, .segmentAlreadyOpen)
    }
  }

  func testCloseWithoutOpenSegmentReturnsNil() throws {
    let writer = makeWriter()
    XCTAssertNil(try writer.closeSegment(endOffsetMs: 0))
  }
}
