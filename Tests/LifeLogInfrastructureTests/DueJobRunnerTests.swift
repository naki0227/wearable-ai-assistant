import LifeLogDomain
import LifeLogUseCases
import XCTest

@testable import LifeLogInfrastructure

/// 指定回数だけ失敗し、その後は成功する文字起こし（テスト用）。
private final class FlakyTranscriber: Transcribing, @unchecked Sendable {
  private let lock = NSLock()
  private var remainingFailures: Int

  init(failures: Int) {
    remainingFailures = failures
  }

  func transcribe(segmentID: UUID, audioData: Data, baseOffsetMs: Int64) async throws
    -> Transcript
  {
    lock.lock()
    let shouldFail = remainingFailures > 0
    if shouldFail { remainingFailures -= 1 }
    lock.unlock()
    if shouldFail { throw FakeProcessingError.stub }
    return Transcript(
      segmentID: segmentID,
      segments: [TranscriptSegment(startOffsetMs: 0, endOffsetMs: 1_000, text: "設計の会議をした。")]
    )
  }
}

/// テスト中に記録した値をまとめて持つ（クロージャから安全に書き込むため）。
private final class Recorder: @unchecked Sendable {
  private let lock = NSLock()
  private var _sleeps: [Double] = []
  private var _updates: [ProcessingJob] = []

  var sleeps: [Double] {
    lock.lock()
    defer { lock.unlock() }
    return _sleeps
  }
  var updates: [ProcessingJob] {
    lock.lock()
    defer { lock.unlock() }
    return _updates
  }

  func sleep(_ seconds: Double) {
    lock.lock()
    _sleeps.append(seconds)
    lock.unlock()
  }

  func update(_ job: ProcessingJob) {
    lock.lock()
    _updates.append(job)
    lock.unlock()
  }
}

final class DueJobRunnerTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  private func pipeline(
    _ transcriber: any Transcribing, recorder: Recorder, now: Date
  ) -> ProcessingPipeline {
    ProcessingPipeline(
      transcriber: transcriber,
      retryPolicy: RetryPolicy(maxAttempts: 5, baseDelaySeconds: 2, maxDelaySeconds: 300),
      sleep: { recorder.sleep($0) },
      now: { now },
      onJobUpdate: { recorder.update($0) },
      maxInlineWaitSeconds: 10
    )
  }

  func testLongBackoffIsDeferredInsteadOfWaiting() async {
    let recorder = Recorder()
    let outcome = await pipeline(FlakyTranscriber(failures: 99), recorder: recorder, now: t0)
      .processSegment(segmentID: UUID(), audioData: Data([1]))
    // 2 秒と 4 秒（合計 6 秒）は待つ。次の 8 秒は上限 10 秒を超えるので待たずに抜ける。
    XCTAssertEqual(recorder.sleeps, [2, 4])
    XCTAssertEqual(outcome.jobs.count, 1)
    let job = outcome.jobs[0]
    XCTAssertEqual(job.status, .retryScheduled)
    XCTAssertEqual(job.attempts, 3)
    XCTAssertEqual(job.nextRetryAt, t0.addingTimeInterval(8))
    // 保存用の通知も、最後は retryScheduled（抜けた時点の状態）
    XCTAssertEqual(recorder.updates.last?.status, .retryScheduled)
    // 後回しのあいだは要約を blocked にしない
    XCTAssertFalse(outcome.jobs.contains { $0.stage == .summary })
  }

  func testRunnerResumesSameJobAndThenSummarizes() async {
    let transcriber = FlakyTranscriber(failures: 3)
    let segmentID = UUID()
    let first = await pipeline(transcriber, recorder: Recorder(), now: t0)
      .processSegment(segmentID: segmentID, audioData: Data([1]))
    let deferred = first.jobs[0]
    XCTAssertEqual(deferred.status, .retryScheduled)

    let later = t0.addingTimeInterval(60)
    let runner = DueJobRunner(
      pipeline: pipeline(transcriber, recorder: Recorder(), now: later),
      loadInput: { id in id == segmentID ? SegmentProcessingInput(audioData: Data([1])) : nil },
      now: { later }
    )
    let outcomes = await runner.runDueJobs([deferred])
    XCTAssertEqual(outcomes.count, 1)
    let jobs = outcomes[0].jobs
    XCTAssertEqual(jobs.map(\.stage), [.transcription, .summary])
    XCTAssertEqual(jobs[0].id, deferred.id)
    XCTAssertEqual(jobs[0].status, .succeeded)
    XCTAssertEqual(jobs[0].attempts, 4)
    XCTAssertEqual(jobs[1].status, .succeeded)
    XCTAssertTrue(outcomes[0].summary?.text.contains("設計") ?? false)
  }

  func testRunnerSkipsJobsThatAreNotDueYet() async {
    let notYet = ProcessingJob(
      id: UUID(), segmentID: UUID(), stage: .transcription, status: .retryScheduled,
      attempts: 3, nextRetryAt: t0.addingTimeInterval(60))
    let runner = DueJobRunner(
      pipeline: pipeline(FlakyTranscriber(failures: 0), recorder: Recorder(), now: t0),
      loadInput: { _ in SegmentProcessingInput(audioData: Data([1])) },
      now: { self.t0 }
    )
    let outcomes = await runner.runDueJobs([notYet])
    XCTAssertTrue(outcomes.isEmpty)
  }

  func testMissingInputFailsTheJob() async {
    let job = ProcessingJob(
      id: UUID(), segmentID: UUID(), stage: .transcription, status: .retryScheduled,
      attempts: 3, nextRetryAt: t0)
    let runner = DueJobRunner(
      pipeline: pipeline(FlakyTranscriber(failures: 0), recorder: Recorder(), now: t0),
      loadInput: { _ in nil },
      now: { self.t0 }
    )
    let outcomes = await runner.runDueJobs([job])
    XCTAssertEqual(outcomes.first?.jobs.first?.id, job.id)
    XCTAssertEqual(outcomes.first?.jobs.first?.status, .failed)
    XCTAssertEqual(outcomes.first?.jobs.first?.errorCode, "inputMissing")
  }

  func testResumedAttemptsStillReachTheRetryLimit() async {
    let transcriber = FlakyTranscriber(failures: 99)
    let segmentID = UUID()
    var job = await pipeline(transcriber, recorder: Recorder(), now: t0)
      .processSegment(segmentID: segmentID, audioData: Data([1])).jobs[0]
    XCTAssertEqual(job.attempts, 3)
    var lastOutcome: ProcessingPipeline.Outcome?
    for _ in 0..<5 where job.status == .retryScheduled {
      let outcome = await pipeline(transcriber, recorder: Recorder(), now: t0)
        .resume(job: job, input: SegmentProcessingInput(audioData: Data([1])))
      job = outcome.jobs[0]
      lastOutcome = outcome
    }
    // 引き継いだ試行回数で上限（5 回）に届き、終端失敗になる。要約は blocked。
    XCTAssertEqual(job.status, .failed)
    XCTAssertEqual(job.attempts, 5)
    XCTAssertEqual(lastOutcome?.jobs.last?.stage, .summary)
    XCTAssertEqual(lastOutcome?.jobs.last?.status, .blocked)
  }
}
