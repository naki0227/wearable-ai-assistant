import Foundation
import LifeLogDomain

/// 再開してよい処理ジョブを選ぶ純粋関数。
///
/// 対象は retryScheduled のジョブのうち、nextRetryAt が now 以前のもの。
/// nextRetryAt が無いもの（キャンセルで止めたジョブなど）はすぐ再開してよい。
/// 同じ区間の中では 文字起こし → 要約 → 画像観測 の順に並べる（要約は文字起こしに依存する）。
public enum DueJobPlanner {
  public static func dueJobs(_ jobs: [ProcessingJob], now: Date) -> [ProcessingJob] {
    jobs
      .filter { job in
        guard job.status == .retryScheduled else { return false }
        guard let nextRetryAt = job.nextRetryAt else { return true }
        return nextRetryAt <= now
      }
      .sorted { lhs, rhs in
        let lhsAt = lhs.nextRetryAt ?? .distantPast
        let rhsAt = rhs.nextRetryAt ?? .distantPast
        if lhsAt != rhsAt { return lhsAt < rhsAt }
        return stageOrder(lhs.stage) < stageOrder(rhs.stage)
      }
  }

  private static func stageOrder(_ stage: ProcessingStage) -> Int {
    switch stage {
    case .transcription: return 0
    case .summary: return 1
    case .vision: return 2
    }
  }
}
