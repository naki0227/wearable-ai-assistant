import Foundation
import LifeLogDomain
import LifeLogUseCases

/// Drive のフォルダ解決（検索 → なければ作成）。
/// フォルダ作成も外部への書き込みなので、呼び出し側で ShareGate を通してから使う。
public struct DriveFolderResolver: Sendable {
  private let transport: any HTTPTransport

  public init(transport: any HTTPTransport) {
    self.transport = transport
  }

  public func findOrCreateFolder(name: String, parentID: String?) async throws -> String {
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
    }
    var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
    components.queryItems = [
      URLQueryItem(name: "q", value: query),
      URLQueryItem(name: "fields", value: "files(id)"),
    ]
    let response = try await transport.send(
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

  public func createFolder(name: String, parentID: String?) async throws -> String {
    var metadata: [String: Any] = [
      "name": name,
      "mimeType": "application/vnd.google-apps.folder",
    ]
    if let parentID {
      metadata["parents"] = [parentID]
    }
    let body = try JSONSerialization.data(withJSONObject: metadata)
    let response = try await transport.send(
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
public struct DriveSyncCoordinator: Sendable {
  public struct ArtifactPayload: Sendable {
    public let artifactID: UUID
    public let name: String
    public let mimeType: String
    public let data: Data

    public init(artifactID: UUID, name: String, mimeType: String, data: Data) {
      self.artifactID = artifactID
      self.name = name
      self.mimeType = mimeType
      self.data = data
    }
  }

  public static let rootFolderName = "WearableLifeLog"

  private let client: DriveUploadClient
  private let folders: DriveFolderResolver

  public init(client: DriveUploadClient, folders: DriveFolderResolver) {
    self.client = client
    self.folders = folders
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
        name: Self.rootFolderName, parentID: nil)
      sessionFolderID = try await folders.findOrCreateFolder(
        name: sessionID.uuidString, parentID: rootID)
    } catch {
      return payloads.map {
        UploadJob(id: UUID(), artifactID: $0.artifactID, status: .failed, attempts: 0)
      }
    }

    var jobs: [UploadJob] = []
    for payload in payloads {
      do {
        let remoteID = try await client.uploadFile(
          name: payload.name,
          parentID: sessionFolderID,
          mimeType: payload.mimeType,
          data: payload.data,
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
            id: UUID(), artifactID: payload.artifactID, status: .failed, attempts: 1)
        )
      }
    }
    return jobs
  }
}
