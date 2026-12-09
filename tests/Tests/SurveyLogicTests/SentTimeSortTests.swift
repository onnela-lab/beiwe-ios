import BeiweCore
import XCTest

/// BD23 part 2: the delivered-notification backlog is handled oldest sent_time first.
class SentTimeSortTests: XCTestCase {
    private typealias Item = (name: String, sent: String?)

    private func sorted(_ items: [Item]) -> [String] {
        AppDelegateLogic.sortedBySentTime(items, sentTime: { $0.sent }).map { $0.name }
    }

    func testReversedInputComesOutOldestFirst() {
        AssertEqual(sorted([("c", "2026-03-03T10:00:00Z"), ("b", "2026-03-02T10:00:00Z"), ("a", "2026-03-01T10:00:00Z")]),
                    ["a", "b", "c"])
    }

    func testAlreadySortedInputIsUnchanged() {
        AssertEqual(sorted([("a", "2026-03-01T10:00:00Z"), ("b", "2026-03-02T10:00:00Z")]), ["a", "b"])
    }

    // equal times keep arrival order (stable), whatever the names say
    func testEqualTimesKeepArrivalOrder() {
        let t = "2026-03-01T10:00:00Z"
        AssertEqual(sorted([("z", t), ("m", t), ("a", t)]), ["z", "m", "a"])
    }

    // same instant written with different zone text is still equal
    func testEqualInstantsInDifferentZonesKeepArrivalOrder() {
        AssertEqual(sorted([("x", "2026-03-01T10:00:00Z"), ("y", "2026-03-01T11:00:00+01:00")]), ["x", "y"])
        AssertEqual(sorted([("y", "2026-03-01T11:00:00+01:00"), ("x", "2026-03-01T10:00:00Z")]), ["y", "x"])
    }

    // missing sent_time goes after every dated one, in arrival order
    func testMissingSentTimeGoesLastInArrivalOrder() {
        AssertEqual(sorted([("n1", nil), ("late", "2026-03-02T10:00:00Z"), ("n2", nil), ("early", "2026-03-01T10:00:00Z")]),
                    ["early", "late", "n1", "n2"])
    }

    // an unparsable sent_time is treated like a missing one (not as time 0, which would sort first)
    func testUnparsableSentTimeGoesLastInArrivalOrder() {
        AssertEqual(sorted([("bad", "not a time"), ("late", "2026-03-02T10:00:00Z"), ("empty", ""), ("early", "2026-03-01T10:00:00Z")]),
                    ["early", "late", "bad", "empty"])
    }

    func testMixedMissingUnparsableAndEqual() {
        let t = "2026-03-05T00:00:00Z"
        AssertEqual(sorted([("u1", "junk"), ("t2a", t), ("m1", nil), ("t1", "2026-03-04T00:00:00.500Z"), ("t2b", t), ("u2", nil)]),
                    ["t1", "t2a", "t2b", "u1", "m1", "u2"])
    }

    func testEmptyAndSingle() {
        AssertEqual(sorted([]), [])
        AssertEqual(sorted([("a", nil)]), ["a"])
    }

    // server sends UTC without a zone designator at times; those parse as UTC
    func testZoneLessTimesAreUtc() {
        AssertEqual(sorted([("b", "2026-03-01T10:00:01"), ("a", "2026-03-01T10:00:00Z")]), ["a", "b"])
    }
}
