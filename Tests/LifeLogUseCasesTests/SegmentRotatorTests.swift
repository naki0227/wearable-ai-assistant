import XCTest

@testable import LifeLogUseCases

final class SegmentRotatorTests: XCTestCase {
  func testSequenceBoundaries() {
    let rotator = SegmentRotator()
    XCTAssertEqual(rotator.sequence(atElapsedMs: 0), 0)
    XCTAssertEqual(rotator.sequence(atElapsedMs: 299_999), 0)
    XCTAssertEqual(rotator.sequence(atElapsedMs: 300_000), 1)
    XCTAssertEqual(rotator.sequence(atElapsedMs: 901_000), 3)
    XCTAssertEqual(rotator.sequence(atElapsedMs: -5), 0)
  }

  func testAdvanceReportsBoundaryCrossingOnce() {
    var rotator = SegmentRotator()
    XCTAssertFalse(rotator.advance(toElapsedMs: 100_000))
    XCTAssertTrue(rotator.advance(toElapsedMs: 300_000))
    XCTAssertEqual(rotator.currentSequence, 1)
    XCTAssertFalse(rotator.advance(toElapsedMs: 350_000))
    XCTAssertTrue(rotator.advance(toElapsedMs: 650_000))
    XCTAssertEqual(rotator.currentSequence, 2)
    XCTAssertEqual(rotator.currentStartOffsetMs, 600_000)
  }

  func testAdvanceSkipsMultipleBoundaries() {
    var rotator = SegmentRotator()
    XCTAssertTrue(rotator.advance(toElapsedMs: 1_000_000))
    XCTAssertEqual(rotator.currentSequence, 3)
  }
}
