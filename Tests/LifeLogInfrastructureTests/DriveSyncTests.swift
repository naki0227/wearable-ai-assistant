import LifeLogDomain
import XCTest

@testable import LifeLogInfrastructure

final class DriveSyncTests: XCTestCase {
  private let sessionID = UUID()
  private let artifactID = UUID()
  private let manifestArtifactID = UUID()
  private let allowedPolicy = PermissionPolicy(
    captureAllowed: true, recordingAllowed: true, externalSendAllowed: true)

  private func json(_ body: String, status: Int = 200) -> HTTPResponse {
    HTTPResponse(statusCode: status, body: Data(body.utf8))
  }

  private func makeCoordinator(transport: ScriptedTransport) -> DriveSyncCoordinator {
    DriveSyncCoordinator(
      client: DriveUploadClient(transport: transport, chunkSize: 4, sleep: { _ in }),
      folders: DriveFolderResolver(transport: transport)
    )
  }

  private var oneArtifact: [DriveSyncCoordinator.ArtifactPayload] {
    [
      DriveSyncCoordinator.ArtifactPayload(
        artifactID: artifactID, name: "segment-000.pcm",
        mimeType: "audio/L16", data: Data("0123".utf8))
    ]
  }

  func testBlockedGateSendsNoRequests() async {
    let transport = ScriptedTransport(responses: [])
    let coordinator = makeCoordinator(transport: transport)
    let jobs = await coordinator.syncSession(
      sessionID: sessionID,
      manifestJSON: Data("{}".utf8),
      manifestArtifactID: manifestArtifactID,
      artifacts: oneArtifact,
      policy: allowedPolicy,
      sharingApproved: false
    )
    XCTAssertEqual(jobs.count, 2)
    XCTAssertTrue(jobs.allSatisfy { $0.status == .blocked })
    XCTAssertTrue(transport.requests.isEmpty)
  }

  func testSyncCreatesFoldersAndUploadsArtifactsThenManifest() async {
    let transport = ScriptedTransport(responses: [
      json(#"{"files": []}"#),  // root folder search
      json(#"{"id": "root-1"}"#),  // root folder create
      json(#"{"files": []}"#),  // session folder search
      json(#"{"id": "sess-1"}"#),  // session folder create
      json(#"{"files": []}"#),  // artifact findFile
      HTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/s1"]),
      json(#"{"id": "file-a"}"#),  // artifact chunk
      json(#"{"files": []}"#),  // manifest findFile
      HTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/s2"]),
      json(#"{"id": "file-m"}"#),  // manifest chunk
    ])
    let coordinator = makeCoordinator(transport: transport)
    let jobs = await coordinator.syncSession(
      sessionID: sessionID,
      manifestJSON: Data("{}".utf8),
      manifestArtifactID: manifestArtifactID,
      artifacts: oneArtifact,
      policy: allowedPolicy,
      sharingApproved: true
    )
    XCTAssertEqual(jobs.map(\.status), [.succeeded, .succeeded])
    XCTAssertEqual(jobs.map(\.remoteID), ["file-a", "file-m"])
    XCTAssertEqual(jobs[1].artifactID, manifestArtifactID)
    // セッションフォルダ作成時の親はルートフォルダ
    let createSessionBody = String(data: transport.requests[3].body ?? Data(), encoding: .utf8) ?? ""
    XCTAssertTrue(createSessionBody.contains("root-1"))
    // manifest のアップロード先はセッションフォルダ
    let manifestInitBody = String(data: transport.requests[8].body ?? Data(), encoding: .utf8) ?? ""
    XCTAssertTrue(manifestInitBody.contains("manifest.json"))
    XCTAssertTrue(manifestInitBody.contains("sess-1"))
  }

  func testPartialFailureMarksOnlyThatJobFailed() async {
    let transport = ScriptedTransport(responses: [
      json(#"{"files": [{"id": "root-1"}]}"#),
      json(#"{"files": [{"id": "sess-1"}]}"#),
      json(#"{"files": []}"#),  // artifact findFile
      json(#"{"error": "unauthorized"}"#, status: 401),  // artifact initiate -> 401
      json(#"{"files": []}"#),  // manifest findFile
      HTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/s2"]),
      json(#"{"id": "file-m"}"#),
    ])
    let coordinator = makeCoordinator(transport: transport)
    let jobs = await coordinator.syncSession(
      sessionID: sessionID,
      manifestJSON: Data("{}".utf8),
      manifestArtifactID: manifestArtifactID,
      artifacts: oneArtifact,
      policy: allowedPolicy,
      sharingApproved: true
    )
    XCTAssertEqual(jobs.map(\.status), [.failed, .succeeded])
    XCTAssertEqual(jobs[1].remoteID, "file-m")
  }
}
