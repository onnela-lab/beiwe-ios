import BeiweCore
import ObjectMapper
import XCTest
@testable import SurveyQuestionDisplayLogic

// backend beiwe-backend constants/data_processing_constants.py REFERENCE_CHUNKREGISTRY_HEADERS[WIFI][IOS_API]; the backend
// inserts `UTC time` after column 0 itself, so the file header is this string without it.
// (REFERENCE_UPLOAD_HEADERS[WIFI][IOS_API] is `hashed MAC, frequency, RSSI`: an Android copy, the Android file has no
// timestamp column because fix_wifi_csv takes it from the file name, which runs for Android only.)
private let backendChunkHeader = "timestamp,UTC time,hashed MAC,frequency,RSSI"

// known vectors, python3:
//   import hashlib,base64; salt=bytes(range(64))
//   base64.b64encode(hashlib.pbkdf2_hmac('sha256',b'aa:bb:cc:dd:ee:ff',salt,1000,dklen=64)).decode()
//   base64.b64encode(hashlib.sha256(b'aa:bb:cc:dd:ee:ff').digest()).decode()
private let salt64 = [UInt8](0..<64)
private let otherSalt = [UInt8](1...64)
private let mac = "aa:bb:cc:dd:ee:ff"
private let pbkdf2Vector = "z7tGbJdeqFdrNa5PCnIYKRd/zhdQRw+AKG/D/wSk21BdgziWfqqQc0CQnm8sGdtWJtPtm9tq2W3jfQJBX+Wy6A=="
private let pbkdf2Vector900 = "HuelLMEPb3j7VV8p5PbYIkobphw6FH4uzGxRezGsmkDPfoOE7kY2+RMX89hVb8wEATafVyR/7ldjeqp7roAkOA=="
private let pbkdf2VectorOtherSalt = "tqkXR6Cg1NU9ZKsWl2EXtcLqnLVsMNYQ0mL/TjZj04DwO/Vvxvns7RWQFyALlK8I20bAacdUFciT/cYAmvI9Mw=="
private let pbkdf2VectorZeroPadded = "2u6f5hi98Evv1HkaGaicv85GmNLJyo9PvZzNdDKRrvSoqKx10yxs/qVX4XqQ66ScFmH7zcd3gQm+/oaopuJCnw=="  // 0a:0b:0c:0d:0e:0f, 1100
private let sha256Vector = "wVguh8gCIhiZGZ4obq2aftE+s7XjgnvmzBSfuCqeBPc="
private let sha256VectorZeroPadded = "AVcJOXoRZoDzwg5pp7PXq4FSYtGRz1ExzzCY7Desd8o="

private let anon = WifiHashing.anonymized(salt: salt64, iterations: 1000)

private func settingsFrom(_ deviceSettings: [String: Any]) -> StudySettings {
    Mapper<StudySettings>().map(JSON: ["device_settings": deviceSettings])!
}

class WifiInfoLogicTests: UnbufferedTestCase {

    // the backend matches the chunk header exactly; iOS rows carry the timestamp themselves
    func testHeaderMatchesTheBackendChunkHeaderWithoutUtcTime() {
        var columns = WifiInfoLogic.wifiCsvHeaders
        columns.insert("UTC time", at: 1)
        AssertEqual(columns.joined(separator: ","), backendChunkHeader)
    }

    // a row with another column count than the header shifts every later column in the backend's parse
    func testRowHasOneValuePerHeaderColumnInHeaderOrder() {
        let row = WifiInfoLogic.row(timestampMs: 1700000000123, bssid: mac, hashing: anon)!
        AssertEqual(row.count, WifiInfoLogic.wifiCsvHeaders.count)
        AssertEqual(row, ["1700000000123", pbkdf2Vector, "", ""])
    }

    // iOS has no frequency or RSSI for the connected network; empty keeps the backend's column positions
    func testFrequencyAndRssiAreEmpty() {
        let row = WifiInfoLogic.row(timestampMs: 1, bssid: mac, hashing: .plain)!
        AssertEqual(row[2], "")
        AssertEqual(row[3], "")
    }

    // the raw BSSID must never reach the file, in either mode
    func testNoRowHoldsTheRawBssid() {
        for hashing in [anon, WifiHashing.plain] {
            let row = WifiInfoLogic.row(timestampMs: 1, bssid: mac, hashing: hashing)!
            AssertFalse(row.joined(separator: ",").contains(":"), "colon in \(row)")
        }
    }

