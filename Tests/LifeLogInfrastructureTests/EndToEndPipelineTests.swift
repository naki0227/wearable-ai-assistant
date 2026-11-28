import LifeLogDomain
import LifeLogUseCases
import XCTest

@testable import LifeLogInfrastructure

/// ハードウェアなし E2E（PR 08）: 記録 → 区間確定 → 処理 → 同期 を
/// Fake アダプタと ScriptedTransport で通しで検証する。
/// 実機・実 Drive の成功ではない（計画書の報告ルール）。
final class EndToEndPipelineTests: XCTestCase {
  private var tempDirectory: URL!

  override func setUp() {
    super.setUp()
    tempDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("lifelog-e2e-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(
      at: tempDirectory, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: tempDirectory)
    super.tearDown()
  }

  private func json(_ body: String, status: Int = 200) -> HTTPResponse {
    HTTPResponse(statusCode: status, body: Data(body.utf8))
  }

  func testRecordProcessAndSync() async throws {
    // 1) 記録: Fake アダプタ + 実ファイル writer + 実ストア
    let sessionID = UUID()
    let store = FileSessionStore(
      directory: tempDirectory.appendingPathComponent("index", isDirectory: true))
    let writer = FileSegmentWriter(
      sessionID: sessionID,
      directory: tempDirectory.appendingPathComponent(sessionID.uuidString, isDirectory: true),
      kind: .audio,
      fileExtension: "pcm",
      mimeType: "audio/L16"
    )
    let adapter = FakeCaptureAdapter()
    var monotonic: TimeInterval = 0
    let coordinator = RecordingCoordinator(
      store: store,
      adapter: adapter,
      writer: writer,
      policy: PermissionPolicy(captureAllowed: true, recordingAllowed: true),
      monotonicNow: { monotonic }
    )
    try coordinator.start(sessionID: sessionID, mode: .audioOnly, source: .mock)
    adapter.emitFrameData(Data(repeating: 1, count: 100))
    // データ処理は非同期キューで行われ、単調時計は処理時点で読まれる。
    // 先に流し切ってから時計を進める。
    coordinator.flushPendingWork()
    monotonic = 301
    adapter.emitFrameData(Data(repeating: 2, count: 100))
    coordinator.flushPendingWork()
    let manifest = try coordinator.stop()
    XCTAssertEqual(manifest.segments.count, 2)
    XCTAssertEqual(manifest.segments.compactMap(\.gapReason), [])

    // 2) 処理: 区間ファイルを読み、文字起こし → 要約
    let firstArtifact = try XCTUnwrap(manifest.segments.first?.artifacts.first)
    let segmentURL =
      tempDirectory
      .appendingPathComponent(sessionID.uuidString, isDirectory: true)
      .appendingPathComponent(firstArtifact.relativePath)
    let audioData = try Data(contentsOf: segmentURL)
    XCTAssertEqual(audioData.count, 100)

    let storedRecord = try XCTUnwrap(try store.loadAll().first)
    let firstSegmentID = try XCTUnwrap(storedRecord.segments.first).id
    let pipeline = ProcessingPipeline(
      transcriber: FakeTranscriber(
        text: "今日は会議で設計の話をした。設計のレビューもした。昼は蕎麦だった。設計は明日も続く。"),
      sleep: { _ in }
    )
    let outcome = await pipeline.processSegment(
      segmentID: firstSegmentID, audioData: audioData, baseOffsetMs: 0)
    XCTAssertTrue(outcome.jobs.allSatisfy { $0.status == .succeeded })
    XCTAssertEqual(outcome.transcript?.segmentID, firstSegmentID)
    XCTAssertTrue(outcome.summary?.text.contains("設計") ?? false)

    // 3) 同期: 成果物 → manifest の順に Mock Drive へ
    let transport = ScriptedTransport(responses: [
      json(#"{"files": [{"id": "root-1"}]}"#),
      json(#"{"files": []}"#),
      json(#"{"id": "sess-1"}"#),
      json(#"{"files": []}"#),
      HTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/a"]),
      json(#"{"id": "file-a"}"#),
      json(#"{"files": []}"#),
      HTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/m"]),
      json(#"{"id": "file-m"}"#),
    ])
    let uploadClient = DriveUploadClient(transport: transport, chunkSize: 4096, sleep: { _ in })
    let sync = DriveSyncCoordinator(
      client: uploadClient,
      folders: DriveFolderResolver(client: uploadClient)
    )
    let manifestJSON = try JSONEncoder().encode(manifest)
    let jobs = await sync.syncSession(
      sessionID: sessionID,
      manifestJSON: manifestJSON,
      manifestArtifactID: UUID(),
      artifacts: [
        DriveSyncCoordinator.ArtifactPayload(
          artifactID: UUID(), name: firstArtifact.relativePath,
          mimeType: "audio/L16", data: audioData)
      ],
      policy: PermissionPolicy(
        captureAllowed: true, recordingAllowed: true, externalSendAllowed: true),
      sharingApproved: true
    )
    XCTAssertEqual(jobs.map(\.status), [.succeeded, .succeeded])
    XCTAssertEqual(jobs.map(\.remoteID), ["file-a", "file-m"])
    // 送信バイト列まで見る: リクエスト数と PUT の本体が実データと一致すること
    XCTAssertEqual(transport.requests.count, 9)
    XCTAssertEqual(transport.requests[5].body, audioData)
    XCTAssertEqual(transport.requests[8].body, manifestJSON)

    // 4) 日次レビュー候補: 同じデータから候補ノートが作れる
    let record = storedRecord
    let note = DailyReviewBuilder().buildNote(
      date: record.session.startedAtUTC,
      timeZone: TimeZone(identifier: "Asia/Tokyo")!,
      policy: PermissionPolicy(
        captureAllowed: true, recordingAllowed: true, externalSendAllowed: true),
      sessions: [
        DailyReviewBuilder.SessionInput(
          session: record.session,
          sharingApproved: true,
          summaries: outcome.summary.map { [$0] } ?? []
        )
      ]
    )
    XCTAssertTrue(note.contains("## 要約候補"))
    XCTAssertTrue(note.contains("設計"))
  }

  func testSyncBlockedWhenNotApproved() async throws {
    let transport = ScriptedTransport(responses: [])
    let uploadClient = DriveUploadClient(transport: transport, sleep: { _ in })
    let sync = DriveSyncCoordinator(
      client: uploadClient,
      folders: DriveFolderResolver(client: uploadClient)
    )
    let jobs = await sync.syncSession(
      sessionID: UUID(),
      manifestJSON: Data("{}".utf8),
      manifestArtifactID: UUID(),
      artifacts: [],
      policy: PermissionPolicy(
        captureAllowed: true, recordingAllowed: true, externalSendAllowed: true),
      sharingApproved: false
    )
    XCTAssertEqual(jobs.map(\.status), [.blocked])
    XCTAssertTrue(transport.requests.isEmpty)
  }
}
