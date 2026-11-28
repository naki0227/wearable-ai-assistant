import Foundation
import LifeLogDomain
import XCTest

@testable import LifeLogInfrastructure

final class SegmentInputLoaderTests: XCTestCase {
  private var root: URL!
  private var sessionStore: InMemorySessionStore!
  private var jobStore: FileProcessingJobStore!
  private var loader: SegmentInputLoader!

  override func setUp() {
    super.setUp()
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("loader-\(UUID().uuidString)")
    sessionStore = InMemorySessionStore()
    jobStore = FileProcessingJobStore(directory: root.appendingPathComponent("jobs"))
    loader = SegmentInputLoader(
      sessionStore: sessionStore, jobStore: jobStore, rootDirectory: root)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
    super.tearDown()
  }

  private func saveRecord(segment: Segment) throws -> UUID {
    let session = RecordingSession(
      id: segment.sessionID, startedAtUTC: Date(timeIntervalSince1970: 0),
      endedAtUTC: nil, mode: .audioOnly, captureSource: .iPhone,
      state: .finalized, policyVersion: 1)
    try sessionStore.save(SessionRecord(session: session, segments: [segment]))
    return session.id
  }

  private func makeSegment(sequence: Int = 0, startOffsetMs: Int64 = 0) -> Segment {
    Segment(
      id: UUID(), sessionID: UUID(), sequence: sequence,
      startOffsetMs: startOffsetMs, durationMs: 5_000, status: .finalized,
      gapReason: nil)
  }

  private func writeSegmentFile(sessionID: UUID, name: String, data: Data) throws {
    let dir = root.appendingPathComponent(sessionID.uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try data.write(to: dir.appendingPathComponent(name))
  }

  func testLoadsAudioDataAndOffset() throws {
    let segment = makeSegment(startOffsetMs: 5_000)
    let sessionID = try saveRecord(segment: segment)
    let audio = Data([1, 2, 3, 4])
    try writeSegmentFile(sessionID: sessionID, name: "segment-000.pcm", data: audio)

    let input = try loader.loadInput(segmentID: segment.id)
    XCTAssertEqual(input?.audioData, audio)
    XCTAssertEqual(input?.baseOffsetMs, 5_000)
  }

  func testLoadsSavedTranscript() throws {
    let segment = makeSegment()
    _ = try saveRecord(segment: segment)
    let transcript = Transcript(
      segmentID: segment.id,
      segments: [TranscriptSegment(startOffsetMs: 0, endOffsetMs: 100, text: "x")])
    try jobStore.saveTranscript(transcript)

    let input = try loader.loadInput(segmentID: segment.id)
    XCTAssertEqual(input?.transcript, transcript)
  }

  func testUnknownSegmentReturnsNil() throws {
    XCTAssertNil(try loader.loadInput(segmentID: UUID()))
  }

  func testEmptySegmentFileIsTreatedAsNoData() throws {
    let segment = makeSegment()
    let sessionID = try saveRecord(segment: segment)
    try writeSegmentFile(sessionID: sessionID, name: "segment-000.pcm", data: Data())
    let input = try loader.loadInput(segmentID: segment.id)
    XCTAssertNil(input?.audioData)
  }

  func testLoadsFramesViaLoadInput() throws {
    let segment = makeSegment()
    let sessionID = try saveRecord(segment: segment)
    let jpeg1 = Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9])
    let jpeg2 = Data([0xFF, 0xD8, 0x02, 0xFF, 0xD9])
    try writeSegmentFile(
      sessionID: sessionID, name: "segment-000.frames", data: jpeg1 + jpeg2)
    let input = try loader.loadInput(segmentID: segment.id)
    XCTAssertEqual(input?.frameDataList, [jpeg1, jpeg2])
  }

  func testSameSequenceInAnotherSessionIsNotPickedUp() throws {
    let segment = makeSegment()
    let otherSegment = makeSegment()
    let sessionID = try saveRecord(segment: segment)
    let otherSessionID = try saveRecord(segment: otherSegment)
    // 別セッションの同 sequence ファイルだけが存在する状態。
    try writeSegmentFile(
      sessionID: otherSessionID, name: "segment-000.pcm", data: Data([9, 9]))
    _ = sessionID
    let input = try loader.loadInput(segmentID: segment.id)
    XCTAssertNil(input?.audioData)
  }

  func testRecordWithoutFileReturnsInputWithoutMedia() throws {
    let segment = makeSegment(startOffsetMs: 42)
    _ = try saveRecord(segment: segment)
    let input = try loader.loadInput(segmentID: segment.id)
    XCTAssertNotNil(input)
    XCTAssertNil(input?.audioData)
    XCTAssertEqual(input?.baseOffsetMs, 42)
  }

  func testSplitsJPEGContainer() {
    let jpeg1 = Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9])
    let jpeg2 = Data([0xFF, 0xD8, 0x02, 0x03, 0xFF, 0xD9])
    let frames = SegmentInputLoader.splitJPEGContainer(jpeg1 + jpeg2)
    XCTAssertEqual(frames, [jpeg1, jpeg2])
  }
}
