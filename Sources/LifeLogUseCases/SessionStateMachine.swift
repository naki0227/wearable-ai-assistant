import Foundation
import LifeLogDomain

/// セッション状態遷移の検証。許可されない遷移は型付きエラーで拒否する。
/// 中断したセッションの再開は利用者の明示操作としてのみ許可する（勝手に再開しない）。
public enum SessionStateMachine {
  public static func canTransition(from: SessionState, to: SessionState) -> Bool {
    switch (from, to) {
    case (.idle, .starting),
      (.starting, .recording),
      (.starting, .failed),
      (.starting, .interrupted),
      (.recording, .stopping),
      (.recording, .interrupted),
      (.recording, .failed),
      (.stopping, .finalized),
      (.stopping, .failed),
      (.stopping, .interrupted),
      (.interrupted, .starting):
      return true
    default:
      return false
    }
  }

  /// 遷移を適用したセッションのコピーを返す。終了状態への遷移では endedAtUTC を埋め、
  /// 中断からの再開（starting）では消す。endedAtUTC は「記録中は nil」と決めているため。
  public static func transition(
    _ session: RecordingSession,
    to next: SessionState,
    at timestamp: Date
  ) throws -> RecordingSession {
    guard canTransition(from: session.state, to: next) else {
      throw LifeLogError.invalidTransition(from: session.state, to: next)
    }
    var copy = session
    copy.state = next
    if next == .finalized || next == .interrupted || next == .failed {
      copy.endedAtUTC = timestamp
    } else if next == .starting {
      copy.endedAtUTC = nil
    }
    return copy
  }

  /// 記録開始前の権限チェック。ポリシーが許可しないモードは開始できない。
  public static func validateStart(
    mode: RecordingMode,
    policy: PermissionPolicy
  ) throws {
    guard policy.allows(mode: mode) else {
      throw LifeLogError.permissionDenied(mode)
    }
  }
}
