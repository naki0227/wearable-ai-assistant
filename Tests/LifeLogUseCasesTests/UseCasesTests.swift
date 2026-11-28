import XCTest

@testable import LifeLogDomain
@testable import LifeLogUseCases

final class UseCasesTests: XCTestCase {
  private func makeSession(state: SessionState) -> RecordingSession {
    RecordingSession(
      id: UUID(),
      startedAtUTC: Date(timeIntervalSince1970: 1_764_000_000),
      mode: .audioOnly,
      captureSource: .mock,
      state: state,
      policyVersion: 1
    )
  }

  func testValidLifecycleTransitions() throws {
    let now = Date(timeIntervalSince1970: 1_764_000_100)
    var session = makeSession(state: .idle)
    session = try SessionStateMachine.transition(session, to: .starting, at: now)
    session = try SessionStateMachine.transition(session, to: .recording, at: now)
    session = try SessionStateMachine.transition(session, to: .stopping, at: now)
    session = try SessionStateMachine.transition(session, to: .finalized, at: now)
    XCTAssertEqual(session.state, .finalized)
    XCTAssertEqual(session.endedAtUTC, now)
  }

  func testDoubleStartIsRejected() {
    let session = makeSession(state: .recording)
    XCTAssertThrowsError(
      try SessionStateMachine.transition(
        session,
        to: .starting,
        at: Date(timeIntervalSince1970: 0)
      )
    ) { error in
      XCTAssertEqual(
        error as? LifeLogError,
        .invalidTransition(from: .recording, to: .starting)
      )
    }
  }

  func testStopFromIdleIsRejected() {
    let session = makeSession(state: .idle)
    XCTAssertFalse(SessionStateMachine.canTransition(from: .idle, to: .stopping))
  }

  func testStartValidationRespectsPolicy() {
    XCTAssertThrowsError(
      try SessionStateMachine.validateStart(
        mode: .continuousVideo,
        policy: PermissionPolicy(recordingAllowed: true)
      )
    ) { error in
      XCTAssertEqual(error as? LifeLogError, .permissionDenied(.continuousVideo))
    }
    XCTAssertNoThrow(
      try SessionStateMachine.validateStart(
        mode: .audioOnly,
        policy: PermissionPolicy(recordingAllowed: true)
      )
    )
  }

  func testSegmentPlannerBoundaries() throws {
    XCTAssertEqual(try SegmentPlanner.plan(totalDurationMs: 0), [])
    XCTAssertEqual(
      try SegmentPlanner.plan(totalDurationMs: 299_999),
      [SegmentPlan(sequence: 1, startOffsetMs: 0, durationMs: 299_999)]
    )
    XCTAssertEqual(
      try SegmentPlanner.plan(totalDurationMs: 300_000),
      [SegmentPlan(sequence: 1, startOffsetMs: 0, durationMs: 300_000)]
    )
    XCTAssertEqual(
      try SegmentPlanner.plan(totalDurationMs: 300_001),
      [
        SegmentPlan(sequence: 1, startOffsetMs: 0, durationMs: 300_000),
        SegmentPlan(sequence: 2, startOffsetMs: 300_000, durationMs: 1),
      ]
    )
    let plans = try SegmentPlanner.plan(totalDurationMs: 900_000)
    XCTAssertEqual(plans.count, 3)
    XCTAssertEqual(plans.map(\.sequence), [1, 2, 3])
  }

  func testSegmentPlannerRejectsInvalidInput() {
    XCTAssertThrowsError(try SegmentPlanner.plan(totalDurationMs: -1))
    XCTAssertThrowsError(
      try SegmentPlanner.plan(totalDurationMs: 100, segmentDurationMs: 0)
    )
  }

  func testRetryPolicyBackoffAndCap() {
    let policy = RetryPolicy(maxAttempts: 5, baseDelaySeconds: 2, maxDelaySeconds: 300)
    XCTAssertEqual(policy.delaySeconds(forAttempt: 1), 2)
    XCTAssertEqual(policy.delaySeconds(forAttempt: 2), 4)
    XCTAssertEqual(policy.delaySeconds(forAttempt: 3), 8)
    XCTAssertEqual(policy.delaySeconds(forAttempt: 20), 300)
    XCTAssertTrue(policy.canRetry(completedAttempts: 4))
    XCTAssertFalse(policy.canRetry(completedAttempts: 5))
  }

  func testRetryableStatusCodes() {
    XCTAssertTrue(RetryPolicy.isRetryable(httpStatusCode: 429))
    XCTAssertTrue(RetryPolicy.isRetryable(httpStatusCode: 503))
    XCTAssertFalse(RetryPolicy.isRetryable(httpStatusCode: 401))
    XCTAssertFalse(RetryPolicy.isRetryable(httpStatusCode: 403))
    XCTAssertFalse(RetryPolicy.isRetryable(httpStatusCode: 400))
  }

  func testShareGateRequiresBothApprovals() {
    let sendAllowed = PermissionPolicy(
      captureAllowed: true,
      recordingAllowed: true,
      externalSendAllowed: true
    )
    XCTAssertTrue(ShareGate.canUpload(policy: sendAllowed, sharingApproved: true))
    XCTAssertFalse(ShareGate.canUpload(policy: sendAllowed, sharingApproved: false))
    XCTAssertFalse(ShareGate.canUpload(policy: .default, sharingApproved: true))
    XCTAssertThrowsError(
      try ShareGate.validateUpload(policy: .default, sharingApproved: true)
    ) { error in
      XCTAssertEqual(error as? LifeLogError, .uploadNotApproved)
    }
  }

