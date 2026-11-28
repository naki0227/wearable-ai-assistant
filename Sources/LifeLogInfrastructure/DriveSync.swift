import Foundation
import LifeLogDomain
import LifeLogUseCases

/// Drive のフォルダ解決（検索 → なければ作成）。
/// 送信は DriveUploadClient と同じ規約（再試行・401/403 の型付き分類）を通す。
/// フォルダ作成は外部への書き込みなので、findOrCreateFolder は ShareGate の
/// 検証を必須にしている（低レベルの find/create は構成要素として残す）。
public struct DriveFolderResolver: Sendable {
  private let client: DriveUploadClient

  public init(client: DriveUploadClient) {
    self.client = client
  }

  public func findOrCreateFolder(
    name: String,
    parentID: String?,
    policy: PermissionPolicy,
    sharingApproved: Bool
  ) async throws -> String {
    try ShareGate.validateUpload(policy: policy, sharingApproved: sharingApproved)
    if let existing = try await findFolder(name: name, parentID: parentID) {
      return existing
    }
    return try await createFolder(name: name, parentID: parentID)
  }

  public func findFolder(name: String, parentID: String?) async throws -> String? {
    var query =
      "name = '\(Self.escapeQueryValue(name))'"
      + " and mimeType = 'application/vnd.google-apps.folder'"
      + " and trashed = false"
    if let parentID {
      query += " and '\(Self.escapeQueryValue(parentID))' in parents"
    } else {
      // ルート解決は Drive 直下に限定する。同名フォルダが共有フォルダ等に
      // あっても、それを記録の保存先にしない（プライバシー境界）。
      query += " and 'root' in parents"
    }
    var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
    components.queryItems = [
      URLQueryItem(name: "q", value: query),
      URLQueryItem(name: "fields", value: "files(id)"),
    ]
    let response = try await client.sendWithRetry(
      HTTPRequest(method: "GET", url: components.url!.absoluteString)
    )
    guard response.statusCode == 200 else {
      throw DriveUploadError.httpStatus(response.statusCode)
    }
    let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
    let files = object?["files"] as? [[String: Any]] ?? []
    guard let first = files.first else { return nil }
    guard let id = first["id"] as? String else {
      throw DriveUploadError.invalidResponse
    }
    // 同名フォルダが複数ある場合は最初の1件を採用して続行する。
    // エラーにすると手作業で消すまで全同期が止まり続けるため。
    return id
  }

  public func createFolder(name: String, parentID: String?) async throws -> String {
    var metadata: [String: Any] = [
      "name": name,
      "mimeType": "application/vnd.google-apps.folder",
    ]
    if let parentID {
      metadata["parents"] = [parentID]
    }
    let body = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
    let response = try await client.sendWithRetry(
      HTTPRequest(
        method: "POST",
        url: "https://www.googleapis.com/drive/v3/files?fields=id",
        headers: ["Content-Type": "application/json; charset=UTF-8"],
        body: body
      )
    )
    guard response.statusCode == 200 else {
      throw DriveUploadError.httpStatus(response.statusCode)
    }
    let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
    guard let id = object?["id"] as? String else {
      throw DriveUploadError.invalidResponse
    }
    return id
  }

  private static func escapeQueryValue(_ value: String) -> String {
    value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "'", with: "\\'")
  }
}

/// セッション単位の Drive 同期。ルートフォルダ → セッションフォルダを作り、
/// 成果物と manifest.json をアップロードして UploadJob の結果を返す。
///
/// ゲート: ポリシーの外部送信許可とセッションの共有承認が揃わない場合、
/// フォルダ作成を含む一切のリクエストを送らず、全ジョブを blocked で返す。
/// 個別の失敗はそのジョブを failed にし、残りは続行する。
///
/// ジョブの意味: 返る UploadJob は呼び出しごとの記録で、attempts は
/// 「uploadFile を呼んだ回数」を数える（内部の HTTP 再試行は含まない）。
/// 失敗ジョブには nextRetryAt を設定する。ファイル自体の重複排除は
/// artifactID の一意キーで Drive 全体に対して効くため、artifactID は
/// セッションをまたいで再利用しないこと（呼び出し側の契約）。
public struct DriveSyncCoordinator: Sendable {
  public struct ArtifactPayload: Sendable {
    public let artifactID: UUID
    public let name: String
    public let mimeType: String
    public let source: any UploadSource

