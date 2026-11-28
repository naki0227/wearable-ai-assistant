import XCTest

@testable import LifeLogUseCases

final class UseCasesPlaceholderTests: XCTestCase {
  func testPlaceholderVersionIsZeroUntilPR02() {
    XCTAssertEqual(LifeLogUseCases.placeholderVersion, 0)
  }
}
