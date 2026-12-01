import BeiweCore
import XCTest
@testable import SurveyQuestionDisplayLogic

private let salt = [UInt8](0..<64)
private let anon = WifiHashing.anonymized(salt: salt, iterations: 1000)

private func freshDefaults() -> UserDefaults {
    let name = "WifiWiringLogicTests-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

class WifiWiringLogicTests: UnbufferedTestCase {

    // "changed to Wi-Fi" for the extra trigger: new state wifi, old known and not wifi
    func testChangedToWifi() {
        AssertTrue(ReachabilityManagerLogic.changedToWifi(from: .cellular, to: .wifi))
        AssertTrue(ReachabilityManagerLogic.changedToWifi(from: .unreachable, to: .wifi))
        AssertFalse(ReachabilityManagerLogic.changedToWifi(from: .wifi, to: .wifi))
        AssertFalse(ReachabilityManagerLogic.changedToWifi(from: .wifi, to: .cellular))
        AssertFalse(ReachabilityManagerLogic.changedToWifi(from: .cellular, to: .unreachable))
        AssertFalse(ReachabilityManagerLogic.changedToWifi(from: nil, to: .wifi), "first update at launch is not a change")
    }

    // outcome: row on a usable BSSID, else the reason (location first, then the ambiguous nil, then a bad BSSID)
    func testSampleOutcome() {
        let row = WifiInfoLogic.sampleOutcome(bssid: "a:b:c:1:2:3", locationAllowsWifiInfo: true, timestampMs: 5, hashing: anon)
        AssertEqual(row, .row(WifiInfoLogic.row(timestampMs: 5, bssid: "a:b:c:1:2:3", hashing: anon)!))
        AssertEqual(WifiInfoLogic.sampleOutcome(bssid: nil, locationAllowsWifiInfo: false, timestampMs: 5, hashing: anon),
                    .unavailable(.noPreciseLocation))
        AssertEqual(WifiInfoLogic.sampleOutcome(bssid: nil, locationAllowsWifiInfo: true, timestampMs: 5, hashing: anon),
                    .unavailable(.notWifiOrNoEntitlement))
        AssertEqual(WifiInfoLogic.sampleOutcome(bssid: "garbage", locationAllowsWifiInfo: true, timestampMs: 5, hashing: anon),
                    .unavailable(.badBssid))
    }

    func testReasonTextsAreTheEventContract() {
        AssertEqual(WifiUnavailableReason.noPreciseLocation.logMessage, "no_precise_location")
        AssertEqual(WifiUnavailableReason.badBssid.logMessage, "bad_bssid")
        AssertTrue(WifiUnavailableReason.notWifiOrNoEntitlement.logMessage.hasPrefix("not_wifi_or_no_entitlement"))
        AssertTrue(WifiUnavailableReason.notWifiOrNoEntitlement.logMessage.contains("cannot tell"))
    }

    // log a reason once per change, not every sample; a success resets it so a later failure logs again
    func testUnavailableReasonLoggedOnlyWhenItChanges() {
        AssertEqual(WifiInfoLogic.unavailableReasonToLog(current: .noPreciseLocation, last: nil), .noPreciseLocation)
        AssertNil(WifiInfoLogic.unavailableReasonToLog(current: .noPreciseLocation, last: .noPreciseLocation))
        AssertEqual(WifiInfoLogic.unavailableReasonToLog(current: .notWifiOrNoEntitlement, last: .noPreciseLocation), .notWifiOrNoEntitlement)
        AssertNil(WifiInfoLogic.unavailableReasonToLog(current: nil, last: .badBssid), "a good sample logs nothing")
        AssertNil(WifiInfoLogic.unavailableReasonToLog(current: nil, last: nil))
        // sequence: fail, fail, ok, fail -> two events
        var last: WifiUnavailableReason?
        var logged = 0
        for current: WifiUnavailableReason? in [.noPreciseLocation, .noPreciseLocation, nil, .noPreciseLocation] {
            if WifiInfoLogic.unavailableReasonToLog(current: current, last: last) != nil { logged += 1 }
            last = current
        }
        AssertEqual(logged, 2)
    }

    // vizier rule 1: a fetch that never returns stops blocking after the timeout
    func testFetchOutstandingEndsAtTheTimeout() {
        AssertFalse(WifiInfoLogic.fetchOutstanding(startedMs: nil, nowMs: 1_000))
        AssertTrue(WifiInfoLogic.fetchOutstanding(startedMs: 1_000, nowMs: 1_000))
        AssertTrue(WifiInfoLogic.fetchOutstanding(startedMs: 1_000, nowMs: 10_999))
        AssertFalse(WifiInfoLogic.fetchOutstanding(startedMs: 1_000, nowMs: 11_000))
        AssertFalse(WifiInfoLogic.fetchOutstanding(startedMs: 5_000, nowMs: 1_000), "clock set back must not stall sampling")
    }

    // vizier rule 2: a completion after pause / finish / a rebuild, or of an older fetch, writes nothing
    func testLateCompletionIsDropped() {
        AssertTrue(WifiInfoLogic.completionIsCurrent(fetchToken: 3, currentToken: 3, collecting: true))
        AssertFalse(WifiInfoLogic.completionIsCurrent(fetchToken: 3, currentToken: 4, collecting: true), "token moved on (pause, finish or newer fetch)")
        AssertFalse(WifiInfoLogic.completionIsCurrent(fetchToken: 3, currentToken: 3, collecting: false))
    }

    func testLocationRule() {
        AssertTrue(WifiInfoLogic.locationAllowsWifiInfo(authorized: true, fullAccuracy: true))
        AssertFalse(WifiInfoLogic.locationAllowsWifiInfo(authorized: true, fullAccuracy: false))
        AssertFalse(WifiInfoLogic.locationAllowsWifiInfo(authorized: false, fullAccuracy: true))
    }

    // per-install parameters: created once, then the same on every load
    func testStoreCreatesOnceAndKeeps() {
        let d = freshDefaults()
        var calls = 0
        let random: (Int) -> [UInt8] = { n in calls += 1; return (0..<n).map { UInt8(($0 + calls) % 256) } }
        let first = WifiHashParametersStore.loadOrCreate(defaults: d, randomBytes: random)
        let callsAfterFirst = calls
        let second = WifiHashParametersStore.loadOrCreate(defaults: d, randomBytes: random)
        AssertEqual(first, second)
        AssertEqual(calls, callsAfterFirst, "second load must not draw new random bytes")
        AssertEqual(first.salt.count, WifiInfoLogic.saltLength)
        AssertTrue(WifiInfoLogic.iterationRange.contains(first.iterations))
        AssertEqual(d.string(forKey: "wifi_hash_salt"), first.saltBase64)
        AssertEqual(d.integer(forKey: "wifi_hash_iterations"), first.iterations)
    }

    // a damaged or half-missing stored value is replaced, not trusted
    func testStoreReplacesDamagedValues() {
        let random: (Int) -> [UInt8] = { n in [UInt8](repeating: 7, count: n) }
        let badSalt = freshDefaults()
        badSalt.set("not base64 !!", forKey: "wifi_hash_salt"); badSalt.set(1000, forKey: "wifi_hash_iterations")
        let a = WifiHashParametersStore.loadOrCreate(defaults: badSalt, randomBytes: random)
        AssertEqual(a.salt, [UInt8](repeating: 7, count: 64))
        AssertEqual(badSalt.string(forKey: "wifi_hash_salt"), a.saltBase64)

        let badIterations = freshDefaults()
        badIterations.set(Data(salt).base64EncodedString(), forKey: "wifi_hash_salt"); badIterations.set(5, forKey: "wifi_hash_iterations")
        let b = WifiHashParametersStore.loadOrCreate(defaults: badIterations, randomBytes: random)
        AssertEqual(b.salt, [UInt8](repeating: 7, count: 64))
        AssertTrue(WifiInfoLogic.iterationRange.contains(b.iterations))

        let onlySalt = freshDefaults()
        onlySalt.set(Data(salt).base64EncodedString(), forKey: "wifi_hash_salt")
        AssertEqual(WifiHashParametersStore.loadOrCreate(defaults: onlySalt, randomBytes: random).salt, [UInt8](repeating: 7, count: 64))
    }

    // a stored value is used as is, not regenerated
    func testStoreUsesIntactValues() {
        let d = freshDefaults()
        d.set(Data(salt).base64EncodedString(), forKey: "wifi_hash_salt"); d.set(1000, forKey: "wifi_hash_iterations")
        let p = WifiHashParametersStore.loadOrCreate(defaults: d, randomBytes: { _ in XCTFail("must not draw"); return [] })
        AssertEqual(p, WifiHashParameters(salt: salt, iterations: 1000))
    }
}
