import XCTest

@testable import LifeLogDomain
@testable import LifeLogInfrastructure

final class UploadSourceTests: XCTestCase {
  private var directory: URL!
  private let artifactID = UUID(uuidString: "33333333-4444-5555-6666-777777777777")!
  private let allowedPolicy = PermissionPolicy(externalSendAllowed: true)

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("upload-source-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let directory {
      try? FileManager.default.removeItem(at: directory)
    }
  }

  private func writeFile(_ text: String) throws -> URL {
    let url = directory.appendingPathComponent("segment-\(UUID().uuidString).bin")
    try Data(text.utf8).write(to: url)
    return url
  }

  func testFileSourceReadsOnlyRequestedRange() throws {
    let source = try FileUploadSource(fileURL: try writeFile("0123456789"))
    XCTAssertEqual(source.byteCount, 10)
    XCTAssertEqual(try source.read(offset: 0, length: 4), Data("0123".utf8))
    XCTAssertEqual(try source.read(offset: 8, length: 2), Data("89".utf8))
    XCTAssertEqual(try source.read(offset: 10, length: 0), Data())
  }

  func testFileSourceDetectsShrunkFile() throws {
    let url = try writeFile("0123456789")
    let source = try FileUploadSource(fileURL: url)
    try Data("0123".utf8).write(to: url)
    XCTAssertThrowsError(try source.read(offset: 4, length: 4)) { error in
      XCTAssertEqual(error as? DriveUploadError, .sourceChanged)
    }
  }

  func testDataSourceRejectsOutOfRange() {
    let source = DataUploadSource(Data("abc".utf8))
    XCTAssertEqual(try source.read(offset: 1, length: 2), Data("bc".utf8))
    XCTAssertThrowsError(try source.read(offset: 2, length: 2)) { error in
      XCTAssertEqual(error as? DriveUploadError, .sourceChanged)
    }
  }

  func testUploadFromFileSendsExactBytesPerChunk() async throws {
    let transport = ScriptedTransport(responses: [
      HTTPResponse(statusCode: 200, body: Data(#"{"files": []}"#.utf8)),
      HTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/s"]),
      HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"]),
      HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-7"]),
      HTTPResponse(statusCode: 201, body: Data(#"{"id": "file-f"}"#.utf8)),
    ])
    let client = DriveUploadClient(transport: transport, chunkSize: 4)
    let payload = try DriveSyncCoordinator.ArtifactPayload(
      artifactID: artifactID, name: "seg.bin", mimeType: "application/octet-stream",
      fileURL: try writeFile("0123456789"))
    let id = try await client.uploadFile(
      name: payload.name,
      parentID: nil,
      mimeType: payload.mimeType,
      source: payload.source,
      artifactID: artifactID,
      policy: allowedPolicy,
      sharingApproved: true
    )
    XCTAssertEqual(id, "file-f")
    XCTAssertEqual(transport.requests[1].headers["X-Upload-Content-Length"], "10")
    let puts = transport.requests.dropFirst(2)
    XCTAssertEqual(
      puts.map { $0.headers["Content-Range"] },
      ["bytes 0-3/10", "bytes 4-7/10", "bytes 8-9/10"])
    XCTAssertEqual(
      puts.map(\.body), [Data("0123".utf8), Data("4567".utf8), Data("89".utf8)])
  }

  func testUploadStopsBeforeSendingWhenFileChanged() async throws {
    let url = try writeFile("0123456789")
    let source = try FileUploadSource(fileURL: url)
    // 申告するサイズを決めたあとでファイルが縮んだ
    try Data("01".utf8).write(to: url)
    let transport = ScriptedTransport(responses: [
      HTTPResponse(statusCode: 200, body: Data(#"{"files": []}"#.utf8)),
      HTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/s"]),
    ])
    let client = DriveUploadClient(transport: transport, chunkSize: 4)
    do {
      _ = try await client.uploadFile(
        name: "seg.bin", parentID: nil, mimeType: "application/octet-stream",
        source: source, artifactID: artifactID, policy: allowedPolicy, sharingApproved: true)
      XCTFail("expected sourceChanged")
    } catch let error as DriveUploadError {
      XCTAssertEqual(error, .sourceChanged)
    }
    // 照合とセッション開始だけで、中身の PUT は 1 件も送っていない
    XCTAssertEqual(transport.requests.map(\.method), ["GET", "POST"])
  }
}