    // Android hashMAC with use_anonymized_hashing true: PBKDF2-HMAC-SHA256, 64 byte key (BouncyCastle 512 bits), base64
    func testAnonymizedHashMatchesPbkdf2Vectors() {
        AssertEqual(WifiInfoLogic.hashBSSID(mac, hashing: anon), pbkdf2Vector)
        AssertEqual(WifiInfoLogic.hashBSSID(mac, hashing: .anonymized(salt: salt64, iterations: 900)), pbkdf2Vector900)
        AssertEqual(WifiInfoLogic.hashBSSID("0a:0b:0c:0d:0e:0f", hashing: .anonymized(salt: salt64, iterations: 1100)), pbkdf2VectorZeroPadded)
    }

    // 64 byte key is 88 base64 characters; a 32 byte key (digest size) would be 44 and not match Android
    func testAnonymizedHashIsSixtyFourBytes() {
        AssertEqual(Data(base64Encoded: WifiInfoLogic.hashBSSID(mac, hashing: anon))?.count, 64)
    }

    // Android hashMAC with use_anonymized_hashing false: SHA-256 of the UTF-8 text, base64
    func testPlainHashMatchesSha256Vectors() {
        AssertEqual(WifiInfoLogic.hashBSSID(mac, hashing: .plain), sha256Vector)
        AssertEqual(WifiInfoLogic.hashBSSID("0a:0b:0c:0d:0e:0f", hashing: .plain), sha256VectorZeroPadded)
    }

    // researchers group rows by access point within one install: same input, same salt, same hash
    func testSameAccessPointGivesSameHashWithinOneInstall() {
        AssertEqual(WifiInfoLogic.hashBSSID(mac, hashing: anon), WifiInfoLogic.hashBSSID(mac, hashing: anon))
    }

    // a different install (salt) must not be linkable, and a different iteration count changes the value too
    func testDifferentSaltOrIterationsGiveADifferentHash() {
        AssertEqual(WifiInfoLogic.hashBSSID(mac, hashing: .anonymized(salt: otherSalt, iterations: 1000)), pbkdf2VectorOtherSalt)
        AssertNotEqual(WifiInfoLogic.hashBSSID(mac, hashing: .anonymized(salt: otherSalt, iterations: 1000)), pbkdf2Vector)
        AssertNotEqual(WifiInfoLogic.hashBSSID(mac, hashing: .anonymized(salt: salt64, iterations: 900)), pbkdf2Vector)
    }

    // Apple drops leading zeros per octet, Android writes two digits lowercase; one access point must hash once
    func testNormalizeBssidGivesTheAndroidForm() {
        AssertEqual(WifiInfoLogic.normalizeBSSID("a:b:c:d:e:f"), "0a:0b:0c:0d:0e:0f")
        AssertEqual(WifiInfoLogic.normalizeBSSID("AA:Bb:0C:d:E:f"), "aa:bb:0c:0d:0e:0f")
        AssertEqual(WifiInfoLogic.normalizeBSSID(mac), mac)
    }

    // Apple's short form and Android's full form of the same access point produce the same row hash
    func testAppleAndAndroidFormsOfOneAccessPointGiveTheSameRow() {
        AssertEqual(WifiInfoLogic.row(timestampMs: 5, bssid: "a:b:c:d:e:f", hashing: anon),
                    WifiInfoLogic.row(timestampMs: 5, bssid: "0A:0B:0C:0D:0E:0F", hashing: anon))
    }

    // text that is not a MAC must not be hashed into a row that looks real
    func testBadBssidWritesNoRow() {
        for bad in ["", "aa:bb:cc:dd:ee", "aa:bb:cc:dd:ee:ff:00", "aa:bb:cc:dd:ee:gg", "aabbccddeeff", "aaa:bb:cc:dd:ee:ff", "aa::cc:dd:ee:ff"] {
            AssertNil(WifiInfoLogic.normalizeBSSID(bad), bad)
            AssertNil(WifiInfoLogic.row(timestampMs: 1, bssid: bad, hashing: .plain), bad)
        }
    }

    // use_anonymized_hashing picks the mode (Android default true)
    func testHashingModeFollowsTheSetting() {
        let params = WifiHashParameters(salt: salt64, iterations: 1000)
        AssertEqual(WifiInfoLogic.hashing(useAnonymizedHashing: true, parameters: params), anon)
        AssertEqual(WifiInfoLogic.hashing(useAnonymizedHashing: false, parameters: params), .plain)
    }

