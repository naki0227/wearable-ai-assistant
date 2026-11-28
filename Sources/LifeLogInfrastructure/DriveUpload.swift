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

public protocol HTTPTransport: Sendable {
  func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public enum DriveUploadError: Error, Equatable, Sendable {
  /// 401: 認証の更新が必要。再試行しない。
  case unauthorized
  /// 403: 権限の再確認が必要。再試行しない（レート制限の 403 は除く）。
  case forbidden
  case httpStatus(Int)
  case missingSessionURI
  case invalidResponse
  /// 308 が続くのにサーバ提示オフセットが前進しない。
  case noProgress
  /// アップロードセッションの期限切れ（404）。セッションを作り直す必要がある。
  case sessionExpired
  /// 一意キーに対して既存ファイルが複数ある（重複作成が起きている）。
  case duplicateEntries(Int)
  /// アップロード中に中身（ファイル）のサイズが変わった、または読めなかった。
  case sourceChanged
}

/// Google Drive resumable upload のクライアント（計画書 第7節）。
/// 手順は Google の resumable upload（session URI、PUT、Content-Range、308、オフセット照会）に従い、
/// iOS 独自の resume 仕組みとは混同しない。
/// 重複作成対策として appProperties の一意キーで事前にサーバ照合する。
public struct DriveUploadClient: Sendable {
  /// Google の仕様で、最終チャンク以外は 256 KiB の倍数でなければならない。
  public static let chunkGranularity = 256 * 1024

  private let transport: HTTPTransport
  private let retryPolicy: RetryPolicy
  private let chunkSize: Int
  private let sleep: (Double) async -> Void
  private let jitterFactor: @Sendable () -> Double

  public init(
    transport: HTTPTransport,
    retryPolicy: RetryPolicy = RetryPolicy(),
    chunkSize: Int = 8 * 1024 * 1024,
    sleep: @escaping (Double) async -> Void = { seconds in
      // 既定は実際に待つ。テストでは記録用に差し替える。
      try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    },
    jitterFactor: @escaping @Sendable () -> Double = { 1.0 }
  ) {
    self.transport = transport
    self.retryPolicy = retryPolicy
    self.chunkSize = Self.validatedChunkSize(chunkSize)
    self.sleep = sleep
    self.jitterFactor = jitterFactor
  }

  /// チャンクサイズの検証。256 KiB 以上の指定は倍数へ切り上げる。
  /// それ未満は Mock テスト用の小さいチャンクとして、そのまま通す。
  static func validatedChunkSize(_ requested: Int) -> Int {
    guard requested >= chunkGranularity else { return max(1, requested) }
    let remainder = requested % chunkGranularity
    return remainder == 0 ? requested : requested + (chunkGranularity - remainder)
  }

  /// appProperties の一意キー名。
  public static let artifactKeyProperty = "lifelog_artifact_id"

  /// ファイルをアップロードし、Drive のファイル ID を返す。
  /// 既に同じ artifactID のファイルが存在すれば、それを返して再作成しない。
  /// 外部送信ゲート（ポリシーの許可 AND セッションの共有承認）を通らない限り
  /// 送信しない。ゲートはこの入口に組み込み、呼び出し側の任意チェックに依存しない。
  ///
  /// 中身は source から必要な範囲だけを読む（ファイルを丸ごとメモリに載せない）。
  public func uploadFile(
    name: String,
    parentID: String?,
    mimeType: String,
    source: any UploadSource,
    artifactID: UUID,
    policy: PermissionPolicy,
    sharingApproved: Bool
  ) async throws -> String {
    try ShareGate.validateUpload(policy: policy, sharingApproved: sharingApproved)
    if let existing = try await findFile(artifactID: artifactID) {
      return existing
    }
    let sessionURI = try await initiateSession(
      name: name,
      parentID: parentID,
      mimeType: mimeType,
      totalBytes: source.byteCount,
      artifactID: artifactID
    )
    return try await uploadChunks(sessionURI: sessionURI, source: source)
  }

  /// メモリ上のデータを送る入口（manifest などの小さな中身とテスト用）。
  public func uploadFile(
    name: String,
    parentID: String?,
    mimeType: String,
    data: Data,
    artifactID: UUID,
    policy: PermissionPolicy,
    sharingApproved: Bool
  ) async throws -> String {
    try await uploadFile(
      name: name,
      parentID: parentID,
      mimeType: mimeType,
      source: DataUploadSource(data),
      artifactID: artifactID,
      policy: policy,
      sharingApproved: sharingApproved
    )
  }

