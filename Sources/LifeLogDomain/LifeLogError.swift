/// ドメインの型付きエラー。曖昧な失敗を文字列で流さないための共通定義。
public enum LifeLogError: Error, Equatable, Sendable {
  /// 許可されない状態遷移（二重開始・二重停止など）
  case invalidTransition(from: SessionState, to: SessionState)
  /// 権限ポリシーで許可されていない記録モード
  case permissionDenied(RecordingMode)
  /// 区間長などの入力が不正
  case invalidSegmentDuration
  /// 外部送信が未承認（ポリシーまたは共有承認の不足）
  case uploadNotApproved
  /// 再試行上限に到達
  case retryLimitExceeded
  /// 組み立て時の不整合（例: Coordinator と Writer のセッション ID 不一致）
  case sessionIDMismatch
}
