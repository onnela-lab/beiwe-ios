import BeiweCore
import XCTest

// 2023-11-14 22:13:20 UTC
private let t0 = 1_700_000_000.0

class TestIndicatorLogicTests: XCTestCase {
    // MARK: enable condition

    // only a -Onone build with env exactly "1" turns it on
    func testIsEnabledTruthTable() {
        AssertTrue(TestIndicatorLogic.isEnabled(debugAssert: true, envValue: "1"))
        AssertFalse(TestIndicatorLogic.isEnabled(debugAssert: true, envValue: "0"))
        AssertFalse(TestIndicatorLogic.isEnabled(debugAssert: true, envValue: nil))
        AssertFalse(TestIndicatorLogic.isEnabled(debugAssert: true, envValue: "true"))
        AssertFalse(TestIndicatorLogic.isEnabled(debugAssert: true, envValue: ""))
        AssertFalse(TestIndicatorLogic.isEnabled(debugAssert: false, envValue: "1"))
        AssertFalse(TestIndicatorLogic.isEnabled(debugAssert: false, envValue: nil))
    }

    // MARK: tick age and stale

    func testTickAgeFreshTickIsZero() {
        AssertEqual(TestIndicatorLogic.tickAge(lastTick: t0, now: t0), 0)
    }

    func testTickAgeFloors() {
        AssertEqual(TestIndicatorLogic.tickAge(lastTick: t0, now: t0 + 9.9), 9)
        AssertEqual(TestIndicatorLogic.tickAge(lastTick: t0, now: t0 + 31), 31)
    }

    // a clock set back must not show a negative age
    func testTickAgeClockMovedBackIsZero() {
        AssertEqual(TestIndicatorLogic.tickAge(lastTick: t0, now: t0 - 5), 0)
    }

    func testTickAgeNeverTickedIsNil() {
        AssertNil(TestIndicatorLogic.tickAge(lastTick: nil, now: t0))
    }

    func testIsStaleFreshTickIsNotStale() {
        AssertFalse(TestIndicatorLogic.isStale(lastTick: t0, now: t0))
    }

    func testIsStale29_9SecondsIsNotStale() {
        AssertFalse(TestIndicatorLogic.isStale(lastTick: t0, now: t0 + 29.9))
    }

    // pinned: the boundary is strict, exactly 30.0 s is still green
    func testIsStaleExactly30SecondsIsNotStale() {
        AssertFalse(TestIndicatorLogic.isStale(lastTick: t0, now: t0 + 30.0))
    }

    func testIsStale30_1SecondsIsStale() {
        AssertTrue(TestIndicatorLogic.isStale(lastTick: t0, now: t0 + 30.1))
    }

    func testIsStale31SecondsIsStale() {
        AssertTrue(TestIndicatorLogic.isStale(lastTick: t0, now: t0 + 31))
    }

    // a run on the registration screen has no tick yet: not an alarm
    func testIsStaleNeverTickedIsNotStale() {
        AssertFalse(TestIndicatorLogic.isStale(lastTick: nil, now: t0))
    }

    // MARK: clock text

    func testClockTextUtc() {
        AssertEqual(TestIndicatorLogic.clockText(now: t0, utcOffsetSeconds: 0), "22:13:20")
    }

    func testClockTextPositiveOffsetWrapsPastMidnight() {
        AssertEqual(TestIndicatorLogic.clockText(now: t0, utcOffsetSeconds: 3600), "23:13:20")
        AssertEqual(TestIndicatorLogic.clockText(now: t0, utcOffsetSeconds: 7200), "00:13:20")
    }

    func testClockTextNegativeOffset() {
        AssertEqual(TestIndicatorLogic.clockText(now: t0, utcOffsetSeconds: -5 * 3600), "17:13:20")
    }

    func testClockTextNegativeOffsetWrapsBeforeMidnight() {
        AssertEqual(TestIndicatorLogic.clockText(now: 0, utcOffsetSeconds: -1), "23:59:59")
    }

    func testClockTextIgnoresFraction() {
        AssertEqual(TestIndicatorLogic.clockText(now: 0.9, utcOffsetSeconds: 0), "00:00:00")
    }

    // MARK: sanitize

    func testSanitizeReplacesSeparatorsSpacesAndNonAscii() {
        AssertEqual(TestIndicatorLogic.sanitize("a;b=c d\u{00E9}", maxLength: 20), "a_b_c_d_")
    }

    func testSanitizeKeepsAllowedCharacters() {
        AssertEqual(TestIndicatorLogic.sanitize("Ab9_.-", maxLength: 20), "Ab9_.-")
    }

    func testSanitizeTruncates() {
        AssertEqual(TestIndicatorLogic.sanitize("abcdefghijklmnop", maxLength: 12), "abcdefghijkl")
    }

    func testSanitizeEmptyIsQuestionMark() {
        AssertEqual(TestIndicatorLogic.sanitize("", maxLength: 12), "?")
    }

    func testIsNoiseEvent() {
        AssertTrue(TestIndicatorLogic.isNoiseEvent("set_timer"))
        AssertFalse(TestIndicatorLogic.isNoiseEvent("app_start"))
        AssertFalse(TestIndicatorLogic.isNoiseEvent(""))
    }

