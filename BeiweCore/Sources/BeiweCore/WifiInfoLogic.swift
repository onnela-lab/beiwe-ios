import CommonCrypto
import Foundation

/// Why a Wi-Fi sample is being considered; the app wires the triggers, this file holds the rule.
public enum WifiSampleTrigger {
    case timer
    case wifiChanged
    case foreground
}

/// How the BSSID is turned into the "hashed MAC" column; mirrors Android EncryptionEngine.hashMAC.
public enum WifiHashing: Equatable {
    /// PBKDF2-HMAC-SHA256, 64 byte key, base64; salt and iterations are per install (use_anonymized_hashing true).
    case anonymized(salt: [UInt8], iterations: Int)
    /// SHA-256 of the UTF-8 string, base64 (use_anonymized_hashing false).
    case plain
}

/// Per-install PBKDF2 inputs; created once on first use and kept (UserDefaults, base64 salt) so one access point
/// hashes the same way for the life of the install. The backend does not know them, so hashes are not comparable across installs.
public struct WifiHashParameters: Equatable {
    public let salt: [UInt8]
    public let iterations: Int

    public init(salt: [UInt8], iterations: Int) {
        self.salt = salt
        self.iterations = iterations
    }

    /// Rebuild from stored values; nil when either is missing or damaged, so the caller creates new ones.
    public init?(saltBase64: String?, iterations: Int?) {
        guard let saltBase64 = saltBase64, let data = Data(base64Encoded: saltBase64), data.count == WifiInfoLogic.saltLength,
              let iterations = iterations, WifiInfoLogic.iterationRange.contains(iterations) else { return nil }
        self.init(salt: [UInt8](data), iterations: iterations)
    }

    public var saltBase64: String { Data(salt).base64EncodedString() }
}

/// The connected-network Wi-Fi stream (file word wifiLog, backend data stream WIFI). Android logs every visible access
/// point; iOS can only read the connected one, and has neither frequency nor RSSI, so those columns stay empty.
public enum WifiInfoLogic {
    /// Backend chunk header is `timestamp,UTC time,hashed MAC,frequency,RSSI`; the backend adds `UTC time` itself, and unlike
    /// Android (timestamp taken from the file name) iOS must write the timestamp in every row because fix_wifi_csv runs for Android only.
    public static let wifiCsvHeaders = ["timestamp", "hashed MAC", "frequency", "RSSI"]

    public static let saltLength = 64
    public static let iterationRange = 900...1100
    /// Android passes 512 to BouncyCastle, which counts bits: 64 bytes of derived key.
    static let derivedKeyLength = 64

    public static let defaultFrequencySeconds = 300
    public static let minimumFrequencySeconds = 10

    /// The feature runs only when the study asks for wifi AND this app version has received the device settings
    /// (hashing choice included) from the server; a missing value never means "on by default".
    public static func collectionEnabled(wifiSetting: Bool, hashingSettingPulled: Bool) -> Bool {
        return wifiSetting && hashingSettingPulled
    }

    /// Value to store after a settings pull: the pulled value when it carried the key, else what was stored (nil stays nil).
    public static func mergedHashingSetting(current: Bool?, pulled: Bool?) -> Bool? {
        return pulled ?? current
    }

    public static func hashing(useAnonymizedHashing: Bool, parameters: WifiHashParameters) -> WifiHashing {
        return useAnonymizedHashing ? .anonymized(salt: parameters.salt, iterations: parameters.iterations) : .plain
    }

    /// Apple returns the BSSID without leading zeros per octet ("a:b:c:1:2:3"); Android gives "0a:0b:0c:01:02:03" lowercase.
    /// Returns the Android form, or nil when the text is not six hex octets (then no row is written).
    public static func normalizeBSSID(_ bssid: String) -> String? {
        let octets = bssid.split(separator: ":", omittingEmptySubsequences: false)
        guard octets.count == 6 else { return nil }
        var out: [String] = []
        for octet in octets {
            guard (1...2).contains(octet.count), octet.allSatisfy({ $0.isHexDigit }) else { return nil }
            out.append((octet.count == 1 ? "0" : "") + octet.lowercased())
        }
        return out.joined(separator: ":")
    }

