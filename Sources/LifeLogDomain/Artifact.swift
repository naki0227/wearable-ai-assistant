import Foundation

/// セグメントに属する成果物（メディア・派生物）の種別。
public enum ArtifactKind: String, Codable, CaseIterable, Sendable {
  case video
  case audio
  case photo
  case frame
  case transcript
  case observations
  case summary
  case manifest
  case other
}

/// 成果物のメタデータ。本体はファイルシステムに置き、ここには参照と検証情報だけを持つ。
public struct Artifact: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let segmentID: UUID
  public let kind: ArtifactKind
  /// セッションルートからの相対パス。人物名や会話内容をファイル名に含めない。
  public let relativePath: String
  public let sha256: String
  public let sizeBytes: Int64
  public let mimeType: String

  public init(
    id: UUID,
    segmentID: UUID,
    kind: ArtifactKind,
    relativePath: String,
    sha256: String,
    sizeBytes: Int64,
    mimeType: String
  ) {
    self.id = id
    self.segmentID = segmentID
    self.kind = kind
    self.relativePath = relativePath
    self.sha256 = sha256
    self.sizeBytes = sizeBytes
    self.mimeType = mimeType
  }
}
