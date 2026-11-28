import Foundation
import LifeLogDomain

/// 起動時復旧の結果。何をどう直したかを actions に残し、無言で状態を変えない。
public struct RecoveryOutcome: Equatable, Sendable {
  public var sessions: [RecordingSession]
  public var segments: [Segment]
  public var jobs: [ProcessingJob]
  public var uploadJobs: [UploadJob]
  public var actions: [String]

  public init(
    sessions: [RecordingSession],
    segments: [Segment],
    jobs: [ProcessingJob],
    uploadJobs: [UploadJob] = [],
    actions: [String]
  ) {
    self.sessions = sessions
    self.segments = segments
    self.jobs = jobs
    self.uploadJobs = uploadJobs
    self.actions = actions
  }
}

/// アプリ終了・OS 終了で中途半端になった状態の復旧計画。
/// 記録を勝手に再開せず、未確定区間は interrupted として確定する（計画書 第6節・第7節）。
public enum RecoveryPlanner {
  public static func recover(
    sessions: [RecordingSession],
    segments: [Segment],
    jobs: [ProcessingJob],
    uploadJobs: [UploadJob] = [],
    retryPolicy: RetryPolicy = RetryPolicy()
  ) -> RecoveryOutcome {
    var actions: [String] = []

    let recoveredSessions = sessions.map { session -> RecordingSession in
      switch session.state {
      case .starting, .recording, .stopping:
        // 遷移の規則は SessionStateMachine だけに置く。復旧だけ別の規則で書き換えない。
        let endedAt = lastRecordedInstant(of: session, segments: segments)
        do {
          let copy = try SessionStateMachine.transition(session, to: .interrupted, at: endedAt)
          actions.append("session \(session.id) marked interrupted")
          return copy
        } catch {
          actions.append("session \(session.id) left as \(session.state.rawValue): \(error)")
          return session
        }
      default:
        return session
      }
    }

    let recoveredSegments = segments.map { segment -> Segment in
      if segment.status == .recording {
        var copy = segment
        copy.status = .interrupted
        if copy.gapReason == nil {
          copy.gapReason = "appTerminated"
        }
        actions.append("segment \(segment.id) marked interrupted")
        return copy
      }
      return segment
    }

    // 実行中に終了したジョブは、その実行を 1 回の試行として数える。
    // 数えないと、アプリを落とすジョブが起動のたびに同じ回数で再スケジュールされ、上限に届かない。
    let recoveredJobs = jobs.map { job -> ProcessingJob in
      guard job.status == .running else { return job }
      var copy = job
      copy.attempts += 1
      if retryPolicy.canRetry(completedAttempts: copy.attempts) {
        copy.status = .retryScheduled
        actions.append("job \(job.id) rescheduled")
      } else {
        copy.status = .failed
        copy.errorCode = "retryLimitExceeded"
        actions.append("job \(job.id) failed: retry limit exceeded")
      }
      return copy
    }

    let recoveredUploadJobs = uploadJobs.map { job -> UploadJob in
      guard job.status == .running else { return job }
      var copy = job
      copy.attempts += 1
      if retryPolicy.canRetry(completedAttempts: copy.attempts) {
        copy.status = .retryScheduled
        actions.append("upload \(job.id) rescheduled")
      } else {
        copy.status = .failed
        actions.append("upload \(job.id) failed: retry limit exceeded")
      }
      return copy
    }

    return RecoveryOutcome(
      sessions: recoveredSessions,
      segments: recoveredSegments,
      jobs: recoveredJobs,
      uploadJobs: recoveredUploadJobs,
      actions: actions
    )
  }

  /// 中断したセッションの終了時刻。復旧した時刻（数日後のこともある）ではなく、
  /// 最後に記録された区間の終わりを使う。区間が無ければ開始時刻。
  /// 区間オフセットは単調時計ベースなので、壁時計がずれていれば多少の誤差は残る。
  static func lastRecordedInstant(of session: RecordingSession, segments: [Segment]) -> Date {
    let lastEndMs =
      segments
      .filter { $0.sessionID == session.id }
      .map { $0.startOffsetMs + $0.durationMs }
      .max() ?? 0
    return session.startedAtUTC.addingTimeInterval(Double(lastEndMs) / 1000)
  }
}
