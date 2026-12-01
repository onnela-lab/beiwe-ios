import XCTest
import BeiweCore
@testable import SurveyQuestionDisplayLogic

/// source: BeiweCore/Sources/BeiweCore/FileCountCache.swift (the app calls the same code)
class FileCountCacheTests: XCTestCase {
    func testFirstCallComputes() {
        XCTAssertFalse(ApiManagerLogic.fileCountCacheIsFresh(computedAt: nil, now: 100, interval: 60))
    }

    func testFreshWithinInterval() {
        XCTAssertTrue(ApiManagerLogic.fileCountCacheIsFresh(computedAt: 100, now: 100, interval: 60))
        XCTAssertTrue(ApiManagerLogic.fileCountCacheIsFresh(computedAt: 100, now: 159.9, interval: 60))
    }

    func testStaleAfterInterval() {
        XCTAssertFalse(ApiManagerLogic.fileCountCacheIsFresh(computedAt: 100, now: 160, interval: 60))
        XCTAssertFalse(ApiManagerLogic.fileCountCacheIsFresh(computedAt: 100, now: 1000, interval: 60))
    }

    func testClockGoingBackwardsRecomputes() {
        XCTAssertFalse(ApiManagerLogic.fileCountCacheIsFresh(computedAt: 100, now: 99, interval: 60))
    }
}