    // MARK: strip text

    func testStripTextNormal() {
        let text = TestIndicatorLogic.stripText(job: "J12", now: t0, utcOffsetSeconds: 0, lastTick: t0 - 12,
                                                lastEvent: "app_start", lastEventAt: t0 - 5)
        AssertEqual(text, "J12 22:13:20 tick 12s ev app_start 5s")
    }

    // before the first tick: dash, not a number
    func testStripTextNoTick() {
        let text = TestIndicatorLogic.stripText(job: "J12", now: t0, utcOffsetSeconds: 0, lastTick: nil,
                                                lastEvent: "app_start", lastEventAt: t0 - 5)
        AssertEqual(text, "J12 22:13:20 tick - ev app_start 5s")
    }

    func testStripTextNoEvent() {
        let text = TestIndicatorLogic.stripText(job: "J12", now: t0, utcOffsetSeconds: 0, lastTick: t0 - 12,
                                                lastEvent: nil, lastEventAt: nil)
        AssertEqual(text, "J12 22:13:20 tick 12s ev -")
    }

    func testStripTextMissingJobIsQuestionMark() {
        let text = TestIndicatorLogic.stripText(job: nil, now: t0, utcOffsetSeconds: 0, lastTick: t0,
                                                lastEvent: nil, lastEventAt: nil)
        AssertEqual(text, "? 22:13:20 tick 0s ev -")
    }

    func testStripTextLongJobAndEventAreTruncated() {
        let text = TestIndicatorLogic.stripText(job: "job-with-a-long-name", now: t0, utcOffsetSeconds: 0,
                                                lastTick: t0, lastEvent: "a_very_long_event_name", lastEventAt: t0)
        AssertEqual(text, "job-with 22:13:20 tick 0s ev a_very_long_ 0s")
    }

    func testStripTextEmptyEventTextIsQuestionMark() {
        let text = TestIndicatorLogic.stripText(job: "J12", now: t0, utcOffsetSeconds: 0, lastTick: t0,
                                                lastEvent: "", lastEventAt: t0)
        AssertEqual(text, "J12 22:13:20 tick 0s ev ? 0s")
    }

    // MARK: QR payload

    func testQrPayloadExactString() {
        let payload = TestIndicatorLogic.qrPayload(job: "J12", now: t0, lastTick: t0 - 10, lastEvent: "app_start")
        AssertEqual(payload, "bw1;j=J12;t=1700000000;a=10;e=app_start")
    }

    // key order is part of the contract: marker, j, t, a, e
    func testQrPayloadKeyOrder() {
        let payload = TestIndicatorLogic.qrPayload(job: "J12", now: t0, lastTick: t0, lastEvent: "x")
        let parts = payload.split(separator: ";").map(String.init)
        AssertEqual(parts.map { $0.split(separator: "=").first.map(String.init) ?? "" }, ["bw1", "j", "t", "a", "e"])
    }

    func testQrPayloadMissingJobIsQuestionMark() {
        let payload = TestIndicatorLogic.qrPayload(job: nil, now: t0, lastTick: t0, lastEvent: "x")
        AssertTrue(payload.contains(";j=?;"))
    }

    func testQrPayloadNeverTickedAndNoEventUseDash() {
        let payload = TestIndicatorLogic.qrPayload(job: "J12", now: t0, lastTick: nil, lastEvent: nil)
        AssertEqual(payload, "bw1;j=J12;t=1700000000;a=-;e=-")
    }

    func testQrPayloadEmptyEventIsQuestionMark() {
        let payload = TestIndicatorLogic.qrPayload(job: "J12", now: t0, lastTick: t0, lastEvent: "")
        AssertTrue(payload.hasSuffix(";e=?"))
    }

    func testQrPayloadLongEventIsTruncated() {
        let payload = TestIndicatorLogic.qrPayload(job: "J12", now: t0, lastTick: t0, lastEvent: "abcdefghijklmnopqrstuvwxyz")
        AssertTrue(payload.hasSuffix(";e=abcdefghijkl"))
    }

    func testQrPayloadAgeIsCappedAt999() {
        let payload = TestIndicatorLogic.qrPayload(job: "J12", now: t0 + 100_000, lastTick: t0, lastEvent: "x")
        AssertTrue(payload.contains(";a=999;"))
    }

    // worst case must stay inside QR version 3, level L (53 bytes)
    func testQrPayloadWorstCaseFitsInQrMaxBytes() {
        let payload = TestIndicatorLogic.qrPayload(job: "12345678901234", now: 9_999_999_999, lastTick: 0,
                                                   lastEvent: "abcdefghijklmnopqrstuvwxyz")
        AssertTrue(payload.utf8.count <= TestIndicatorLogic.qrMaxBytes, "\(payload.utf8.count) bytes: \(payload)")
        AssertEqual(payload.utf8.count, 48)
    }

    // MARK: parse payload

