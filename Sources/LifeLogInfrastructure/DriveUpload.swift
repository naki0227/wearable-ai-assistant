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
  private let jitter: () -> Double

  /// - sleep: 既定は実時間で待つ。テストでは記録だけする関数を渡す。
  /// - jitter: バックオフ遅延に掛ける係数。端末が揃って同時に再試行しないよう既定は 0.5〜1.0 の乱数。
  public init(
    transport: HTTPTransport,
    retryPolicy: RetryPolicy = RetryPolicy(),
    chunkSize: Int = 8 * 1024 * 1024,
    sleep: @escaping (Double) async -> Void = { seconds in
      try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    },
    jitter: @escaping () -> Double = { Double.random(in: 0.5...1.0) }
  ) {
    self.transport = transport
    self.retryPolicy = retryPolicy
    self.chunkSize = chunkSize
    self.sleep = sleep
    self.jitter = jitter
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
  /// ゴミ箱のファイルは除く。ゴミ箱にしか無いものを「アップロード済み」とみなすと、
  /// 後でローカル原本を消したときに原本がゴミ箱にしか残らないため。
  public func findFile(artifactID: UUID) async throws -> String? {
    let query =
      "appProperties has { key='\(Self.artifactKeyProperty)' and value='\(artifactID.uuidString)' }"
      + " and trashed = false"
    var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
    components.queryItems = [
      URLQueryItem(name: "q", value: query),
      URLQueryItem(name: "fields", value: "files(id)"),
    ]
    let response = try await sendRetrying(
      HTTPRequest(method: "GET", url: components.url!.absoluteString)
    )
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
    let response = try await sendRetrying(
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
    guard response.statusCode == 200 else {
      throw DriveUploadError.httpStatus(response.statusCode)
    }
    guard let location = response.header("Location") else {
      throw DriveUploadError.missingSessionURI
    }
    return location
  }

  /// チャンクを順に送る。一時的な失敗のあとは同じチャンクを盲目的に送り直さず、
  /// まずオフセット照会（`Content-Range: bytes */total`）でサーバの受信位置を確かめてから再開する。
  private func uploadChunks(sessionURI: String, data: Data) async throws -> String {
    let total = data.count
    var offset = 0
    var failures = 0
    var needsStatusQuery = false
    while true {
      let isStatusQuery = needsStatusQuery
      let request: HTTPRequest
      if isStatusQuery {
        request = HTTPRequest(
          method: "PUT",
          url: sessionURI,
          headers: ["Content-Length": "0", "Content-Range": "bytes */\(total)"]
        )
      } else {
        let end = min(offset + chunkSize, total)
        let chunk = total == 0 ? Data() : data.subdata(in: offset..<end)
        let range = total == 0 ? "bytes */0" : "bytes \(offset)-\(end - 1)/\(total)"
        request = HTTPRequest(
          method: "PUT",
          url: sessionURI,
          headers: [
            "Content-Length": String(chunk.count),
            "Content-Range": range,
          ],
          body: chunk
        )
      }

      let response: HTTPResponse
      switch try await attempt(request) {
      case .transient(let failure):
        failures += 1
        try await backOff(afterFailures: failures, lastFailure: failure)
        needsStatusQuery = true
        continue
      case .response(let value):
        response = value
      }
      needsStatusQuery = false

      switch response.statusCode {
      case 200, 201:
        let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
        guard let id = object?["id"] as? String else {
          throw DriveUploadError.invalidResponse
        }
        return id
      case 308:
        if total == 0 {
          throw DriveUploadError.invalidResponse
        }
        let confirmed = try Self.confirmedBytes(from: response, total: total)
        if confirmed > offset {
          failures = 0
        } else if !isStatusQuery {
          // チャンクを送ったのに受信位置が進まない。サーバが受け取れていないので、
          // 無限に送り続けないよう一時的な失敗として数える。
          failures += 1
          try await backOff(afterFailures: failures, lastFailure: .status(308))
        }
        offset = confirmed
        // 全バイト受信済みなのに完了応答が来ていない。空のチャンクは送れないので、
        // 照会してファイル ID を含む完了応答を受け取る。
        needsStatusQuery = offset == total
      default:
        throw DriveUploadError.httpStatus(response.statusCode)
      }
    }
  }

  /// 308 応答の `Range: bytes=0-N` から、サーバが受け取ったバイト数（N+1）を返す。
  /// Range ヘッダが無いのは「まだ 1 バイトも受け取っていない」という意味（Google の仕様）なので 0。
  static func confirmedBytes(from response: HTTPResponse, total: Int) throws -> Int {
    guard let rangeHeader = response.header("Range") else {
      return 0
    }
    guard let last = rangeHeader.split(separator: "-").last,
      let lastByte = Int(last.trimmingCharacters(in: .whitespaces)),
      lastByte >= 0, lastByte < total
    else {
      throw DriveUploadError.invalidResponse
    }
    return lastByte + 1
  }

  // MARK: - 再試行

  private enum TransientFailure {
    case status(Int)
    case transport(Error)
  }

  private enum AttemptResult {
    case response(HTTPResponse)
    case transient(TransientFailure)
  }

  /// 1 回送信し、一時的な失敗（429・5xx・403 のレート制限・通信断）かどうかを分ける。
  /// 401 と、レート制限以外の 403 はここで型付きエラーにする（再試行しない）。
  private func attempt(_ request: HTTPRequest) async throws -> AttemptResult {
    let response: HTTPResponse
    do {
      response = try await transport.send(request)
    } catch {
      if Self.isTransientTransportError(error) {
        return .transient(.transport(error))
      }
      throw error
    }
    switch response.statusCode {
    case 401:
      throw DriveUploadError.unauthorized
    case 403:
      if Self.isRateLimited(response) {
        return .transient(.status(403))
      }
      throw DriveUploadError.forbidden
    case let code where RetryPolicy.isRetryable(httpStatusCode: code):
      return .transient(.status(code))
    default:
      return .response(response)
    }
  }

  /// 一時的な失敗をバックオフ付きで再試行し、それ以外の応答を返す（照会・セッション開始用）。
  private func sendRetrying(_ request: HTTPRequest) async throws -> HTTPResponse {
    var failures = 0
    while true {
      switch try await attempt(request) {
      case .response(let response):
        return response
      case .transient(let failure):
        failures += 1
        try await backOff(afterFailures: failures, lastFailure: failure)
      }
    }
  }

  /// 再試行できるなら待ち、上限に達していれば最後の失敗を投げる。
  private func backOff(afterFailures failures: Int, lastFailure: TransientFailure) async throws {
    guard retryPolicy.canRetry(completedAttempts: failures) else {
      switch lastFailure {
      case .status(let code):
        throw DriveUploadError.httpStatus(code)
      case .transport(let error):
        throw error
      }
    }
    await sleep(retryPolicy.delaySeconds(forAttempt: failures, jitterFactor: jitter()))
  }

  /// Drive はレート制限を 403 でも返す（reason が rateLimitExceeded / userRateLimitExceeded）。
  /// これは権限の問題ではないので、429 と同じく再試行する。
  static func isRateLimited(_ response: HTTPResponse) -> Bool {
    guard
      let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
      let error = object["error"] as? [String: Any],
      let errors = error["errors"] as? [[String: Any]]
    else {
      return false
    }
    let rateLimitReasons: Set<String> = ["rateLimitExceeded", "userRateLimitExceeded"]
    return errors.contains { ($0["reason"] as? String).map(rateLimitReasons.contains) ?? false }
  }

  /// 回線の切断・タイムアウトなど、時間をおけば直る可能性がある通信エラー。
  /// キャンセルや URL の誤りなどは再試行しても直らないので含めない。
  static func isTransientTransportError(_ error: Error) -> Bool {
    guard let urlError = error as? URLError else {
      return false
    }
    switch urlError.code {
    case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
      .cannotFindHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
      return true
    default:
      return false
    }
  }
}
