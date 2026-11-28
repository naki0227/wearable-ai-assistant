import Foundation
import LifeLogDomain
import XCTest

@testable import LifeLogInfrastructure

final class ProcessingJobStoreTests: XCTestCase {
  private var directory: URL!
  private var store: FileProcessingJobStore!

  override func setUp() {
    super.setUp()
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("jobstore-\(UUID().uuidString)")
    store = FileProcessingJobStore(directory: directory)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: directory)
    super.tearDown()
  }

  private func makeJob(status: JobStatus = .retryScheduled) -> ProcessingJob {
    ProcessingJob(
      id: UUID(), segmentID: UUID(), stage: .transcription, status: status,
      attempts: 1, nextRetryAt: Date(timeIntervalSince1970: 1_000), errorCode: nil)
  }

  func testSaveAndLoadJobsRoundTrip() throws {
    let job = makeJob()
    try store.saveJob(job)
    XCTAssertEqual(try store.loadJobs(), [job])
  }

  func testSaveJobUpsertsByID() throws {
    let job = makeJob()
    try store.saveJob(job)
    var updated = job
    updated.status = .succeeded
    updated.nextRetryAt = nil
    try store.saveJob(updated)
    let jobs = try store.loadJobs()
    XCTAssertEqual(jobs.count, 1)
    XCTAssertEqual(jobs.first?.status, .succeeded)
  }

  func testLoadJobsWhenNoFileReturnsEmpty() throws {
    XCTAssertEqual(try store.loadJobs(), [])
  }

  func testTranscriptRoundTripAndMissing() throws {
    let segmentID = UUID()
    XCTAssertNil(try store.loadTranscript(segmentID: segmentID))
    let transcript = Transcript(
      segmentID: segmentID,
      segments: [TranscriptSegment(startOffsetMs: 0, endOffsetMs: 500, text: "テスト")])
    try store.saveTranscript(transcript)
    XCTAssertEqual(try store.loadTranscript(segmentID: segmentID), transcript)
  }
}
