import LifeLogDomain
import XCTest

@testable import LifeLogUseCases

final class DailyReviewBuilderTests: XCTestCase {
  private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
  // 2026-11-28 10:00 JST
  private let dayDate = Date(timeIntervalSince1970: 1_795_827_600)

  private func session(startedAt: Date, mode: RecordingMode = .audioOnly) -> RecordingSession {
    RecordingSession(
      id: UUID(),
      startedAtUTC: startedAt,
      endedAtUTC: startedAt.addingTimeInterval(600),
      mode: mode,
      captureSource: .mock,
      state: .finalized,
      policyVersion: 1
    )
  }

  func testBuildsNoteWithSummariesAndLabels() {
    let builder = DailyReviewBuilder()
    let input = DailyReviewBuilder.SessionInput(
      session: session(startedAt: dayDate),
      transcripts: [
        Transcript(
          segmentID: UUID(),
          segments: [TranscriptSegment(startOffsetMs: 0, endOffsetMs: 1_000, text: "会議の記録")]
        )
      ],
      summaries: [SummaryResult(text: "設計の会議をした。", sourceSegmentIndexes: [0])],
      observations: [
        FrameObservation(label: "desk", confidence: 0.9),
        FrameObservation(label: "desk", confidence: 0.8),
        FrameObservation(label: "station", confidence: 0.7),
      ]
    )
    let note = builder.buildNote(date: dayDate, timeZone: tokyo, sessions: [input])
    XCTAssertTrue(note.contains("title: 日次レビュー候補 2026-11-28"))
    XCTAssertTrue(note.contains("## 要約候補"))
    XCTAssertTrue(note.contains("- 設計の会議をした。"))
    XCTAssertTrue(note.contains("- 会議の記録"))
    XCTAssertTrue(note.contains("- desk: 2 件"))
    XCTAssertTrue(note.contains("10:00–10:10"))
  }

  func testFiltersOutOtherDays() {
    let builder = DailyReviewBuilder()
    let otherDay = DailyReviewBuilder.SessionInput(
      session: session(startedAt: dayDate.addingTimeInterval(-86_400)))
    let note = builder.buildNote(date: dayDate, timeZone: tokyo, sessions: [otherDay])
    XCTAssertTrue(note.contains("この日の記録はありません。"))
  }

  func testDeterministic() {
    let builder = DailyReviewBuilder()
    let input = DailyReviewBuilder.SessionInput(session: session(startedAt: dayDate))
    XCTAssertEqual(
      builder.buildNote(date: dayDate, timeZone: tokyo, sessions: [input]),
      builder.buildNote(date: dayDate, timeZone: tokyo, sessions: [input])
    )
  }
}
