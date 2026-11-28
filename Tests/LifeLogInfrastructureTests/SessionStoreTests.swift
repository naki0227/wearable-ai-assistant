import XCTest

@testable import LifeLogDomain
@testable import LifeLogInfrastructure

final class SessionStoreTests: XCTestCase {
  private func makeRecord(startedAt: TimeInterval) -> SessionRecord {
    let session = RecordingSession(
      id: UUID(),
      startedAtUTC: Date(timeIntervalSince1970: startedAt),
      mode: .intervalPhoto,
      captureSource: .mock,
      state: .finalized,
      policyVersion: 1
    )
    let segment = Segment(
      id: UUID(),
      sessionID: session.id,
      sequence: 1,
      startOffsetMs: 0,
      durationMs: 300_000,
      status: .finalized
    )
    return SessionRecord(session: session, segments: [segment])
  }

  func testInMemoryStoreRoundTrip() throws {
    let store = InMemorySessionStore()
    let record = makeRecord(startedAt: 1_764_000_000)
    try store.save(record)
    let loaded = try store.loadAll()
    XCTAssertEqual(loaded, [record])
  }

  func testFileStoreRoundTripAndOrdering() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("lifelog-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }

    let store = FileSessionStore(directory: directory)
    let later = makeRecord(startedAt: 1_764_003_600)
    let earlier = makeRecord(startedAt: 1_764_000_000)
    try store.save(later)
    try store.save(earlier)

    let loaded = try store.loadAll()
    XCTAssertEqual(loaded, [earlier, later])
  }

  func testFileStoreSkipsCorruptedFiles() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("lifelog-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }

    let store = FileSessionStore(directory: directory)
    let record = makeRecord(startedAt: 1_764_000_000)
    try store.save(record)
    let broken = directory.appendingPathComponent("broken.json")
    try Data("not json".utf8).write(to: broken)

    let loaded = try store.loadAll()
    XCTAssertEqual(loaded, [record])
  }

  func testFileStoreEmptyDirectoryReturnsEmpty() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("lifelog-tests-\(UUID().uuidString)")
    let store = FileSessionStore(directory: directory)
    XCTAssertEqual(try store.loadAll(), [])
  }
}

extension SessionStoreTests {
  func testLoadAllWithReportListsSkippedFiles() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("lifelog-store-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileSessionStore(directory: directory)
    let record = SessionRecord(
      session: RecordingSession(
        id: UUID(), startedAtUTC: Date(timeIntervalSince1970: 1_700_000_000),
        mode: .audioOnly, captureSource: .mock, state: .finalized, policyVersion: 1),
      segments: []
    )
    try store.save(record)
    try Data("not json".utf8).write(
      to: directory.appendingPathComponent("broken.json"))
    let report = try store.loadAllWithReport()
    XCTAssertEqual(report.records.count, 1)
    XCTAssertEqual(report.skippedFileNames, ["broken.json"])
  }
}
