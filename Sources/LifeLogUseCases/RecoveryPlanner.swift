import LifeLogDomain

/// 起動時復旧の結果。何をどう直したかを actions に残し、無言で状態を変えない。
public struct RecoveryOutcome: Equatable, Sendable {
  public var sessions: [RecordingSession]
  public var segments: [Segment]
  public var jobs: [ProcessingJob]
  public var actions: [String]

  public init(
    sessions: [RecordingSession],
    segments: [Segment],
    jobs: [ProcessingJob],
    actions: [String]
  ) {
    self.sessions = sessions
    self.segments = segments
    self.jobs = jobs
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
    retryPolicy: RetryPolicy = RetryPolicy()
  ) -> RecoveryOutcome {
    var actions: [String] = []

    let recoveredSessions = sessions.map { session -> RecordingSession in
      switch session.state {
      case .starting, .recording, .stopping:
        var copy = session
        copy.state = .interrupted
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

    let recoveredJobs = jobs.map { job -> ProcessingJob in
      if job.status == .running {
        var copy = job
        if retryPolicy.canRetry(completedAttempts: job.attempts) {
          copy.status = .retryScheduled
          actions.append("job \(job.id) rescheduled")
        } else {
          copy.status = .failed
          copy.errorCode = "retryLimitExceeded"
          actions.append("job \(job.id) failed: retry limit exceeded")
        }
        return copy
      }
      return job
    }

    return RecoveryOutcome(
      sessions: recoveredSessions,
      segments: recoveredSegments,
      jobs: recoveredJobs,
      actions: actions
    )
  }
}
