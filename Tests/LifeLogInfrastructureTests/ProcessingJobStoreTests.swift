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

  func testFractionalSecondsSurviveRoundTrip() throws {
    var job = makeJob()
    job.nextRetryAt = Date(timeIntervalSince1970: 1_000.5)
    try store.saveJob(job)
    let loaded = try store.loadJobs().first
    XCTAssertEqual(loaded?.nextRetryAt?.timeIntervalSince1970 ?? 0, 1_000.5, accuracy: 0.001)
  }

  func testCorruptJobsFileIsSetAsideAndStoreRecovers() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: directory.appendingPathComponent("jobs.json"))
    XCTAssertEqual(try store.loadJobs(), [])
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: directory.appendingPathComponent("jobs-corrupt.json").path))
    // 退避後は通常どおり保存できる。
    let job = makeJob()
    try store.saveJob(job)
    XCTAssertEqual(try store.loadJobs(), [job])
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
