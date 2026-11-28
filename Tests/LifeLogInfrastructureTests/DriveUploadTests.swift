import LifeLogUseCases
import XCTest

@testable import LifeLogInfrastructure

/// スクリプト化した Mock HTTP トランスポート。リクエストを記録し、
/// 用意した応答（または通信エラー）を順に返す。尽きたら 500 を返す（無限ループ防止はテスト側の責務）。
final class ScriptedTransport: HTTPTransport {
  enum Step {
    case respond(HTTPResponse)
    case fail(Error)
  }

  private(set) var requests: [HTTPRequest] = []
  private var steps: [Step]

  init(responses: [HTTPResponse]) {
    self.steps = responses.map { .respond($0) }
  }

  init(steps: [Step]) {
    self.steps = steps
  }

  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    requests.append(request)
    if steps.isEmpty {
      return HTTPResponse(statusCode: 500)
    }
    switch steps.removeFirst() {
    case .respond(let response):
      return response
    case .fail(let error):
      throw error
    }
  }
}

final class DriveUploadTests: XCTestCase {
  private let artifactID = UUID(uuidString: "22222222-3333-4444-5555-666666666666")!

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
      artifactID: artifactID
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
      artifactID: artifactID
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
      artifactID: artifactID
    )
    XCTAssertEqual(id, "file-2")
    XCTAssertEqual(transport.requests.count, 4)
    XCTAssertEqual(transport.requests[2].headers["Content-Range"], "bytes 0-3/10")
    XCTAssertEqual(transport.requests[3].headers["Content-Range"], "bytes 4-7/10")
  }

  func testRetryOn429QueriesOffsetBeforeResending() async throws {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      HTTPResponse(statusCode: 429),
      // オフセット照会: Range 無し = まだ受け取っていない
      HTTPResponse(statusCode: 308),
      json(#"{"id": "file-3"}"#, status: 200),
    ])
    var delays: [Double] = []
    let client = DriveUploadClient(
      transport: transport,
      chunkSize: 1024,
      sleep: { delays.append($0) },
      jitter: { 0.5 }
    )
    let id = try await client.uploadFile(
      name: "audio.m4a",
      parentID: nil,
      mimeType: "audio/mp4",
      data: Data("hello".utf8),
      artifactID: artifactID
    )
    XCTAssertEqual(id, "file-3")
    // 2 秒 × jitter 0.5
    XCTAssertEqual(delays, [1])
    XCTAssertEqual(transport.requests.count, 5)
    XCTAssertEqual(transport.requests[3].headers["Content-Range"], "bytes */5")
    XCTAssertEqual(transport.requests[3].headers["Content-Length"], "0")
    XCTAssertEqual(transport.requests[3].body, nil)
    XCTAssertEqual(transport.requests[4].headers["Content-Range"], "bytes 0-4/5")
  }

  func test308WithoutRangeRestartsFromZero() async throws {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      // 1 つ目のチャンクが届かなかった（Range 無し = 0 バイト受信）
      HTTPResponse(statusCode: 308),
      HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"]),
      HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-7"]),
      json(#"{"id": "file-4"}"#, status: 200),
    ])
    var delays: [Double] = []
    let client = DriveUploadClient(
      transport: transport,
      chunkSize: 4,
      sleep: { delays.append($0) },
      jitter: { 1 }
    )
    let id = try await client.uploadFile(
      name: "video.mp4",
      parentID: nil,
      mimeType: "video/mp4",
      data: Data("0123456789".utf8),
      artifactID: artifactID
    )
    XCTAssertEqual(id, "file-4")
    let ranges = transport.requests.dropFirst(2).map { $0.headers["Content-Range"] }
    XCTAssertEqual(ranges, ["bytes 0-3/10", "bytes 0-3/10", "bytes 4-7/10", "bytes 8-9/10"])
    XCTAssertEqual(delays, [2])
  }

  func testUploadThatNeverProgressesGivesUp() async {
    let transport = ScriptedTransport(responses: [
      emptySearch(),
      sessionCreated(),
      HTTPResponse(statusCode: 308),
      HTTPResponse(statusCode: 308),
      HTTPResponse(statusCode: 308),
    ])
    let client = DriveUploadClient(
      transport: transport,
      retryPolicy: RetryPolicy(maxAttempts: 2),
      chunkSize: 4,
      sleep: { _ in },
      jitter: { 1 }
    )
    do {
      _ = try await client.uploadFile(
        name: "video.mp4",
        parentID: nil,
        mimeType: "video/mp4",
        data: Data("0123456789".utf8),
        artifactID: artifactID
      )
      XCTFail("expected the stalled upload to give up")
    } catch let error as DriveUploadError {
      XCTAssertEqual(error, .httpStatus(308))
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertEqual(transport.requests.count, 4)
  }

  func testRangeOutsideFileIsRejected() {
    let response = HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-99"])
    XCTAssertThrowsError(try DriveUploadClient.confirmedBytes(from: response, total: 10))
  }

  func testTransportErrorQueriesOffsetAndResumes() async throws {
    let transport = ScriptedTransport(steps: [
      .respond(emptySearch()),
      .respond(sessionCreated()),
      .respond(HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-3"])),
      .fail(URLError(.networkConnectionLost)),
      // 照会すると、切断前に 2 つ目のチャンクの一部（4〜5）まで届いていた
      .respond(HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-5"])),
      .respond(HTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-9"])),
      // 全バイト受信済みの 308 のあとは、照会で完了応答を受け取る
      .respond(json(#"{"id": "file-5"}"#, status: 200)),
    ])
    var delays: [Double] = []
    let client = DriveUploadClient(
      transport: transport,
      chunkSize: 4,
      sleep: { delays.append($0) },
      jitter: { 1 }
    )
    let id = try await client.uploadFile(
      name: "video.mp4",
      parentID: nil,
      mimeType: "video/mp4",
      data: Data("0123456789".utf8),
      artifactID: artifactID
    )
    XCTAssertEqual(id, "file-5")
    let ranges = transport.requests.dropFirst(2).map { $0.headers["Content-Range"] }
    XCTAssertEqual(
      ranges,
      ["bytes 0-3/10", "bytes 4-7/10", "bytes */10", "bytes 6-9/10", "bytes */10"]
    )
    XCTAssertEqual(delays, [2])
  }

  func testNonTransientTransportErrorIsNotRetried() async {
    let transport = ScriptedTransport(steps: [.fail(URLError(.badURL))])
    let client = DriveUploadClient(transport: transport, sleep: { _ in }, jitter: { 1 })
    do {
      _ = try await client.findFile(artifactID: artifactID)
      XCTFail("expected badURL")
    } catch let error as URLError {
      XCTAssertEqual(error.code, .badURL)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testRetryGivesUpAfterLimit() async {
    // 応答が尽きると ScriptedTransport は 500 を返し続ける
    let transport = ScriptedTransport(responses: [])
    var delays: [Double] = []
    let client = DriveUploadClient(
      transport: transport,
      retryPolicy: RetryPolicy(maxAttempts: 3),
      sleep: { delays.append($0) },
      jitter: { 1 }
    )
    do {
      _ = try await client.findFile(artifactID: artifactID)
      XCTFail("expected httpStatus(500)")
    } catch let error as DriveUploadError {
      XCTAssertEqual(error, .httpStatus(500))
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    XCTAssertEqual(transport.requests.count, 3)
    XCTAssertEqual(delays, [2, 4])
  }

  func testRateLimited403IsRetried() async throws {
    let rateLimited = json(
      #"{"error": {"code": 403, "errors": [{"reason": "userRateLimitExceeded"}]}}"#,
      status: 403
    )
    let transport = ScriptedTransport(responses: [rateLimited, emptySearch()])
    let client = DriveUploadClient(transport: transport, sleep: { _ in }, jitter: { 1 })
    let existing = try await client.findFile(artifactID: artifactID)
    XCTAssertNil(existing)
    XCTAssertEqual(transport.requests.count, 2)
  }

  func testFindFileExcludesTrashedFiles() async throws {
    let transport = ScriptedTransport(responses: [emptySearch()])
    let client = DriveUploadClient(transport: transport)
    _ = try await client.findFile(artifactID: artifactID)
    let url = try XCTUnwrap(URLComponents(string: transport.requests[0].url))
    let query = try XCTUnwrap(url.queryItems?.first { $0.name == "q" }?.value)
    XCTAssertTrue(query.contains("trashed = false"), query)
    XCTAssertTrue(query.contains(artifactID.uuidString), query)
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
        artifactID: artifactID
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
        artifactID: artifactID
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
