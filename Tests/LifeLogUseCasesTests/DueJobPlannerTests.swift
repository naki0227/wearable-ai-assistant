import LifeLogDomain
import XCTest

@testable import LifeLogUseCases

final class DueJobPlannerTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func job(
    _ stage: ProcessingStage, _ status: JobStatus, nextRetryAt: Date? = nil
  ) -> ProcessingJob {
    ProcessingJob(
      id: UUID(), segmentID: UUID(), stage: stage, status: status, nextRetryAt: nextRetryAt)
  }

  func testSelectsOnlyRetryScheduledJobsThatAreDue() {
    let due = job(.transcription, .retryScheduled, nextRetryAt: now.addingTimeInterval(-1))
    let exactlyNow = job(.vision, .retryScheduled, nextRetryAt: now)
    let later = job(.transcription, .retryScheduled, nextRetryAt: now.addingTimeInterval(60))
    let cancelled = job(.summary, .retryScheduled, nextRetryAt: nil)
    let running = job(.transcription, .running)
    let failed = job(.transcription, .failed)
    let picked = DueJobPlanner.dueJobs(
      [later, running, due, failed, exactlyNow, cancelled], now: now)
    XCTAssertEqual(picked.map(\.id), [cancelled.id, due.id, exactlyNow.id])
  }

  func testSameDueTimeIsOrderedByStage() {
    let at = now.addingTimeInterval(-5)
    let vision = job(.vision, .retryScheduled, nextRetryAt: at)
    let summary = job(.summary, .retryScheduled, nextRetryAt: at)
    let transcription = job(.transcription, .retryScheduled, nextRetryAt: at)
    let picked = DueJobPlanner.dueJobs([vision, summary, transcription], now: now)
    XCTAssertEqual(picked.map(\.stage), [.transcription, .summary, .vision])
  }
}
