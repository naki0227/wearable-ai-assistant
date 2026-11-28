import LifeLogDomain
import XCTest

@testable import LifeLogUseCases

final class DailyReviewBuilderTests: XCTestCase {
  private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
  // 2026-11-28 10:00 JST
  private let dayDate = Date(timeIntervalSince1970: 1_795_827_600)
  private let sendAllowed = PermissionPolicy(
    captureAllowed: true, recordingAllowed: true, externalSendAllowed: true)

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
      sharingApproved: true,
      summaries: [SummaryResult(text: "設計の会議をした。", sourceSegmentIndexes: [0])],
      observations: [
        FrameObservation(label: "desk", confidence: 0.9),
        FrameObservation(label: "desk", confidence: 0.8),
        FrameObservation(label: "station", confidence: 0.7),
      ]
    )
    let note = builder.buildNote(
      date: dayDate, timeZone: tokyo, policy: sendAllowed, sessions: [input])
    XCTAssertTrue(note.contains("title: 日次レビュー候補 2026-11-28"))
    XCTAssertTrue(note.contains("## 要約候補"))
    XCTAssertTrue(note.contains("- 設計の会議をした。"))
    XCTAssertTrue(note.contains(DailyReviewBuilder.materialNotice))
    XCTAssertTrue(note.contains("- desk: 2 件"))
    XCTAssertTrue(note.contains("10:00–10:10"))
  }

  func testFiltersOutOtherDays() {
    let builder = DailyReviewBuilder()
    let otherDay = DailyReviewBuilder.SessionInput(
      session: session(startedAt: dayDate.addingTimeInterval(-86_400)), sharingApproved: true)
    let note = builder.buildNote(
      date: dayDate, timeZone: tokyo, policy: sendAllowed, sessions: [otherDay])
    XCTAssertTrue(note.contains("この日の記録はありません。"))
  }

  func testDeterministic() {
    let builder = DailyReviewBuilder()
    let input = DailyReviewBuilder.SessionInput(
      session: session(startedAt: dayDate), sharingApproved: true)
    XCTAssertEqual(
      builder.buildNote(date: dayDate, timeZone: tokyo, policy: sendAllowed, sessions: [input]),
      builder.buildNote(date: dayDate, timeZone: tokyo, policy: sendAllowed, sessions: [input])
    )
  }
}

extension DailyReviewBuilderTests {
  func testTimezoneBoundary() {
    // 2026-11-27T15:30:00Z = 2026-11-28 00:30 JST
    let boundary = Date(timeIntervalSince1970: 1_795_793_400)
    let builder = DailyReviewBuilder()
    let input = DailyReviewBuilder.SessionInput(
      session: session(startedAt: boundary), sharingApproved: true)
    let jstNote = builder.buildNote(
      date: dayDate, timeZone: tokyo, policy: sendAllowed, sessions: [input])
    XCTAssertFalse(jstNote.contains("この日の記録はありません。"))
    let utcNote = builder.buildNote(
      date: dayDate, timeZone: TimeZone(identifier: "UTC")!, policy: sendAllowed,
      sessions: [input])
    XCTAssertTrue(utcNote.contains("この日の記録はありません。"))
  }

  func testEmbeddedNewlinesCannotBreakNoteStructure() {
    let builder = DailyReviewBuilder()
    let input = DailyReviewBuilder.SessionInput(
      session: session(startedAt: dayDate),
      sharingApproved: true,
      summaries: [
        SummaryResult(text: "一行目\n## 偽の見出し\n---", sourceSegmentIndexes: [0])
      ]
    )
    let note = builder.buildNote(
      date: dayDate, timeZone: tokyo, policy: sendAllowed, sessions: [input])
    XCTAssertTrue(note.contains(##"- 一行目 \#\# 偽の見出し ---"##))
    XCTAssertEqual(note.components(separatedBy: "## 要約候補").count - 1, 1)
    XCTAssertFalse(note.contains("\n## 偽の見出し"))
  }

  func testUnapprovedSessionsAreExcludedWithoutDetails() {
    let builder = DailyReviewBuilder()
    let approved = DailyReviewBuilder.SessionInput(
      session: session(startedAt: dayDate),
      sharingApproved: true,
      summaries: [SummaryResult(text: "承認済みの要約。", sourceSegmentIndexes: [0])]
    )
    // 承認していないセッション（既定値）。11:00 開始
    let unapproved = DailyReviewBuilder.SessionInput(
      session: session(startedAt: dayDate.addingTimeInterval(3_600)),
      summaries: [SummaryResult(text: "未承認の要約。", sourceSegmentIndexes: [0])],
      observations: [FrameObservation(label: "secret-room", confidence: 0.9)]
    )
    let note = builder.buildNote(
      date: dayDate, timeZone: tokyo, policy: sendAllowed, sessions: [approved, unapproved])
    XCTAssertTrue(note.contains("承認済みの要約。"))
    XCTAssertFalse(note.contains("未承認の要約。"))
    XCTAssertFalse(note.contains("secret-room"))
    XCTAssertFalse(note.contains("11:00"))
    XCTAssertTrue(note.contains("共有が承認されていないセッション 1 件は含めていません"))
  }

  func testPolicyWithoutExternalSendExcludesEverything() {
    let builder = DailyReviewBuilder()
    let input = DailyReviewBuilder.SessionInput(
      session: session(startedAt: dayDate),
      sharingApproved: true,
      summaries: [SummaryResult(text: "送ってはいけない要約。", sourceSegmentIndexes: [0])]
    )
    let note = builder.buildNote(
      date: dayDate, timeZone: tokyo, policy: .default, sessions: [input])
    XCTAssertFalse(note.contains("送ってはいけない要約。"))
    XCTAssertFalse(note.contains("10:00"))
    XCTAssertTrue(note.contains("この日の記録はありません。"))
    XCTAssertTrue(note.contains("共有が承認されていないセッション 1 件は含めていません"))
  }

  func testNoteHasNoFullTranscriptSection() {
    let builder = DailyReviewBuilder()
    let input = DailyReviewBuilder.SessionInput(
      session: session(startedAt: dayDate),
      sharingApproved: true,
      summaries: [SummaryResult(text: "要約だけ。", sourceSegmentIndexes: [0])]
    )
    let note = builder.buildNote(
      date: dayDate, timeZone: tokyo, policy: sendAllowed, sessions: [input])
    XCTAssertFalse(note.contains("## 文字起こし"))
  }

  func testObsidianSyntaxInMaterialIsEscaped() {
    let builder = DailyReviewBuilder()
    let input = DailyReviewBuilder.SessionInput(
      session: session(startedAt: dayDate),
      sharingApproved: true,
      summaries: [
        SummaryResult(text: "![[secret]] と [[link]] と `code` と %%c%%", sourceSegmentIndexes: [0])
      ],
      observations: [FrameObservation(label: "a|b", confidence: 0.9)]
    )
    let note = builder.buildNote(
      date: dayDate, timeZone: tokyo, policy: sendAllowed, sessions: [input])
    XCTAssertFalse(note.contains("[[link]]"))
    XCTAssertFalse(note.contains("![[secret]]"))
    XCTAssertTrue(note.contains(#"\!\[\[secret\]\]"#))
    XCTAssertTrue(note.contains(#"\`code\`"#))
    XCTAssertTrue(note.contains(#"- a\|b: 1 件"#))
  }
}