    public init(artifactID: UUID, name: String, mimeType: String, source: any UploadSource) {
      self.artifactID = artifactID
      self.name = name
      self.mimeType = mimeType
      self.source = source
    }

    /// メモリ上のデータを送る（manifest などの小さな中身とテスト用）。
    public init(artifactID: UUID, name: String, mimeType: String, data: Data) {
      self.init(
        artifactID: artifactID, name: name, mimeType: mimeType, source: DataUploadSource(data))
    }

    /// ローカルファイルを送る。中身は送るときに必要な範囲だけ読む。
    public init(artifactID: UUID, name: String, mimeType: String, fileURL: URL) throws {
      self.init(
        artifactID: artifactID, name: name, mimeType: mimeType,
        source: try FileUploadSource(fileURL: fileURL))
    }
  }

  public static let rootFolderName = "WearableLifeLog"

  private let client: DriveUploadClient
  private let folders: DriveFolderResolver
  private let retryPolicy: RetryPolicy
  private let now: @Sendable () -> Date

  public init(
    client: DriveUploadClient,
    folders: DriveFolderResolver,
    retryPolicy: RetryPolicy = RetryPolicy(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.client = client
    self.folders = folders
    self.retryPolicy = retryPolicy
    self.now = now
  }

  public func syncSession(
    sessionID: UUID,
    manifestJSON: Data,
    manifestArtifactID: UUID,
    artifacts: [ArtifactPayload],
    policy: PermissionPolicy,
    sharingApproved: Bool
  ) async -> [UploadJob] {
    var payloads = artifacts
    payloads.append(
      ArtifactPayload(
        artifactID: manifestArtifactID,
        name: "manifest.json",
        mimeType: "application/json",
        data: manifestJSON
      )
    )

    guard ShareGate.canUpload(policy: policy, sharingApproved: sharingApproved) else {
      return payloads.map {
        UploadJob(id: UUID(), artifactID: $0.artifactID, status: .blocked)
      }
    }

    let sessionFolderID: String
    do {
      let rootID = try await folders.findOrCreateFolder(
        name: Self.rootFolderName, parentID: nil,
        policy: policy, sharingApproved: sharingApproved)
      sessionFolderID = try await folders.findOrCreateFolder(
        name: sessionID.uuidString, parentID: rootID,
        policy: policy, sharingApproved: sharingApproved)
    } catch {
      return payloads.map {
        UploadJob(
          id: UUID(), artifactID: $0.artifactID, status: .failed, attempts: 0,
          nextRetryAt: now().addingTimeInterval(retryPolicy.delaySeconds(forAttempt: 1)))
      }
    }

    var jobs: [UploadJob] = []
    for payload in payloads {
      do {
        let remoteID = try await client.uploadFile(
          name: payload.name,
          parentID: sessionFolderID,
          mimeType: payload.mimeType,
          source: payload.source,
          artifactID: payload.artifactID,
          policy: policy,
          sharingApproved: sharingApproved
        )
        jobs.append(
          UploadJob(
            id: UUID(), artifactID: payload.artifactID, remoteID: remoteID,
            status: .succeeded, attempts: 1)
        )
      } catch {
        jobs.append(
          UploadJob(
            id: UUID(), artifactID: payload.artifactID, status: .failed, attempts: 1,
            nextRetryAt: now().addingTimeInterval(retryPolicy.delaySeconds(forAttempt: 1)))
        )
      }
    }
    return jobs
  }
}