    func testParsePayloadRoundTrip() {
        let payload = TestIndicatorLogic.qrPayload(job: "J12", now: t0, lastTick: t0 - 10, lastEvent: "app_start")
        let fields = TestIndicatorLogic.parsePayload(payload)
        AssertEqual(fields?["job"], "J12")
        AssertEqual(fields?["time"], "1700000000")
        AssertEqual(fields?["tickAge"], "10")
        AssertEqual(fields?["event"], "app_start")
    }

    func testParsePayloadWrongMarkerIsNil() {
        AssertNil(TestIndicatorLogic.parsePayload("bw2;j=J12;t=1;a=1;e=x"))
        AssertNil(TestIndicatorLogic.parsePayload("hello"))
        AssertNil(TestIndicatorLogic.parsePayload(""))
    }

    func testParsePayloadMissingFieldIsNil() {
        AssertNil(TestIndicatorLogic.parsePayload("bw1;j=J12;t=1;a=1"))
        AssertNil(TestIndicatorLogic.parsePayload("bw1;j=J12;t=1;e=x"))
    }

    // MARK: QR size

    func testQrModuleCountBoundaries() {
        AssertEqual(TestIndicatorLogic.qrModuleCount(payloadBytes: 17), 21)
        AssertEqual(TestIndicatorLogic.qrModuleCount(payloadBytes: 18), 25)
        AssertEqual(TestIndicatorLogic.qrModuleCount(payloadBytes: 32), 25)
        AssertEqual(TestIndicatorLogic.qrModuleCount(payloadBytes: 33), 29)
        AssertEqual(TestIndicatorLogic.qrModuleCount(payloadBytes: 53), 29)
        AssertEqual(TestIndicatorLogic.qrModuleCount(payloadBytes: 54), 33)
    }

    func testQrModuleCountLargestAndTooBig() {
        AssertEqual(TestIndicatorLogic.qrModuleCount(payloadBytes: 134), 41)
        AssertEqual(TestIndicatorLogic.qrModuleCount(payloadBytes: 135), 0)
    }

    func testPixelsPerModule() {
        AssertEqual(TestIndicatorLogic.pixelsPerModule(modules: 29, maxSidePoints: 30, scale: 3), 3)
        AssertEqual(TestIndicatorLogic.pixelsPerModule(modules: 29, maxSidePoints: 30, scale: 2), 2)
        AssertEqual(TestIndicatorLogic.pixelsPerModule(modules: 21, maxSidePoints: 30, scale: 3), 4)
    }

    // too many modules for the cell: still 1 px, never 0
    func testPixelsPerModuleNeverBelowOne() {
        AssertEqual(TestIndicatorLogic.pixelsPerModule(modules: 41, maxSidePoints: 30, scale: 1), 1)
    }

    // MARK: rects (design table 1)

    private func assertRect(_ r: (x: Double, y: Double, width: Double, height: Double),
                            _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                            file: StaticString = #filePath, line: UInt = #line) {
        AssertEqual([r.x, r.y, r.width, r.height], [x, y, w, h], file: file, line: line)
    }

    func testRectsIPhone8Plus() {
        assertRect(TestIndicatorLogic.stripRect(screenWidth: 414, screenHeight: 736), 0, 702, 414, 34)
        assertRect(TestIndicatorLogic.qrCellRect(screenWidth: 414, screenHeight: 736), 380, 702, 34, 34)
        assertRect(TestIndicatorLogic.pixelRect(TestIndicatorLogic.stripRect(screenWidth: 414, screenHeight: 736), scale: 3),
                   0, 2106, 1242, 102)
        assertRect(TestIndicatorLogic.pixelRect(TestIndicatorLogic.qrCellRect(screenWidth: 414, screenHeight: 736), scale: 3),
                   1140, 2106, 102, 102)
    }

    func testRectsSimulatorIPhone17Pro() {
        assertRect(TestIndicatorLogic.stripRect(screenWidth: 402, screenHeight: 874), 0, 840, 402, 34)
        assertRect(TestIndicatorLogic.qrCellRect(screenWidth: 402, screenHeight: 874), 368, 840, 34, 34)
        assertRect(TestIndicatorLogic.pixelRect(TestIndicatorLogic.stripRect(screenWidth: 402, screenHeight: 874), scale: 3),
                   0, 2520, 1206, 102)
        assertRect(TestIndicatorLogic.pixelRect(TestIndicatorLogic.qrCellRect(screenWidth: 402, screenHeight: 874), scale: 3),
                   1104, 2520, 102, 102)
    }

    func testRectsIPhone6s() {
        assertRect(TestIndicatorLogic.stripRect(screenWidth: 375, screenHeight: 667), 0, 633, 375, 34)
        assertRect(TestIndicatorLogic.qrCellRect(screenWidth: 375, screenHeight: 667), 341, 633, 34, 34)
        assertRect(TestIndicatorLogic.pixelRect(TestIndicatorLogic.stripRect(screenWidth: 375, screenHeight: 667), scale: 2),
                   0, 1266, 750, 68)
        assertRect(TestIndicatorLogic.pixelRect(TestIndicatorLogic.qrCellRect(screenWidth: 375, screenHeight: 667), scale: 2),
                   682, 1266, 68, 68)
    }
}
