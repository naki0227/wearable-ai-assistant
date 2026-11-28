import XCTest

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
      artifactID: artifactID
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
