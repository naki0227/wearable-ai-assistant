import XCTest

@testable import LifeLogDomain
@testable import LifeLogInfrastructure

/// 失敗を注入できる SegmentWriting のスタブ。
final class StubSegmentWriter: SegmentWriting {
  let sessionID: UUID
  var openError: Error?
  var appendError: Error?
  var closeError: Error?
  private var isOpen = false

  init(sessionID: UUID) {
    self.sessionID = sessionID
  }

  func openSegment(sequence: Int, startOffsetMs: Int64) throws {
    if let openError { throw openError }
    isOpen = true
  }

  func append(_ data: Data) throws {
    if let appendError { throw appendError }
  }

  func closeSegment(endOffsetMs: Int64) throws -> FinalizedSegment? {
    if let closeError { throw closeError }
    guard isOpen else { return nil }
    isOpen = false
    return nil
  }

  func abandonSegment() {
    isOpen = false
  }
}

final class RecordingCoordinatorTests: XCTestCase {
  private var tempDir: URL!
  private var clock: TimeInterval = 0

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("lifelog-coordinator-tests-\(UUID().uuidString)")
    clock = 0
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: tempDir)
    super.tearDown()
  }

  private func makeCoordinator(
    adapter: FakeCaptureAdapter = FakeCaptureAdapter(),
    policy: PermissionPolicy = PermissionPolicy(captureAllowed: true, recordingAllowed: true),
    sessionID: UUID = UUID()
  ) -> (RecordingCoordinator, InMemorySessionStore, FakeCaptureAdapter, UUID) {
    let store = InMemorySessionStore()
    let writer = FileSegmentWriter(
      sessionID: sessionID,
      directory: tempDir,
      kind: .audio,
      fileExtension: "pcm",
      mimeType: "audio/L16"
    )
    let coordinator = RecordingCoordinator(
      store: store,
      adapter: adapter,
      writer: writer,
      policy: policy,
      monotonicNow: { [weak self] in self?.clock ?? 0 }
    )
    return (coordinator, store, adapter, sessionID)
  }

  func testRecordRotateAndFinalize() throws {
    let (coordinator, store, adapter, sessionID) = makeCoordinator()
    try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock)
    XCTAssertEqual(coordinator.session?.state, .recording)

    XCTAssertTrue(adapter.emitFrameData(Data("aaaa".utf8)))
    coordinator.flushPendingWork()
    clock = 301
    XCTAssertTrue(adapter.emitFrameData(Data("bb".utf8)))

    let manifest = try coordinator.stop()
    XCTAssertEqual(coordinator.session?.state, .finalized)
    XCTAssertEqual(manifest.segments.count, 2)
    XCTAssertEqual(manifest.segments[0].durationMs, 300_000)
    XCTAssertEqual(manifest.segments[0].artifacts.first?.sizeBytes, 4)
    XCTAssertEqual(manifest.segments[1].startOffsetMs, 300_000)
    XCTAssertEqual(manifest.segments[1].durationMs, 1_000)
    XCTAssertEqual(manifest.segments[1].artifacts.first?.sizeBytes, 2)
    XCTAssertFalse(manifest.sharingApproved)

    let records = try store.loadAll()
    XCTAssertEqual(records.count, 1)
    XCTAssertEqual(records.first?.session.state, .finalized)
    XCTAssertEqual(records.first?.segments.count, 2)
    XCTAssertEqual(records.first?.segments.first?.sessionID, sessionID)
    XCTAssertNil(coordinator.lastWriteError)
  }

  func testMultiBoundaryJumpLeavesGapSegment() throws {
    let (coordinator, _, adapter, sessionID) = makeCoordinator()
    try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock)
    XCTAssertTrue(adapter.emitFrameData(Data("aaaa".utf8)))
    coordinator.flushPendingWork()
    clock = 650
    XCTAssertTrue(adapter.emitFrameData(Data("bb".utf8)))

    let manifest = try coordinator.stop()
    XCTAssertEqual(manifest.segments.count, 3)
    XCTAssertEqual(manifest.segments[0].artifacts.first?.sizeBytes, 4)
    XCTAssertEqual(manifest.segments[1].sequence, 1)
    XCTAssertEqual(manifest.segments[1].durationMs, 300_000)
    XCTAssertEqual(manifest.segments[1].artifacts.first?.sizeBytes, 0)
    XCTAssertEqual(manifest.segments[1].gapReason, "noDataReceived")
    XCTAssertEqual(manifest.segments[2].startOffsetMs, 600_000)
    XCTAssertEqual(manifest.segments[2].durationMs, 50_000)
    XCTAssertEqual(manifest.segments[2].artifacts.first?.sizeBytes, 2)
  }

  func testStartRejectedByPolicy() {
    let (coordinator, _, adapter, sessionID) = makeCoordinator(policy: .default)
    XCTAssertThrowsError(
      try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock)
    ) { error in
      XCTAssertEqual(error as? LifeLogError, .permissionDenied(.audioOnly))
    }
    XCTAssertFalse(adapter.isConnected)
    XCTAssertNil(coordinator.session)
  }

  func testSessionIDMismatchIsRejected() {
    let (coordinator, _, _, _) = makeCoordinator()
    XCTAssertThrowsError(
      try coordinator.start(sessionID: UUID(), mode: .audioOnly, source: .mock)
    ) { error in
      XCTAssertEqual(error as? LifeLogError, .sessionIDMismatch)
    }
  }

  func testAdapterPermissionDenialMarksSessionFailed() throws {
    let deniedAdapter = FakeCaptureAdapter(
      configuration: .init(cameraPermissionGranted: false)
    )
    let (coordinator, store, _, sessionID) = makeCoordinator(adapter: deniedAdapter)
    XCTAssertThrowsError(
      try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock)
    ) { error in
      XCTAssertEqual(error as? CaptureError, .permissionDenied(.camera))
    }
    XCTAssertEqual(coordinator.session?.state, .failed)
    let records = try store.loadAll()
    XCTAssertEqual(records.first?.session.state, .failed)
  }

  func testWriterOpenFailureRollsBackStart() throws {
    let sessionID = UUID()
    let writer = StubSegmentWriter(sessionID: sessionID)
    writer.openError = SegmentWriterError.ioFailure("stub open")
    let adapter = FakeCaptureAdapter()
    let coordinator = RecordingCoordinator(
      store: InMemorySessionStore(),
      adapter: adapter,
      writer: writer,
      policy: PermissionPolicy(captureAllowed: true, recordingAllowed: true),
      monotonicNow: { [weak self] in self?.clock ?? 0 }
    )
    XCTAssertThrowsError(
      try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock))
    XCTAssertEqual(coordinator.session?.state, .failed)
    XCTAssertFalse(adapter.isConnected)
    XCTAssertFalse(adapter.isStreaming)
  }

  func testAppendFailureFailsTheRecording() throws {
    let sessionID = UUID()
    let writer = StubSegmentWriter(sessionID: sessionID)
    writer.appendError = SegmentWriterError.ioFailure("stub append")
    let adapter = FakeCaptureAdapter()
    let coordinator = RecordingCoordinator(
      store: InMemorySessionStore(),
      adapter: adapter,
      writer: writer,
      policy: PermissionPolicy(captureAllowed: true, recordingAllowed: true),
      monotonicNow: { [weak self] in self?.clock ?? 0 }
    )
    try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock)
    XCTAssertTrue(adapter.emitFrameData(Data("zz".utf8)))
    coordinator.flushPendingWork()
    XCTAssertEqual(coordinator.session?.state, .failed)
    XCTAssertNotNil(coordinator.lastWriteError)
    XCTAssertFalse(adapter.isStreaming)
  }

  func testCloseFailureOnStopFailsSessionInsteadOfSticking() throws {
    let sessionID = UUID()
    let writer = StubSegmentWriter(sessionID: sessionID)
    writer.closeError = SegmentWriterError.ioFailure("stub close")
    let adapter = FakeCaptureAdapter()
    let coordinator = RecordingCoordinator(
      store: InMemorySessionStore(),
      adapter: adapter,
      writer: writer,
      policy: PermissionPolicy(captureAllowed: true, recordingAllowed: true),
      monotonicNow: { [weak self] in self?.clock ?? 0 }
    )
    try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock)
    XCTAssertThrowsError(try coordinator.stop())
    XCTAssertEqual(coordinator.session?.state, .failed)
  }

  func testMidRecordingDisconnectMarksInterrupted() throws {
    let (coordinator, store, adapter, sessionID) = makeCoordinator()
    try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock)
    XCTAssertTrue(adapter.emitFrameData(Data("zz".utf8)))
    coordinator.flushPendingWork()
    clock = 10
    adapter.simulateDisconnect(reason: "bluetoothLost")
    coordinator.flushPendingWork()

    XCTAssertEqual(coordinator.session?.state, .interrupted)
    XCTAssertEqual(coordinator.finalizedSegments.count, 1)
    XCTAssertEqual(coordinator.finalizedSegments.first?.segment.gapReason, "bluetoothLost")
    XCTAssertEqual(coordinator.finalizedSegments.first?.segment.status, .interrupted)
    let records = try store.loadAll()
    XCTAssertEqual(records.first?.session.state, .interrupted)
    XCTAssertThrowsError(try coordinator.stop())
    XCTAssertEqual(coordinator.currentManifest()?.segments.count, 1)
  }

  func testConcurrentDataDeliveryKeepsTotalBytes() throws {
    let (coordinator, _, adapter, sessionID) = makeCoordinator()
    try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock)
    DispatchQueue.concurrentPerform(iterations: 1_000) { _ in
      adapter.emitFrameData(Data([1, 2, 3, 4]))
    }
    let manifest = try coordinator.stop()
    let total = manifest.segments
      .flatMap(\.artifacts)
      .reduce(Int64(0)) { $0 + $1.sizeBytes }
    XCTAssertEqual(total, 4_000)
    XCTAssertNil(coordinator.lastWriteError)
  }

  func testStateChangeCallbackSequence() throws {
    let (coordinator, _, _, sessionID) = makeCoordinator()
    var states: [SessionState] = []
    coordinator.onStateChange = { states.append($0) }
    try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock)
    _ = try coordinator.stop()
    XCTAssertEqual(states, [.starting, .recording, .stopping, .finalized])
  }
}