    // MARK: shouldSample

    private func sample(_ trigger: WifiSampleTrigger, sinceLastSeconds: Double?, frequency: Int) -> Bool {
        let now: Int64 = 1_700_000_000_000
        return WifiInfoLogic.shouldSample(trigger: trigger, lastSampleMs: sinceLastSeconds.map { now - Int64($0 * 1000) }, nowMs: now, frequencySeconds: frequency)
    }

    // the very first sample must not wait for any interval, whatever woke us
    func testFirstSampleIsAlwaysDue() {
        for t in [WifiSampleTrigger.timer, .wifiChanged, .foreground] {
            AssertTrue(sample(t, sinceLastSeconds: nil, frequency: 300))
        }
    }

    // timer cadence is the study's wifi_log_frequency_seconds
    func testTimerWaitsForTheFrequency() {
        AssertFalse(sample(.timer, sinceLastSeconds: 299.9, frequency: 300))
        AssertTrue(sample(.timer, sinceLastSeconds: 300, frequency: 300))
        AssertTrue(sample(.timer, sinceLastSeconds: 1000, frequency: 300))
    }

    // Android floors the frequency at 10 s; zero or negative from the server must not mean "every tick"
    func testFrequencyBelowTenSecondsIsClampedToTen() {
        AssertFalse(sample(.timer, sinceLastSeconds: 9.9, frequency: 1))
        AssertTrue(sample(.timer, sinceLastSeconds: 10, frequency: 1))
        AssertFalse(sample(.timer, sinceLastSeconds: 5, frequency: 0))
        AssertFalse(sample(.timer, sinceLastSeconds: 5, frequency: -30))
        AssertTrue(sample(.timer, sinceLastSeconds: 10, frequency: -30))
    }

    // a Wi-Fi change samples early, but flapping Wi-Fi must not write more than one row per 10 s
    func testWifiChangeSamplesEarlyOnlyAfterTenSeconds() {
        AssertFalse(sample(.wifiChanged, sinceLastSeconds: 9.9, frequency: 300))
        AssertTrue(sample(.wifiChanged, sinceLastSeconds: 10, frequency: 300))
        AssertTrue(sample(.wifiChanged, sinceLastSeconds: 60, frequency: 300))
    }

    // coming to the foreground follows the same 10 s guard as a Wi-Fi change
    func testForegroundSamplesEarlyOnlyAfterTenSeconds() {
        AssertFalse(sample(.foreground, sinceLastSeconds: 3, frequency: 300))
        AssertTrue(sample(.foreground, sinceLastSeconds: 10, frequency: 300))
    }

    // a clock set back must not stall sampling until the clock catches up
    func testClockSetBackCountsAsDue() {
        AssertTrue(sample(.timer, sinceLastSeconds: -3600, frequency: 300))
        AssertTrue(sample(.wifiChanged, sinceLastSeconds: -1, frequency: 300))
    }

    // MARK: collectionEnabled (D8: off until the settings came from the server)

    // wifi off, or hashing setting never received, must keep the feature off; only both together turn it on
    func testCollectionNeedsWifiOnAndSettingsReceived() {
        AssertFalse(WifiInfoLogic.collectionEnabled(wifiSetting: false, hashingSettingPulled: false))
        AssertFalse(WifiInfoLogic.collectionEnabled(wifiSetting: false, hashingSettingPulled: true))
        AssertFalse(WifiInfoLogic.collectionEnabled(wifiSetting: true, hashingSettingPulled: false))
        AssertTrue(WifiInfoLogic.collectionEnabled(wifiSetting: true, hashingSettingPulled: true))
    }

    // MARK: install parameters

    // first use creates a 64 byte salt and 900...1100 iterations from the given random source, stored base64 by the app
    func testMakeHashParametersUsesTheRandomSource() {
        var asked: [Int] = []
        let p = WifiInfoLogic.makeHashParameters { n in asked.append(n); return n == 64 ? salt64 : [0, 0, 0, 7] }
        AssertEqual(p.salt, salt64)
        AssertEqual(p.iterations, 1100 - 7)
        AssertEqual(asked, [64, 4])
    }