  func testRecoveryMarksInFlightWork() {
    let session = makeSession(state: .recording)
    let segment = Segment(
      id: UUID(),
      sessionID: session.id,
      sequence: 1,
      startOffsetMs: 0,
      durationMs: 0,
      status: .recording
    )
    let job = ProcessingJob(
      id: UUID(),
      segmentID: segment.id,
      stage: .transcription,
      status: .running,
      attempts: 1
    )
    let outcome = RecoveryPlanner.recover(
      sessions: [session],
      segments: [segment],
      jobs: [job]
    )
    XCTAssertEqual(outcome.sessions.first?.state, .interrupted)
    XCTAssertEqual(outcome.segments.first?.status, .interrupted)
    XCTAssertEqual(outcome.segments.first?.gapReason, "appTerminated")
    XCTAssertEqual(outcome.jobs.first?.status, .retryScheduled)
    XCTAssertEqual(outcome.actions.count, 3)
  }

  func testRecoveryFailsJobBeyondRetryLimit() {
    let job = ProcessingJob(
      id: UUID(),
      segmentID: UUID(),
      stage: .summary,
      status: .running,
      attempts: 5
    )
    let outcome = RecoveryPlanner.recover(sessions: [], segments: [], jobs: [job])
    XCTAssertEqual(outcome.jobs.first?.status, .failed)
    XCTAssertEqual(outcome.jobs.first?.errorCode, "retryLimitExceeded")
  }

  func testRecoveryEndsSessionsAtLastRecordedSegment() {
    for state in [SessionState.starting, .recording, .stopping] {
      let session = makeSession(state: state)
      let segments = [
        Segment(
          id: UUID(),
          sessionID: session.id,
          sequence: 1,
          startOffsetMs: 0,
          durationMs: 300_000,
          status: .finalized
        ),
        Segment(
          id: UUID(),
          sessionID: session.id,
          sequence: 2,
          startOffsetMs: 300_000,
          durationMs: 42_000,
          status: .recording
        ),
        // 別セッションの区間は終了時刻に影響しない
        Segment(
          id: UUID(),
          sessionID: UUID(),
          sequence: 1,
          startOffsetMs: 0,
          durationMs: 9_000_000,
          status: .finalized
        ),
      ]
      let outcome = RecoveryPlanner.recover(sessions: [session], segments: segments, jobs: [])
      let recovered = outcome.sessions.first
      XCTAssertEqual(recovered?.state, .interrupted, "from \(state)")
      XCTAssertEqual(
        recovered?.endedAtUTC,
        session.startedAtUTC.addingTimeInterval(342),
        "from \(state)"
      )
    }
  }

  func testRecoveryWithoutSegmentsEndsAtStart() {
    let session = makeSession(state: .starting)
    let outcome = RecoveryPlanner.recover(sessions: [session], segments: [], jobs: [])
    XCTAssertEqual(outcome.sessions.first?.endedAtUTC, session.startedAtUTC)
  }

  func testRecoveryCountsInterruptedRunAsAttempt() {
    let first = ProcessingJob(
      id: UUID(),
      segmentID: UUID(),
      stage: .transcription,
      status: .running,
      attempts: 0
    )
    // 上限 5 回のうち 4 回終わっていて、5 回目の実行中にアプリが落ちた
    let last = ProcessingJob(
      id: UUID(),
      segmentID: UUID(),
      stage: .vision,
      status: .running,
      attempts: 4
    )
    let outcome = RecoveryPlanner.recover(sessions: [], segments: [], jobs: [first, last])
    XCTAssertEqual(outcome.jobs[0].attempts, 1)
    XCTAssertEqual(outcome.jobs[0].status, .retryScheduled)
    XCTAssertEqual(outcome.jobs[1].attempts, 5)
    XCTAssertEqual(outcome.jobs[1].status, .failed)
  }

  func testRecoveryReschedulesRunningUploads() {
    let running = UploadJob(id: UUID(), artifactID: UUID(), status: .running, attempts: 1)
    let exhausted = UploadJob(id: UUID(), artifactID: UUID(), status: .running, attempts: 4)
    let done = UploadJob(id: UUID(), artifactID: UUID(), remoteID: "f", status: .succeeded)
    let outcome = RecoveryPlanner.recover(
      sessions: [],
      segments: [],
      jobs: [],
      uploadJobs: [running, exhausted, done]
    )
    XCTAssertEqual(outcome.uploadJobs.map(\.status), [.retryScheduled, .failed, .succeeded])
    XCTAssertEqual(outcome.uploadJobs[0].attempts, 2)
    XCTAssertEqual(outcome.uploadJobs[2], done)
    XCTAssertEqual(outcome.actions.count, 2)
  }

  func testResumeFromInterruptedClearsEndedAt() throws {
    let start = Date(timeIntervalSince1970: 1_764_000_000)
    var session = makeSession(state: .recording)
    session = try SessionStateMachine.transition(
      session,
      to: .interrupted,
      at: start.addingTimeInterval(60)
    )
    XCTAssertNotNil(session.endedAtUTC)
    session = try SessionStateMachine.transition(
      session,
      to: .starting,
      at: start.addingTimeInterval(120)
    )
    XCTAssertEqual(session.state, .starting)
    XCTAssertNil(session.endedAtUTC)
  }
}