    /// Hash of an already normalized BSSID, base64.
    public static func hashBSSID(_ normalized: String, hashing: WifiHashing) -> String {
        let input = Array(normalized.utf8)
        switch hashing {
        case .plain:
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            _ = CC_SHA256(input, CC_LONG(input.count), &digest)
            return Data(digest).base64EncodedString()
        case .anonymized(let salt, let iterations):
            var derived = [UInt8](repeating: 0, count: derivedKeyLength)
            let status = input.withUnsafeBufferPointer { pw in
                pw.withMemoryRebound(to: Int8.self) { pwChars in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pwChars.baseAddress, input.count, salt, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &derived, derived.count)
                }
            }
            precondition(status == Int32(kCCSuccess), "PBKDF2 failed")
            return Data(derived).base64EncodedString()
        }
    }

    /// One wifiLog csv row for the connected network; nil when the BSSID is not usable. Raw BSSID never appears in the row.
    public static func row(timestampMs: Int64, bssid: String, hashing: WifiHashing) -> [String]? {
        guard let normalized = normalizeBSSID(bssid) else { return nil }
        return [String(timestampMs), hashBSSID(normalized, hashing: hashing), "", ""]
    }

    /// Whether to read the connected network now. First sample always; the timer waits the study frequency (never under
    /// 10 s, as Android); a Wi-Fi change or app foreground may sample early but not within 10 s of the last sample.
    /// A clock set back (now before last) counts as due so sampling cannot stall.
    public static func shouldSample(trigger: WifiSampleTrigger, lastSampleMs: Int64?, nowMs: Int64, frequencySeconds: Int) -> Bool {
        guard let last = lastSampleMs, nowMs >= last else { return true }
        let elapsed = nowMs - last
        let minimumMs = Int64(minimumFrequencySeconds) * 1000
        switch trigger {
        case .timer:
            return elapsed >= max(Int64(frequencySeconds), Int64(minimumFrequencySeconds)) * 1000
        case .wifiChanged, .foreground:
            return elapsed >= minimumMs
        }
    }

    /// New per-install inputs from a random source (the app passes SecRandomCopyBytes); salt 64 bytes, iterations 900...1100
    /// like Android (1100 minus a number below 200 gives 901...1100).
    public static func makeHashParameters(randomBytes: (Int) -> [UInt8]) -> WifiHashParameters {
        let salt = randomBytes(saltLength)
        let r = randomBytes(4).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return WifiHashParameters(salt: salt, iterations: iterationRange.upperBound - Int(r % 200))
    }
}

/// Why a sample produced no row; rawValue is the `ios_log` msg start for event `wifi_info_unavailable`.
public enum WifiUnavailableReason: String, Equatable {
    case noPreciseLocation = "no_precise_location"
    /// NEHotspotNetwork.fetchCurrent returns nil for all of: not on Wi-Fi, entitlement missing, simulator; they cannot be told apart.
    case notWifiOrNoEntitlement = "not_wifi_or_no_entitlement"
    case badBssid = "bad_bssid"

    public var logMessage: String {
        switch self {
        case .notWifiOrNoEntitlement: return "\(rawValue) (the API returns nil for both, cannot tell which)"
        default: return rawValue
        }
    }
}

/// What one finished fetch means: a row to store, or the reason there is none.
public enum WifiSampleOutcome: Equatable {
    case row([String])
    case unavailable(WifiUnavailableReason)
}

extension WifiInfoLogic {
    /// A fetch that never calls back must not block sampling for good: after this it no longer counts as outstanding.
    public static let fetchTimeoutSeconds = 10

    /// `bssid` nil = the API returned no network. Without precise location that is the likely cause, so it is named first.
    public static func sampleOutcome(bssid: String?, locationAllowsWifiInfo: Bool, timestampMs: Int64, hashing: WifiHashing) -> WifiSampleOutcome {
        guard let bssid = bssid else { return .unavailable(locationAllowsWifiInfo ? .notWifiOrNoEntitlement : .noPreciseLocation) }
        guard let row = row(timestampMs: timestampMs, bssid: bssid, hashing: hashing) else { return .unavailable(.badBssid) }
        return .row(row)
    }

    /// The reason to write to ios_log now: only when it differs from the last one seen (nil = the last sample worked, or none yet).
    public static func unavailableReasonToLog(current: WifiUnavailableReason?, last: WifiUnavailableReason?) -> WifiUnavailableReason? {
        guard let current = current, current != last else { return nil }
        return current
    }

    /// A fetch started at `startedMs` still blocks the next one; a clock set back (now before start) does not.
    public static func fetchOutstanding(startedMs: Int64?, nowMs: Int64) -> Bool {
        guard let started = startedMs, nowMs >= started else { return false }
        return nowMs - started < Int64(fetchTimeoutSeconds) * 1000
    }

    /// A completion writes and logs only if no pause / finish / newer fetch happened since it started (BD13 family).
    public static func completionIsCurrent(fetchToken: Int, currentToken: Int, collecting: Bool) -> Bool {
        return collecting && fetchToken == currentToken
    }

    /// The location a Wi-Fi read needs: Always or When-In-Use, and precise (not "approximate").
    public static func locationAllowsWifiInfo(authorized: Bool, fullAccuracy: Bool) -> Bool {
        return authorized && fullAccuracy
    }
}