    // the iteration count stays inside Android's range at both ends of the random value
    func testIterationsStayInRange() {
        for bytes: [UInt8] in [[0, 0, 0, 0], [0, 0, 0, 199], [0, 0, 0, 200], [255, 255, 255, 255]] {
            let p = WifiInfoLogic.makeHashParameters { n in n == 64 ? salt64 : bytes }
            AssertTrue(WifiInfoLogic.iterationRange.contains(p.iterations), "\(bytes) gave \(p.iterations)")
        }
        AssertEqual(WifiInfoLogic.makeHashParameters { n in n == 64 ? salt64 : [0, 0, 0, 0] }.iterations, 1100)
        AssertEqual(WifiInfoLogic.makeHashParameters { n in n == 64 ? salt64 : [0, 0, 0, 199] }.iterations, 901)
    }

    // stored salt and iterations come back exactly; damaged or missing values give nil so new ones are made
    func testStoredParametersRoundTripAndRejectDamage() {
        let p = WifiHashParameters(salt: salt64, iterations: 1000)
        AssertEqual(WifiHashParameters(saltBase64: p.saltBase64, iterations: 1000), p)
        AssertNil(WifiHashParameters(saltBase64: nil, iterations: 1000))
        AssertNil(WifiHashParameters(saltBase64: p.saltBase64, iterations: nil))
        AssertNil(WifiHashParameters(saltBase64: p.saltBase64, iterations: 0))
        AssertNil(WifiHashParameters(saltBase64: "not base64!", iterations: 1000))
        AssertNil(WifiHashParameters(saltBase64: Data([1, 2, 3]).base64EncodedString(), iterations: 1000))
    }
}

// MARK: - settings: use_anonymized_hashing and "received from the server"

class WifiSettingsTests: UnbufferedTestCase {

    // registration carrying the key counts as received
    func testRegistrationPayloadWithKeyIsReceived() {
        AssertEqual(settingsFrom(["wifi": true, "use_anonymized_hashing": true]).useAnonymizedHashing, true)
        AssertEqual(settingsFrom(["wifi": true, "use_anonymized_hashing": false]).useAnonymizedHashing, false)
    }

    // no key means "never received": the feature stays off, no default of true
    func testPayloadWithoutKeyIsNotReceived() {
        AssertNil(settingsFrom(["wifi": true]).useAnonymizedHashing)
    }

    // the pull payload (JustStudySettings, unprefixed keys) maps the key the same way
    func testPullPayloadMapsTheKey() {
        AssertEqual(Mapper<JustStudySettings>().map(JSON: ["use_anonymized_hashing": false])!.useAnonymizedHashing, false)
        AssertNil(Mapper<JustStudySettings>().map(JSON: ["wifi": true])!.useAnonymizedHashing)
    }

    // a study stored by an older app version has no key; after load and save it must still read "not received"
    func testStoredStudyFromBeforeThisVersionIsNotReceived() {
        let old = Study(patientPhone: "5550100", patientId: "abc123", studySettings: settingsFrom(["wifi": true]), apiUrl: "https://example.invalid")
        let json = Mapper<Study>().toJSON(old)
        AssertFalse(String(describing: json).contains("use_anonymized_hashing"), "nil value must not be written")
        let back = Mapper<Study>().map(JSON: json)!
        AssertNil(back.studySettings?.useAnonymizedHashing)
        AssertTrue(back.studySettings?.wifi == true)
        let again = Mapper<Study>().map(JSON: Mapper<Study>().toJSON(back))!
        AssertNil(again.studySettings?.useAnonymizedHashing)
    }

    // a received value survives the Couchbase round trip, false included
    func testReceivedValueSurvivesStoreAndLoad() {
        for value in [true, false] {
            let s = Study(patientPhone: "5550100", patientId: "abc123", studySettings: settingsFrom(["use_anonymized_hashing": value]), apiUrl: "https://example.invalid")
            let back = Mapper<Study>().map(JSON: Mapper<Study>().toJSON(s))!
            AssertEqual(back.studySettings?.useAnonymizedHashing, value)
        }
    }

    // the apply step: only a pull that carries the key changes the stored value, a missing key never erases it
    func testMergeAppliesOnlyPulledValues() {
        AssertEqual(WifiInfoLogic.mergedHashingSetting(current: nil, pulled: true), true)
        AssertEqual(WifiInfoLogic.mergedHashingSetting(current: true, pulled: false), false)
        AssertEqual(WifiInfoLogic.mergedHashingSetting(current: false, pulled: nil), false)
        AssertNil(WifiInfoLogic.mergedHashingSetting(current: nil, pulled: nil))
    }
}
