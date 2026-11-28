import LifeLogDomain
import XCTest

@testable import LifeLogUseCases

final class ExtractiveSummarizerTests: XCTestCase {
  private let summarizer = ExtractiveSummarizer()

  private func transcript(_ texts: [String]) -> Transcript {
    Transcript(
      segmentID: UUID(),
      segments: texts.enumerated().map {
        TranscriptSegment(
          startOffsetMs: Int64($0.offset) * 1_000,
          endOffsetMs: Int64($0.offset + 1) * 1_000,
          text: $0.element
        )
      }
    )
  }

  func testShortTranscriptReturnsEverything() {
    let result = summarizer.summarize(
      transcript(["今日は駅まで歩いた。", "天気が良かった。"]), maxSentences: 3)
    XCTAssertTrue(result.text.contains("駅まで歩いた"))
    XCTAssertEqual(result.sourceSegmentIndexes, [0, 1])
  }

  func testPicksFrequentTopicSentencesInOriginalOrder() {
    let result = summarizer.summarize(
      transcript([
        "猫は窓の外を見ていた。",
        "今日は会議で設計の話をした。設計のレビューもした。",
        "昼ごはんは蕎麦だった。",
        "設計の話は明日も続く。会議の結論は設計で決まる。",
      ]),
      maxSentences: 2
    )
    XCTAssertEqual(result.sourceSegmentIndexes, [1, 3])
    XCTAssertTrue(result.text.hasPrefix("今日は会議"))
  }

  func testEmptyTranscript() {
    let result = summarizer.summarize(transcript([]))
    XCTAssertEqual(result.text, "")
    XCTAssertEqual(result.sourceSegmentIndexes, [])
  }

  func testDeterministic() {
    let input = transcript(["a b c。", "d e f。", "a b c。", "g h i。"])
    XCTAssertEqual(summarizer.summarize(input), summarizer.summarize(input))
  }
}