  /// appProperties の一意キーで既存ファイルを照合する（ゴミ箱内は対象外）。
  /// 一意キーに対して複数件返るのは前提崩れとしてエラーにする。
  public func findFile(artifactID: UUID) async throws -> String? {
    let query =
      "appProperties has { key='\(Self.artifactKeyProperty)' and value='\(artifactID.uuidString)' }"
      + " and trashed = false"
    var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
    components.queryItems = [
      URLQueryItem(name: "q", value: query),
      URLQueryItem(name: "fields", value: "files(id)"),
    ]
    let response = try await sendWithRetry(
      HTTPRequest(method: "GET", url: components.url!.absoluteString)
    )
    guard response.statusCode == 200 else {
      throw DriveUploadError.httpStatus(response.statusCode)
    }
    let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
    let files = object?["files"] as? [[String: Any]] ?? []
    if files.count > 1 {
      throw DriveUploadError.duplicateEntries(files.count)
    }
    return files.first?["id"] as? String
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
    let response = try await sendWithRetry(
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

  private func uploadChunks(sessionURI: String, source: any UploadSource) async throws -> String {
    let total = source.byteCount
    var offset = 0
    var attempt = 0
    var consecutiveStalls = 0
    while true {
      let end = min(offset + chunkSize, total)
      let chunk = total == 0 ? Data() : try source.read(offset: offset, length: end - offset)
      let range = total == 0 ? "bytes */0" : "bytes \(offset)-\(end - 1)/\(total)"
      let response: HTTPResponse
      do {
        response = try await transport.send(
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
      } catch {
        // 通信エラー: 応答が無いため、サーバがどこまで受けたか照会してから
        // 再試行する（届いているのに送り直すと位置がずれる）。
        if Self.isCancellation(error) { throw error }
        switch try await queryServerOffset(sessionURI: sessionURI, total: total) {
        case .completed(let fileID):
          return fileID
        case .offset(let serverOffset):
          if serverOffset > offset {
            // データは届いていた（応答だけが失われた）。前進した場合は
            // 308 経路と揃えて試行回数をリセットし、待たずに続ける。
            offset = serverOffset
            attempt = 0
            consecutiveStalls = 0
            continue
          }
          offset = serverOffset
        }
        attempt += 1
        guard retryPolicy.canRetry(completedAttempts: attempt) else {
          throw error
        }
        await sleep(
          retryPolicy.delaySeconds(forAttempt: attempt, jitterFactor: jitterFactor()))
        continue
      }
      switch response.statusCode {
      case 200, 201:
        return try parseFileID(response)
      case 308:
        // サーバ提示オフセットは必ず検証する。今回送った範囲を超える値は
        // 未送信分を飛ばすことになり、総量超過は応答自体が不正。
        if let candidate = rangeEndPlusOne(response) {
          if candidate > end || candidate > total {
            throw DriveUploadError.invalidResponse
          }
          if candidate > offset {
            offset = candidate
            attempt = 0
            consecutiveStalls = 0
            continue
          }
        }
        // 前進しなかった場合は状態照会でサーバの実位置に合わせる。
        // 照会でも進まず、停滞が上限を超えたら諦める（無限ループ防止）。
        consecutiveStalls += 1
        guard consecutiveStalls <= 3 else {
          throw DriveUploadError.noProgress
        }
        switch try await queryServerOffset(sessionURI: sessionURI, total: total) {
        case .completed(let fileID):
          return fileID
        case .offset(let serverOffset):
          if serverOffset > offset {
            consecutiveStalls = 0
          } else {
            consecutiveStalls += 1
            guard consecutiveStalls <= 3 else {
              throw DriveUploadError.noProgress
            }
          }
          offset = serverOffset
          attempt = 0
        }
      default:
        if isRetryableResponse(response) {
          if (500...599).contains(response.statusCode) {
            // 5xx ではサーバがチャンクの一部を保存済みの可能性がある。
            // 再送前に状態照会でサーバ位置へ合わせる（正規の再開手順）。
            switch try await queryServerOffset(sessionURI: sessionURI, total: total) {
            case .completed(let fileID):
              return fileID
            case .offset(let serverOffset):
              offset = serverOffset
            }
          }
          attempt += 1
          guard retryPolicy.canRetry(completedAttempts: attempt) else {
            throw DriveUploadError.httpStatus(response.statusCode)
          }
          await sleep(
            retryPolicy.delaySeconds(forAttempt: attempt, jitterFactor: jitterFactor()))
          continue
        }
        try validateAuth(response)
        throw DriveUploadError.httpStatus(response.statusCode)
      }
    }
  }

  private enum OffsetQueryResult {
    case offset(Int)
    case completed(String)
  }

  /// 状態照会（Content-Range: bytes */total）。応答の Range が無い場合は
  /// 「サーバ受信済みは 0 バイト」として扱う（resumable upload の仕様）。
  /// 照会自体の一時失敗は sendWithRetry で再試行し、404 はセッション期限切れ。
  private func queryServerOffset(sessionURI: String, total: Int) async throws
    -> OffsetQueryResult
  {
    let response = try await sendWithRetry(
      HTTPRequest(
        method: "PUT",
        url: sessionURI,
        headers: [
          "Content-Length": "0",
          "Content-Range": "bytes */\(total)",
        ]
      )
    )
    if response.statusCode == 200 || response.statusCode == 201 {
      return .completed(try parseFileID(response))
    }
    if response.statusCode == 404 {
      throw DriveUploadError.sessionExpired
    }
    try validateAuth(response)
    guard response.statusCode == 308 else {
      throw DriveUploadError.httpStatus(response.statusCode)
    }
    let serverOffset = rangeEndPlusOne(response) ?? 0
    guard serverOffset <= total else {
      throw DriveUploadError.invalidResponse
    }
    if total > 0 && serverOffset == total {
      // 全量受信済みなら完了応答が返るはずで、308 のままは応答不正として扱う。
      throw DriveUploadError.invalidResponse
    }
    return .offset(serverOffset)
  }

  private func parseFileID(_ response: HTTPResponse) throws -> String {
    let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
    guard let id = object?["id"] as? String else {
      throw DriveUploadError.invalidResponse
    }
    return id
  }

  /// Range ヘッダ（bytes=0-N）から「次に送るべきオフセット」を返す。無ければ nil。
  private func rangeEndPlusOne(_ response: HTTPResponse) -> Int? {
    guard let rangeHeader = response.header("Range"),
      let last = rangeHeader.split(separator: "-").last,
      let lastByte = Int(last)
    else {
      return nil
    }
    return lastByte + 1
  }

  /// キャンセルの判定。URLSession 実装では URLError(.cancelled) で届くため、
  /// CancellationError だけでなくそちらも見る。
  private static func isCancellation(_ error: Error) -> Bool {
    if error is CancellationError || Task.isCancelled { return true }
    if let urlError = error as? URLError, urlError.code == .cancelled { return true }
    return false
  }

  /// 403 のうちレート制限（rateLimitExceeded 等）は再試行対象として扱う。
  private func isRateLimitResponse(_ response: HTTPResponse) -> Bool {
    guard response.statusCode == 403 else { return false }
    let body = String(decoding: response.body, as: UTF8.self)
    return body.contains("rateLimitExceeded") || body.contains("userRateLimitExceeded")
  }

  private func isRetryableResponse(_ response: HTTPResponse) -> Bool {
    RetryPolicy.isRetryable(httpStatusCode: response.statusCode)
      || isRateLimitResponse(response)
  }

  /// 検索・開始リクエスト用の共通送信。再試行対象は RetryPolicy で再送し、
  /// 401 と（レート制限でない）403 は型付きエラーで即座に失敗する。
  /// DriveFolderResolver と送信規約を共有するため internal にしている。
  func sendWithRetry(_ request: HTTPRequest) async throws -> HTTPResponse {
    var attempt = 0
    while true {
      let response: HTTPResponse
      do {
        response = try await transport.send(request)
      } catch {
        // 通信エラー（タイムアウト・接続断）も再試行対象にする。
        // モバイルでは最もよく起きる失敗で、応答ステータスでは表れない。
        if Self.isCancellation(error) { throw error }
        attempt += 1
        guard retryPolicy.canRetry(completedAttempts: attempt) else {
          throw error
        }
        await sleep(
          retryPolicy.delaySeconds(forAttempt: attempt, jitterFactor: jitterFactor()))
        continue
      }
      if isRetryableResponse(response) {
        attempt += 1
        guard retryPolicy.canRetry(completedAttempts: attempt) else {
          throw DriveUploadError.httpStatus(response.statusCode)
        }
        await sleep(
          retryPolicy.delaySeconds(forAttempt: attempt, jitterFactor: jitterFactor()))
        continue
      }
      try validateAuth(response)
      return response
    }
  }

  func validateAuth(_ response: HTTPResponse) throws {
    if response.statusCode == 401 {
      throw DriveUploadError.unauthorized
    }
    if response.statusCode == 403 && !isRateLimitResponse(response) {
      throw DriveUploadError.forbidden
    }
  }
}
