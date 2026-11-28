import XCTest

@testable import LifeLogDomain
@testable import LifeLogInfrastructure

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
    policy: PermissionPolicy = PermissionPolicy(captureAllowed: true, recordingAllowed: true)
  ) -> (RecordingCoordinator, InMemorySessionStore, FakeCaptureAdapter) {
    let store = InMemorySessionStore()
    let writer = FileSegmentWriter(
      sessionID: UUID(),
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
    return (coordinator, store, adapter)
  }

  func testRecordRotateAndFinalize() throws {
    let (coordinator, store, adapter) = makeCoordinator()
    try coordinator.start(mode: .audioOnly, source: .mock)
    XCTAssertEqual(coordinator.session?.state, .recording)

    XCTAssertTrue(adapter.emitFrameData(Data("aaaa".utf8)))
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
    XCTAssertNil(coordinator.lastWriteError)
  }

  func testStartRejectedByPolicy() {
    let (coordinator, _, adapter) = makeCoordinator(policy: .default)
    XCTAssertThrowsError(try coordinator.start(mode: .audioOnly, source: .mock)) { error in
      XCTAssertEqual(error as? LifeLogError, .permissionDenied(.audioOnly))
    }
    XCTAssertFalse(adapter.isConnected)
    XCTAssertNil(coordinator.session)
  }

  func testAdapterPermissionDenialMarksSessionFailed() throws {
    let deniedAdapter = FakeCaptureAdapter(
      configuration: .init(cameraPermissionGranted: false)
    )
    let (coordinator, store, _) = makeCoordinator(adapter: deniedAdapter)
    XCTAssertThrowsError(try coordinator.start(mode: .audioOnly, source: .mock)) { error in
      XCTAssertEqual(error as? CaptureError, .permissionDenied(.camera))
    }
    XCTAssertEqual(coordinator.session?.state, .failed)
    let records = try store.loadAll()
    XCTAssertEqual(records.first?.session.state, .failed)
  }

  func testMidRecordingDisconnectMarksInterrupted() throws {
    let (coordinator, store, adapter) = makeCoordinator()
    try coordinator.start(mode: .audioOnly, source: .mock)
    XCTAssertTrue(adapter.emitFrameData(Data("zz".utf8)))
    clock = 10
    adapter.simulateDisconnect(reason: "bluetoothLost")

    XCTAssertEqual(coordinator.session?.state, .interrupted)
    XCTAssertEqual(coordinator.finalizedSegments.count, 1)
    XCTAssertEqual(coordinator.finalizedSegments.first?.segment.gapReason, "bluetoothLost")
    XCTAssertEqual(coordinator.finalizedSegments.first?.segment.status, .interrupted)
    let records = try store.loadAll()
    XCTAssertEqual(records.first?.session.state, .interrupted)
    XCTAssertThrowsError(try coordinator.stop())
  }
}
