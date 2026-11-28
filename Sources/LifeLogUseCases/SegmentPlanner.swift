import LifeLogDomain

/// 区間計画（開始オフセットと長さ）。単調時計ベースのオフセットだけを使うため、
/// 壁時計の変更では計画が壊れない。
public struct SegmentPlan: Equatable, Sendable {
  public let sequence: Int
  public let startOffsetMs: Int64
  public let durationMs: Int64

  public init(sequence: Int, startOffsetMs: Int64, durationMs: Int64) {
    self.sequence = sequence
    self.startOffsetMs = startOffsetMs
    self.durationMs = durationMs
  }
}

/// 記録総時間を区間に分割する純粋関数。
public enum SegmentPlanner {
  /// 既定の区間長: 300 秒（計画書 第2節・第6節）
  public static let defaultSegmentDurationMs: Int64 = 300_000

  /// - totalDurationMs が 0 の場合は空配列（空の区間を作らない）。
  /// - ちょうど境界で終わる場合は末尾に空区間を作らない。
  public static func plan(
    totalDurationMs: Int64,
    segmentDurationMs: Int64 = defaultSegmentDurationMs
  ) throws -> [SegmentPlan] {
    guard segmentDurationMs > 0, totalDurationMs >= 0 else {
      throw LifeLogError.invalidSegmentDuration
    }
    var plans: [SegmentPlan] = []
    var offset: Int64 = 0
    var sequence = 1
    while offset < totalDurationMs {
      let duration = min(segmentDurationMs, totalDurationMs - offset)
      plans.append(
        SegmentPlan(sequence: sequence, startOffsetMs: offset, durationMs: duration)
      )
      offset += duration
      sequence += 1
    }
    return plans
  }
}
