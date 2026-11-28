import XCTest

@testable import LifeLogDomain
@testable import LifeLogInfrastructure

/// スクリプト化した Mock HTTP トランスポート。リクエストを記録し、
/// 用意した応答を順に返す。応答が尽きたら 500 を返す（無限ループ防止はテスト側の責務）。
final class ScriptedTransport: HTTPTransport {
  private(set) var requests: [HTTPRequest] = []
  private var responses: [HTTPResponse]

  init(responses: [HTTPResponse]) {
    self.responses = responses
  }

  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    requests.append(request)
    if responses.isEmpty {
      return HTTPResponse(statusCode: 500)
    }
    return responses.removeFirst()
  }
}

final class DriveUploadTests: XCTestCase {
  private let artifactID = UUID(uuidString: "22222222-3333-4444-5555-666666666666")!
  private let allowedPolicy = PermissionPolicy(externalSendAllowed: true)

  private func json(_ body: String, status: Int = 200, headers: [String: String] = [:])
    -> HTTPResponse
  {
    HTTPResponse(statusCode: status, headers: headers, body: Data(body.utf8))
  }

  private func emptySearch() -> HTTPResponse {
    json(#"{"files": []}"#)
  }

  private func sessionCreated() -> HTTPResponse {
    json("{}", headers: ["Location": "https://upload.example/session-1"])
  }

  func testUploadSuccessSingleChunk() async throws {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      json(#"{"id": "file-1"}"#, status: 201),
    ])
    let client = DriveUploadClient(transport: transport, chunkSize: 1024)
    let id = try await client.uploadFile(
      name: "audio.m4a",
      parentID: "folder-1",
      mimeType: "audio/mp4",
      data: Data("hello".utf8),
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "file-1")
    XCTAssertEqual(transport.requests.count, 3)
    XCTAssertEqual(transport.requests[2].headers["Content-Range"], "bytes 0-4/5")
    let initiateBody = try XCTUnwrap(transport.requests[1].body)
    let initiateText = String(decoding: initiateBody, as: UTF8.self)
    XCTAssertTrue(initiateText.contains(artifactID.uuidString))
  }

  func testDuplicateIsDetectedAndSkipsUpload() async throws {
    let transport = ScriptedTransport(responses: [
      json(#"{"files": [{"id": "existing-9"}]}"#)
    ])
    let client = DriveUploadClient(transport: transport)
    let id = try await client.uploadFile(
      name: "audio.m4a",
      parentID: nil,
      mimeType: "audio/mp4",
      data: Data("hello".utf8),
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "existing-9")
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testResumeAfter308UsesServerOffset() async throws {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"]),
      json(#"{"id": "file-2"}"#, status: 200),
    ])
    let client = DriveUploadClient(transport: transport, chunkSize: 4)
    let data = Data("0123456789".utf8)
    let id = try await client.uploadFile(
      name: "video.mp4",
      parentID: nil,
      mimeType: "video/mp4",
      data: data,
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "file-2")
    XCTAssertEqual(transport.requests.count, 4)
    XCTAssertEqual(transport.requests[2].headers["Content-Range"], "bytes 0-3/10")
    XCTAssertEqual(transport.requests[3].headers["Content-Range"], "bytes 4-7/10")
  }

  func testRetryOn429ThenSuccess() async throws {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      HTTPResponse(statusCode: 429),
      json(#"{"id": "file-3"}"#, status: 200),
    ])
    var delays: [Double] = []
    let client = DriveUploadClient(
      transport: transport,
      chunkSize: 1024,
      sleep: { delays.append($0) }
    )
    let id = try await client.uploadFile(
      name: "audio.m4a",
      parentID: nil,
      mimeType: "audio/mp4",
      data: Data("hello".utf8),
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "file-3")
    XCTAssertEqual(delays, [2])
    XCTAssertEqual(transport.requests.count, 4)
  }

