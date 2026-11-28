import LifeLogDomain
import LifeLogUseCases
import XCTest

@testable import LifeLogInfrastructure

final class ProcessingPipelineTests: XCTestCase {
  func testTranscriptionThenSummaryAndVision() async {
    let pipeline = ProcessingPipeline(
      transcriber: FakeTranscriber(
        text: "今日は会議で設計の話をした。設計のレビューもした。昼は蕎麦だった。設計は明日も続く。"),
      observer: FakeVisionObserver(),
      sleep: { _ in }
    )
    let outcome = await pipeline.processSegment(
      segmentID: UUID(),
      audioData: Data([1, 2, 3]),
      frameDataList: [Data([9])]
    )
    XCTAssertEqual(outcome.jobs.map(\.stage), [.transcription, .summary, .vision])
    XCTAssertTrue(outcome.jobs.allSatisfy { $0.status == .succeeded })
    XCTAssertNotNil(outcome.transcript)
    XCTAssertEqual(outcome.observations.map(\.label), ["desk"])
    XCTAssertTrue(outcome.summary?.text.contains("設計") ?? false)
  }

  func testTranscriptionFailureBlocksSummary() async {
    let pipeline = ProcessingPipeline(
      transcriber: FakeTranscriber(shouldFail: true),
      retryPolicy: RetryPolicy(maxAttempts: 3),
      sleep: { _ in }
    )
    let outcome = await pipeline.processSegment(segmentID: UUID(), audioData: Data([1]))
    XCTAssertEqual(outcome.jobs.count, 2)
    XCTAssertEqual(outcome.jobs[0].status, .failed)
    XCTAssertEqual(outcome.jobs[0].attempts, 3)
    XCTAssertEqual(outcome.jobs[1].stage, .summary)
    XCTAssertEqual(outcome.jobs[1].status, .blocked)
    XCTAssertNil(outcome.summary)
  }

  func testNoAudioSkipsTranscription() async {
    let pipeline = ProcessingPipeline(transcriber: FakeTranscriber(), sleep: { _ in })
    let outcome = await pipeline.processSegment(segmentID: UUID(), audioData: nil)
    XCTAssertTrue(outcome.jobs.isEmpty)
    XCTAssertNil(outcome.transcript)
  }

  func testSpeakerRecordsText() async throws {
    let speaker = RecordingSpeaker()
    try await speaker.speak(text: "要約を読み上げます")
    XCTAssertEqual(speaker.spokenTexts, ["要約を読み上げます"])
  }
}

extension ProcessingPipelineTests {
  func testJobUpdatesExposeRetryScheduled() async {
    let lock = NSLock()
    var statuses: [JobStatus] = []
    let pipeline = ProcessingPipeline(
      transcriber: FakeTranscriber(shouldFail: true),
      retryPolicy: RetryPolicy(maxAttempts: 2),
      sleep: { _ in },
      onJobUpdate: { job in
        if job.stage == .transcription {
          lock.lock()
          statuses.append(job.status)
          lock.unlock()
        }
      }
    )
    _ = await pipeline.processSegment(segmentID: UUID(), audioData: Data([1]))
    XCTAssertEqual(statuses, [.running, .retryScheduled, .running, .failed])
  }
}

private struct NonRetryableStubError: Error, NonRetryableError {}

private struct StubTranscriber: Transcribing {
  var error: Error
  func transcribe(segmentID: UUID, audioData: Data, baseOffsetMs: Int64) async throws
    -> Transcript
  {
    throw error
  }
}

private struct SleepyTranscriber: Transcribing {
  func transcribe(segmentID: UUID, audioData: Data, baseOffsetMs: Int64) async throws
    -> Transcript
  {
    try await Task.sleep(nanoseconds: 60_000_000_000)
    return Transcript(segmentID: segmentID, segments: [])
  }
}

extension ProcessingPipelineTests {
  func testNonRetryableErrorFailsImmediately() async {
    let pipeline = ProcessingPipeline(
      transcriber: StubTranscriber(error: NonRetryableStubError()),
      sleep: { _ in }
    )
    let outcome = await pipeline.processSegment(segmentID: UUID(), audioData: Data([1]))
    XCTAssertEqual(outcome.jobs[0].status, .failed)
    XCTAssertEqual(outcome.jobs[0].attempts, 1)
  }

  func testErrorCodeIncludesStreamFailedReason() async {
    let pipeline = ProcessingPipeline(
      transcriber: StubTranscriber(
        error: CaptureError.streamFailed(reason: "speechTimeout")),
      retryPolicy: RetryPolicy(maxAttempts: 1),
      sleep: { _ in }
    )
    let outcome = await pipeline.processSegment(segmentID: UUID(), audioData: Data([1]))
    XCTAssertEqual(outcome.jobs[0].errorCode, "streamFailed:speechTimeout")
  }

  func testCancelledJobReturnsToRetryScheduled() async {
    let pipeline = ProcessingPipeline(
      transcriber: SleepyTranscriber(),
      sleep: { _ in }
    )
    let task = Task {
      await pipeline.processSegment(segmentID: UUID(), audioData: Data([1]))
    }
    // 処理が始まった頃合いを見てキャンセルする
    try? await Task.sleep(nanoseconds: 200_000_000)
    task.cancel()
    let outcome = await task.value
    XCTAssertEqual(outcome.jobs[0].status, .retryScheduled)
    XCTAssertEqual(outcome.jobs[0].errorCode, "cancelled")
    XCTAssertEqual(outcome.jobs[0].attempts, 0)
  }
}
