import Foundation

/// セッション単位の manifest（計画書 第7節）。
/// Drive 上の `LifeLog/<JST日付>/session-<UUID>/manifest.json` として保存し、
/// 日次整理の入力にも使う。ファイル名・内容に人物名や会話内容を含めない。
public struct SessionManifest: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let sessionID: UUID
  public let captureSource: CaptureSource
  public let mode: RecordingMode
  public let startedAtUTC: Date
  public let endedAtUTC: Date?
  /// 例: "Asia/Tokyo"。UTC と JST 日付を分けるために保持する。
  public let timeZoneIdentifier: String
  public let segments: [ManifestSegment]
  /// 外部共有（日次整理への入力）を本人が承認したか
  public var sharingApproved: Bool

  public init(
    schemaVersion: Int = 1,
    sessionID: UUID,
    captureSource: CaptureSource,
    mode: RecordingMode,
    startedAtUTC: Date,
    endedAtUTC: Date?,
    timeZoneIdentifier: String,
    segments: [ManifestSegment],
    sharingApproved: Bool = false
  ) {
    self.schemaVersion = schemaVersion
    self.sessionID = sessionID
    self.captureSource = captureSource
    self.mode = mode
    self.startedAtUTC = startedAtUTC
    self.endedAtUTC = endedAtUTC
    self.timeZoneIdentifier = timeZoneIdentifier
    self.segments = segments
    self.sharingApproved = sharingApproved
  }
}

/// manifest 内の区間エントリ。
public struct ManifestSegment: Codable, Equatable, Sendable {
  public let sequence: Int
  public let startOffsetMs: Int64
  public let durationMs: Int64
  /// 欠落がある場合のみ理由を記録する。欠落なしは nil
  public let gapReason: String?
  public let artifacts: [ManifestArtifact]

  public init(
    sequence: Int,
    startOffsetMs: Int64,
    durationMs: Int64,
    gapReason: String? = nil,
    artifacts: [ManifestArtifact]
  ) {
    self.sequence = sequence
    self.startOffsetMs = startOffsetMs
    self.durationMs = durationMs
    self.gapReason = gapReason
    self.artifacts = artifacts
  }
}

/// manifest 内の成果物エントリ。
public struct ManifestArtifact: Codable, Equatable, Sendable {
  public let kind: ArtifactKind
  public let relativePath: String
  public let sha256: String
  public let sizeBytes: Int64
  public let mimeType: String

  public init(
    kind: ArtifactKind,
    relativePath: String,
    sha256: String,
    sizeBytes: Int64,
    mimeType: String
  ) {
    self.kind = kind
    self.relativePath = relativePath
    self.sha256 = sha256
    self.sizeBytes = sizeBytes
    self.mimeType = mimeType
  }
}