  func testUnauthorizedIsNotRetried() async {
    let transport = ScriptedTransport(responses: [
      HTTPResponse(statusCode: 401)
    ])
    let client = DriveUploadClient(transport: transport)
    do {
      _ = try await client.uploadFile(
        name: "audio.m4a",
        parentID: nil,
        mimeType: "audio/mp4",
        data: Data("hello".utf8),
        artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
      )
      XCTFail("expected unauthorized")
    } catch let error as DriveUploadError {
      XCTAssertEqual(error, .unauthorized)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testForbiddenOnUploadIsNotRetried() async {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      HTTPResponse(statusCode: 403),
    ])
    let client = DriveUploadClient(transport: transport)
    do {
      _ = try await client.uploadFile(
        name: "audio.m4a",
        parentID: nil,
        mimeType: "audio/mp4",
        data: Data("hello".utf8),
        artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
      )
      XCTFail("expected forbidden")
    } catch let error as DriveUploadError {
      XCTAssertEqual(error, .forbidden)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertEqual(transport.requests.count, 3)
  }
}

extension DriveUploadTests {
  func testUploadBlockedWithoutApproval() async {
    let transport = ScriptedTransport(responses: [])
    let client = DriveUploadClient(transport: transport)
    do {
      _ = try await client.uploadFile(
        name: "audio.m4a",
        parentID: nil,
        mimeType: "audio/mp4",
        data: Data("hello".utf8),
        artifactID: artifactID,
        policy: .default,
        sharingApproved: false
      )
      XCTFail("expected uploadNotApproved")
    } catch let error as LifeLogError {
      XCTAssertEqual(error, .uploadNotApproved)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertEqual(transport.requests.count, 0)
  }

  func testStalled308ThrowsNoProgress() async {
    let stalled = HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"])
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      stalled,  // PUT 0-3: progress to 4
      stalled,  // PUT 4-7: no progress (stall 1)
      stalled,  // offset query: still no progress (stall 2)
      stalled,  // PUT 4-7: no progress (stall 3)
      stalled,  // offset query: still no progress (stall 4 -> give up)
    ])
    let client = DriveUploadClient(transport: transport, chunkSize: 4)
    do {
      _ = try await client.uploadFile(
        name: "video.mp4",
        parentID: nil,
        mimeType: "video/mp4",
        data: Data("0123456789".utf8),
        artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
      )
      XCTFail("expected noProgress")
    } catch let error as DriveUploadError {
      XCTAssertEqual(error, .noProgress)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
  }

  func testMissingRangeFallsBackToOffsetQuery() async throws {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      HTTPResponse(statusCode: 308),
      HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"]),
      json(#"{"id": "file-q"}"#, status: 200),
    ])
    let client = DriveUploadClient(transport: transport, chunkSize: 4)
    let id = try await client.uploadFile(
      name: "video.mp4",
      parentID: nil,
      mimeType: "video/mp4",
      data: Data("0123456789".utf8),
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "file-q")
    XCTAssertEqual(transport.requests[3].headers["Content-Range"], "bytes */10")
    XCTAssertEqual(transport.requests[4].headers["Content-Range"], "bytes 4-7/10")
  }

  func testInitiateRetriesOn503() async throws {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      HTTPResponse(statusCode: 503),
      sessionCreated(),
      json(#"{"id": "file-r"}"#, status: 200),
    ])
    var delays: [Double] = []
    let client = DriveUploadClient(
      transport: transport, chunkSize: 1024, sleep: { delays.append($0) })
    let id = try await client.uploadFile(
      name: "audio.m4a",
      parentID: nil,
      mimeType: "audio/mp4",
      data: Data("hello".utf8),
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "file-r")
    XCTAssertEqual(delays, [2])
  }

  func testRateLimited403IsRetried() async throws {
    let rateLimited = HTTPResponse(
      statusCode: 403,
      body: Data(#"{"error": {"errors": [{"reason": "rateLimitExceeded"}]}}"#.utf8)
    )
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      rateLimited,
      json(#"{"id": "file-rl"}"#, status: 200),
    ])
    var delays: [Double] = []
    let client = DriveUploadClient(
      transport: transport, chunkSize: 1024, sleep: { delays.append($0) })
    let id = try await client.uploadFile(
      name: "audio.m4a",
      parentID: nil,
      mimeType: "audio/mp4",
      data: Data("hello".utf8),
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "file-rl")
    XCTAssertEqual(delays, [2])
  }

  func testDuplicateEntriesThrow() async {
    let transport = ScriptedTransport(responses: [
      json(#"{"files": [{"id": "a"}, {"id": "b"}]}"#)
    ])
    let client = DriveUploadClient(transport: transport)
    do {
      _ = try await client.uploadFile(
        name: "audio.m4a",
        parentID: nil,
        mimeType: "audio/mp4",
        data: Data("hello".utf8),
        artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
      )
      XCTFail("expected duplicateEntries")
    } catch let error as DriveUploadError {
      XCTAssertEqual(error, .duplicateEntries(2))
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertEqual(transport.requests.count, 1)
  }
}

extension DriveUploadTests {
  func testServerErrorReconcilesOffsetBeforeRetry() async throws {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      HTTPResponse(statusCode: 503),
      HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"]),
      json(#"{"id": "file-503"}"#, status: 200),
    ])
    var delays: [Double] = []
    let client = DriveUploadClient(
      transport: transport, chunkSize: 4, sleep: { delays.append($0) })
    let id = try await client.uploadFile(
      name: "video.mp4",
      parentID: nil,
      mimeType: "video/mp4",
      data: Data("0123456789".utf8),
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "file-503")
    XCTAssertEqual(transport.requests[3].headers["Content-Range"], "bytes */10")
    XCTAssertEqual(transport.requests[4].headers["Content-Range"], "bytes 4-7/10")
    XCTAssertEqual(delays, [2])
  }

  func testQueryWithoutRangeRestartsFromZero() async throws {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"]),
      HTTPResponse(statusCode: 503),
      HTTPResponse(statusCode: 308),
      HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"]),
      json(#"{"id": "file-zero"}"#, status: 200),
    ])
    let client = DriveUploadClient(
      transport: transport, chunkSize: 4, sleep: { _ in })
    let id = try await client.uploadFile(
      name: "video.mp4",
      parentID: nil,
      mimeType: "video/mp4",
      data: Data("0123456789".utf8),
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "file-zero")
    // 照会で受信0が判明したため、先頭から送り直している。
    XCTAssertEqual(transport.requests[5].headers["Content-Range"], "bytes 0-3/10")
    XCTAssertEqual(transport.requests[6].headers["Content-Range"], "bytes 4-7/10")
  }

  func testInvalidRangeBeyondTotalThrows() async {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-99"]),
    ])
    let client = DriveUploadClient(
      transport: transport, chunkSize: 4, sleep: { _ in })
    do {
      _ = try await client.uploadFile(
        name: "video.mp4",
        parentID: nil,
        mimeType: "video/mp4",
        data: Data("0123456789".utf8),
        artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
      )
      XCTFail("expected invalidResponse")
    } catch let error as DriveUploadError {
      XCTAssertEqual(error, .invalidResponse)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertEqual(transport.requests.count, 3)
  }

  func testQuerySessionExpiredThrows() async {
    let stalled = HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"])
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      stalled,
      stalled,
      HTTPResponse(statusCode: 404),
    ])
    let client = DriveUploadClient(
      transport: transport, chunkSize: 4, sleep: { _ in })
    do {
      _ = try await client.uploadFile(
        name: "video.mp4",
        parentID: nil,
        mimeType: "video/mp4",
        data: Data("0123456789".utf8),
        artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
      )
      XCTFail("expected sessionExpired")
    } catch let error as DriveUploadError {
      XCTAssertEqual(error, .sessionExpired)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
  }
}

