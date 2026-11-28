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
    let client = DriveUploadClient(transport: transport, chunkSize: 4, sleep: { _ in })
    return DriveSyncCoordinator(client: client, folders: DriveFolderResolver(client: client))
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

extension DriveSyncTests {
  func testBlockedWhenPolicyDisallowsExternalSend() async {
    let transport = ScriptedTransport(responses: [])
    let coordinator = makeCoordinator(transport: transport)
    let jobs = await coordinator.syncSession(
      sessionID: sessionID,
      manifestJSON: Data("{}".utf8),
      manifestArtifactID: manifestArtifactID,
      artifacts: oneArtifact,
      policy: PermissionPolicy(
        captureAllowed: true, recordingAllowed: true, externalSendAllowed: false),
      sharingApproved: true
    )
    XCTAssertTrue(jobs.allSatisfy { $0.status == .blocked })
    XCTAssertTrue(transport.requests.isEmpty)
  }

  func testFolderResolutionFailureFailsAllJobsWithoutUploads() async {
    let transport = ScriptedTransport(responses: [
      json(#"{"error": "unauthorized"}"#, status: 401)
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
    XCTAssertEqual(jobs.map(\.status), [.failed, .failed])
    XCTAssertTrue(jobs.allSatisfy { $0.attempts == 0 && $0.nextRetryAt != nil })
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testDuplicateRootFoldersAdoptFirst() async {
    let transport = ScriptedTransport(responses: [
      json(#"{"files": [{"id": "root-1"}, {"id": "root-2"}]}"#),
      json(#"{"files": [{"id": "sess-1"}]}"#),
      json(#"{"files": []}"#),
      HTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/a"]),
      json(#"{"id": "file-a"}"#),
      json(#"{"files": []}"#),
      HTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/m"]),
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
    XCTAssertEqual(jobs.map(\.status), [.succeeded, .succeeded])
    // セッションフォルダ検索のクエリは採用した root-1 を親にしている
    XCTAssertTrue(transport.requests[1].url.contains("root-1"))
  }

  func testRootFolderQueryIsScopedToRoot() async throws {
    let transport = ScriptedTransport(responses: [
      json(#"{"files": [{"id": "root-1"}]}"#)
    ])
    let client = DriveUploadClient(transport: transport, sleep: { _ in })
    let resolver = DriveFolderResolver(client: client)
    let id = try await resolver.findFolder(name: "WearableLifeLog", parentID: nil)
    XCTAssertEqual(id, "root-1")
    let url = try XCTUnwrap(URL(string: transport.requests[0].url))
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
      .queryItems?.first { $0.name == "q" }?.value ?? ""
    XCTAssertTrue(query.contains("'root' in parents"))
  }

  func testResyncDedupesViaFindFile() async {
    let transport = ScriptedTransport(responses: [
      json(#"{"files": [{"id": "root-1"}]}"#),
      json(#"{"files": [{"id": "sess-1"}]}"#),
      json(#"{"files": [{"id": "file-a"}]}"#),
      json(#"{"files": [{"id": "file-m"}]}"#),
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
    XCTAssertEqual(jobs.map(\.remoteID), ["file-a", "file-m"])
    // findFile で既存が見つかったため、initiate / PUT は走っていない
    XCTAssertEqual(transport.requests.count, 4)
  }
}
