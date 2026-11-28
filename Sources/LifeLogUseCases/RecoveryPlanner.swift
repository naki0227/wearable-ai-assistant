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
    retryPolicy: RetryPolicy = RetryPolicy(),
    now: Date
  ) -> RecoveryOutcome {
    var actions: [String] = []

    let recoveredSessions = sessions.map { session -> RecordingSession in
      switch session.state {
      case .recording:
        // 正規の遷移が使えるものは状態機械を通し、終了時刻の不変条件を保つ。
        if let transitioned = try? SessionStateMachine.transition(
          session, to: .interrupted, at: now)
        {
          actions.append("session \(session.id) marked interrupted")
          return transitioned
        }
        return session
      case .starting, .stopping:
        // 状態機械では .interrupted への遷移が定義されていない状態。
        // 復旧専用の直接修正として、終了時刻も併せて埋める。
        var copy = session
        copy.state = .interrupted
        copy.endedAtUTC = now
        actions.append("session \(session.id) marked interrupted")
        return copy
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

    // 実行中に終了したジョブは、その実行を 1 回の試行として attempts に数える。
    // 数えないと、アプリを落とすジョブが起動のたびに同じ回数で再スケジュールされ、上限に届かない。
    let recoveredJobs = jobs.map { job -> ProcessingJob in
      if job.status == .running {
        var copy = job
        copy.attempts += 1
        if retryPolicy.canRetry(completedAttempts: copy.attempts) {
          copy.status = .retryScheduled
          copy.nextRetryAt = now.addingTimeInterval(
            retryPolicy.delaySeconds(forAttempt: copy.attempts))
          actions.append("job \(job.id) rescheduled")
        } else {
          copy.status = .failed
          copy.errorCode = "retryLimitExceeded"
          copy.nextRetryAt = nil
          actions.append("job \(job.id) failed: retry limit exceeded")
        }
        return copy
      }
      return job
    }

    let recoveredUploadJobs = uploadJobs.map { job -> UploadJob in
      guard job.status == .running else { return job }
      var copy = job
      copy.attempts += 1
      if retryPolicy.canRetry(completedAttempts: copy.attempts) {
        copy.status = .retryScheduled
        copy.nextRetryAt = now.addingTimeInterval(
          retryPolicy.delaySeconds(forAttempt: copy.attempts))
        actions.append("upload \(job.id) rescheduled")
      } else {
        copy.status = .failed
        copy.nextRetryAt = nil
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
}