private struct ThrowingTransport: HTTPTransport {
  var responses: [Result<HTTPResponse, Error>]
  final class Counter: @unchecked Sendable {
    var count = 0
    var requests: [HTTPRequest] = []
  }
  var counter = Counter()

  struct StubNetworkError: Error {}

  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    let index = min(counter.count, responses.count - 1)
    counter.count += 1
    counter.requests.append(request)
    return try responses[index].get()
  }
}

extension DriveUploadTests {
  func testTransportErrorOnFindIsRetried() async throws {
    let transport = ThrowingTransport(responses: [
      .failure(ThrowingTransport.StubNetworkError()),
      .success(emptySearch()),
      .success(sessionCreated()),
      .success(json(#"{"id": "file-net"}"#, status: 200)),
    ])
    var delays: [Double] = []
    let client = DriveUploadClient(
      transport: transport, chunkSize: 4, sleep: { delays.append($0) })
    let id = try await client.uploadFile(
      name: "video.mp4",
      parentID: nil,
      mimeType: "video/mp4",
      data: Data("0123".utf8),
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "file-net")
    XCTAssertEqual(delays, [2])
  }

  func testTransportErrorOnChunkReconcilesAndRetries() async throws {
    let transport = ThrowingTransport(responses: [
      .success(emptySearch()),
      .success(sessionCreated()),
      .failure(ThrowingTransport.StubNetworkError()),
      .success(HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"])),
      .success(json(#"{"id": "file-net2"}"#, status: 200)),
    ])
    let client = DriveUploadClient(
      transport: transport, chunkSize: 4, sleep: { _ in })
    let id = try await client.uploadFile(
      name: "video.mp4",
      parentID: nil,
      mimeType: "video/mp4",
      data: Data("0123456789".utf8),
      artifactID: artifactID, policy: allowedPolicy, sharingApproved: true
    )
    XCTAssertEqual(id, "file-net2")
    XCTAssertEqual(transport.counter.count, 5)
    // 照会で分かったサーバ位置（4）から再開していること
    XCTAssertEqual(
      transport.counter.requests[4].headers["Content-Range"], "bytes 4-7/10")
  }

  func testChunkSizeValidation() {
    XCTAssertEqual(DriveUploadClient.validatedChunkSize(4), 4)
    XCTAssertEqual(
      DriveUploadClient.validatedChunkSize(256 * 1024), 256 * 1024)
    XCTAssertEqual(
      DriveUploadClient.validatedChunkSize(256 * 1024 + 1), 512 * 1024)
    XCTAssertEqual(
      DriveUploadClient.validatedChunkSize(8 * 1024 * 1024), 8 * 1024 * 1024)
  }
}
