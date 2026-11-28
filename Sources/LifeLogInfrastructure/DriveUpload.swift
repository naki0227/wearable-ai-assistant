import Foundation
import LifeLogDomain
import LifeLogUseCases

/// HTTP 送受信の最小表現。URLSession への置き換えと Mock 差し替えの境界。
public struct HTTPRequest: Equatable, Sendable {
  public var method: String
  public var url: String
  public var headers: [String: String]
  public var body: Data?

  public init(method: String, url: String, headers: [String: String] = [:], body: Data? = nil) {
    self.method = method
    self.url = url
    self.headers = headers
    self.body = body
  }
}

public struct HTTPResponse: Equatable, Sendable {
  public var statusCode: Int
  public var headers: [String: String]
  public var body: Data

  public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
    self.statusCode = statusCode
    self.headers = headers
    self.body = body
  }

  /// HTTP ヘッダは大文字小文字を区別しないため、小文字化して引く。
  public func header(_ name: String) -> String? {
    headers.first { $0.key.lowercased() == name.lowercased() }?.value
  }
}

public protocol HTTPTransport {
  func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public enum DriveUploadError: Error, Equatable, Sendable {
  /// 401: 認証の更新が必要。再試行しない。
  case unauthorized
  /// 403: 権限の再確認が必要。再試行しない。
  case forbidden
  case httpStatus(Int)
  case missingSessionURI
  case invalidResponse
}

/// Google Drive resumable upload のクライアント（計画書 第7節）。
/// 手順は Google の resumable upload（session URI、PUT、Content-Range、308、オフセット照会）に従い、
/// iOS 独自の resume 仕組みとは混同しない。
/// 重複作成対策として appProperties の一意キーで事前にサーバ照合する。
public struct DriveUploadClient {
  private let transport: HTTPTransport
  private let retryPolicy: RetryPolicy
  private let chunkSize: Int
  private let sleep: (Double) async -> Void

  public init(
    transport: HTTPTransport,
    retryPolicy: RetryPolicy = RetryPolicy(),
    chunkSize: Int = 8 * 1024 * 1024,
    sleep: @escaping (Double) async -> Void = { _ in }
  ) {
    self.transport = transport
    self.retryPolicy = retryPolicy
    self.chunkSize = chunkSize
    self.sleep = sleep
  }

  /// appProperties の一意キー名。
  public static let artifactKeyProperty = "lifelog_artifact_id"

  /// ファイルをアップロードし、Drive のファイル ID を返す。
  /// 既に同じ artifactID のファイルが存在すれば、それを返して再作成しない。
  public func uploadFile(
    name: String,
    parentID: String?,
    mimeType: String,
    data: Data,
    artifactID: UUID
  ) async throws -> String {
    if let existing = try await findFile(artifactID: artifactID) {
      return existing
    }
    let sessionURI = try await initiateSession(
      name: name,
      parentID: parentID,
      mimeType: mimeType,
      totalBytes: data.count,
      artifactID: artifactID
    )
    return try await uploadChunks(sessionURI: sessionURI, data: data)
  }

  /// appProperties の一意キーで既存ファイルを照合する。
  public func findFile(artifactID: UUID) async throws -> String? {
    let query =
      "appProperties has { key='\(Self.artifactKeyProperty)' and value='\(artifactID.uuidString)' }"
    var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
    components.queryItems = [
      URLQueryItem(name: "q", value: query),
      URLQueryItem(name: "fields", value: "files(id)"),
    ]
    let response = try await transport.send(
      HTTPRequest(method: "GET", url: components.url!.absoluteString)
    )
    try validateAuth(response)
    guard response.statusCode == 200 else {
      throw DriveUploadError.httpStatus(response.statusCode)
    }
    let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
    let files = object?["files"] as? [[String: Any]]
    return files?.first?["id"] as? String
  }

  private func initiateSession(
    name: String,
    parentID: String?,
    mimeType: String,
    totalBytes: Int,
    artifactID: UUID
  ) async throws -> String {
    var metadata: [String: Any] = [
      "name": name,
      "appProperties": [Self.artifactKeyProperty: artifactID.uuidString],
    ]
    if let parentID {
      metadata["parents"] = [parentID]
    }
    let body = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
    let url =
      "https://www.googleapis.com/upload/drive/v3/files"
      + "?uploadType=resumable&fields=id"
    let response = try await transport.send(
      HTTPRequest(
        method: "POST",
        url: url,
        headers: [
          "Content-Type": "application/json; charset=UTF-8",
          "X-Upload-Content-Type": mimeType,
          "X-Upload-Content-Length": String(totalBytes),
        ],
        body: body
      )
    )
    try validateAuth(response)
    guard response.statusCode == 200 else {
      throw DriveUploadError.httpStatus(response.statusCode)
    }
    guard let location = response.header("Location") else {
      throw DriveUploadError.missingSessionURI
    }
    return location
  }

  private func uploadChunks(sessionURI: String, data: Data) async throws -> String {
    let total = data.count
    var offset = 0
    var attempt = 0
    while true {
      let end = min(offset + chunkSize, total)
      let chunk = total == 0 ? Data() : data.subdata(in: offset..<end)
      let range = total == 0 ? "bytes */0" : "bytes \(offset)-\(end - 1)/\(total)"
      let response = try await transport.send(
        HTTPRequest(
          method: "PUT",
          url: sessionURI,
          headers: [
            "Content-Length": String(chunk.count),
            "Content-Range": range,
          ],
          body: chunk
        )
      )
      try validateAuth(response)
      switch response.statusCode {
      case 200, 201:
        let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
        guard let id = object?["id"] as? String else {
          throw DriveUploadError.invalidResponse
        }
        return id
      case 308:
        // Range: bytes=0-N が返れば N+1 から再開。無ければ現在位置から続行する。
        if let rangeHeader = response.header("Range"),
          let last = rangeHeader.split(separator: "-").last,
          let lastByte = Int(last)
        {
          offset = lastByte + 1
        } else if total == 0 {
          throw DriveUploadError.invalidResponse
        } else {
          offset = end
        }
        attempt = 0
      default:
        if RetryPolicy.isRetryable(httpStatusCode: response.statusCode) {
          attempt += 1
          guard retryPolicy.canRetry(completedAttempts: attempt) else {
            throw DriveUploadError.httpStatus(response.statusCode)
          }
          await sleep(retryPolicy.delaySeconds(forAttempt: attempt))
          continue
        }
        throw DriveUploadError.httpStatus(response.statusCode)
      }
    }
  }

  private func validateAuth(_ response: HTTPResponse) throws {
    if response.statusCode == 401 {
      throw DriveUploadError.unauthorized
    }
    if response.statusCode == 403 {
      throw DriveUploadError.forbidden
    }
  }
}
