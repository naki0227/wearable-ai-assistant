/// 記録セッションの状態。計画書 第7節の遷移
/// `idle -> starting -> recording -> stopping -> finalized` と
/// 中断 / 失敗の `interrupted` / `failed` に対応する。
public enum SessionState: String, Codable, CaseIterable, Sendable {
  case idle
  case starting
  case recording
  case stopping
  case finalized
  case interrupted
  case failed
}

/// 処理・アップロードジョブの状態。記録状態とは別々に管理する。
public enum JobStatus: String, Codable, CaseIterable, Sendable {
  case pending
  case running
  case succeeded
  case failed
  case retryScheduled
  case blocked
}

/// 区間（セグメント）の状態。
public enum SegmentStatus: String, Codable, CaseIterable, Sendable {
  case recording
  case finalized
  case interrupted
  case failed
}
