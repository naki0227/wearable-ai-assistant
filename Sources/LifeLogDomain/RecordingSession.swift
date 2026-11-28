import Foundation

/// 記録セッション。計画書 第7節の DB 主要モデルに対応する。
public struct RecordingSession: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  /// 開始時刻（UTC 基準の絶対時刻）
  public let startedAtUTC: Date
  /// 終了時刻。記録中は nil
  public var endedAtUTC: Date?
  public var mode: RecordingMode
  public var captureSource: CaptureSource
  public var state: SessionState
  /// 記録開始時に適用したポリシーの版
  public var policyVersion: Int

  public init(
    id: UUID,
    startedAtUTC: Date,
    endedAtUTC: Date? = nil,
    mode: RecordingMode,
    captureSource: CaptureSource,
    state: SessionState,
    policyVersion: Int
  ) {
    self.id = id
    self.startedAtUTC = startedAtUTC
    self.endedAtUTC = endedAtUTC
    self.mode = mode
    self.captureSource = captureSource
    self.state = state
    self.policyVersion = policyVersion
  }
}

/// 300 秒ごとに確定する記録区間。一意性は sessionID + sequence で担保する。
/// 時刻は単調時計ベースのオフセット（ms）で持ち、壁時計の変更で壊れないようにする。
public struct Segment: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let sessionID: UUID
  public let sequence: Int
  public let startOffsetMs: Int64
  public var durationMs: Int64
  public var status: SegmentStatus
  /// 欠落がある場合の理由（例: 中断、切替欠落）。欠落なしは nil
  public var gapReason: String?

  public init(
    id: UUID,
    sessionID: UUID,
    sequence: Int,
    startOffsetMs: Int64,
    durationMs: Int64,
    status: SegmentStatus,
    gapReason: String? = nil
  ) {
    self.id = id
    self.sessionID = sessionID
    self.sequence = sequence
    self.startOffsetMs = startOffsetMs
    self.durationMs = durationMs
    self.status = status
    self.gapReason = gapReason
  }
}
