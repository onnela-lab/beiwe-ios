import Foundation

/// Keeps the per-install hash inputs in UserDefaults (not the study database): they survive re-registration like the
/// Android prefs, so one access point hashes the same way for the life of the install.
public enum WifiHashParametersStore {
    public static let saltKey = "wifi_hash_salt"
    public static let iterationsKey = "wifi_hash_iterations"

    /// Stored values when intact, else new ones (also stored). A damaged value counts as missing.
    public static func loadOrCreate(defaults: UserDefaults, randomBytes: (Int) -> [UInt8]) -> WifiHashParameters {
        let stored = WifiHashParameters(saltBase64: defaults.string(forKey: saltKey),
                                        iterations: defaults.object(forKey: iterationsKey) as? Int)
        if let stored = stored { return stored }
        let created = WifiInfoLogic.makeHashParameters(randomBytes: randomBytes)
        defaults.set(created.saltBase64, forKey: saltKey)
        defaults.set(created.iterations, forKey: iterationsKey)
        return created
    }
}
