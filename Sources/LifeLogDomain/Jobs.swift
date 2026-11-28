import Foundation

/// AI 処理の段階。
public enum ProcessingStage: String, Codable, CaseIterable, Sendable {
  case transcription
  case vision
  case summary
}

/// 処理ジョブ。一意性は 処理種別 + 入力ハッシュ + 処理版で担保する（PR 02 で実装）。
public struct ProcessingJob: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let segmentID: UUID
  public let stage: ProcessingStage
  public var status: JobStatus
  public var attempts: Int
  public var nextRetryAt: Date?
  public var errorCode: String?

  public init(
    id: UUID,
    segmentID: UUID,
    stage: ProcessingStage,
    status: JobStatus,
    attempts: Int = 0,
    nextRetryAt: Date? = nil,
    errorCode: String? = nil
  ) {
    self.id = id
    self.segmentID = segmentID
    self.stage = stage
    self.status = status
    self.attempts = attempts
    self.nextRetryAt = nextRetryAt
    self.errorCode = errorCode
  }
}

/// Drive アップロードジョブ。リモート確認まではローカルを自動削除しない。
public struct UploadJob: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let artifactID: UUID
  /// Drive 側ファイル ID。未作成は nil
  public var remoteID: String?
  public var status: JobStatus
  public var attempts: Int
  public var nextRetryAt: Date?

  public init(
    id: UUID,
    artifactID: UUID,
    remoteID: String? = nil,
    status: JobStatus,
    attempts: Int = 0,
    nextRetryAt: Date? = nil
  ) {
    self.id = id
    self.artifactID = artifactID
    self.remoteID = remoteID
    self.status = status
    self.attempts = attempts
    self.nextRetryAt = nextRetryAt
  }
}
