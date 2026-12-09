import CommonCrypto
import Foundation
import Security

/// Read access to the app's data files for tests of what the app writes (simulator only).
/// Simulator processes are not sandboxed from each other, so the runner can open the app's data container; on a phone
/// it cannot, and those tests skip.
enum AppFiles {
    static let bundleId = "harvard.lab.onnela.beiwe.ios"  // Debug2, the app the Beiwe2 scheme builds

    enum Folder: String {
        case current = "Library/Application Support/currentdata"  // DataStorageManager.currentDataDirectory
        case upload = "Library/Application Support/uploaddata"
        case tmp = "tmp"  // NSTemporaryDirectory: audio recordings before Save
    }

    /// The app's data container: the sibling of the runner's own container whose metadata names the app
    /// (newest if a reinstall left several).
    static func container() -> URL? {
        let parent = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return dirs.filter { metadataIdentifier($0) == bundleId }.max { modified($0) < modified($1) }
    }

    static func url(_ folder: Folder) -> URL? {
        container()?.appendingPathComponent(folder.rawValue)
    }

    /// File names in a folder, sorted; [] if the folder is missing.
    static func names(_ folder: Folder) -> [String] {
        guard let dir = url(folder) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    /// Data files of one stream (`<patientId>_<stream>_<ms>.<ext>`) created at or after `sinceMs`: a test's own files,
    /// not those earlier tests left in the shared container.
    static func streamFiles(_ folder: Folder, stream: String, sinceMs: Int64) -> [String] {
        names(folder).filter { name in
            guard name.contains("_\(stream)_") else { return false }
            let stem = (name as NSString).deletingPathExtension
            return (Int64(stem.components(separatedBy: "_").last ?? "") ?? 0) >= sinceMs
        }
    }

    /// Plain lines of an encrypted data file (DataStorage format): line 1 = RSA (no padding) of the base64url AES key,
    /// then `base64url(iv):base64url(AES-128-CBC)` per line. Uses the UI-test-only private key fixture.
    static func decryptedLines(_ folder: Folder, _ name: String) -> [String]? {
        guard let dir = url(folder), let text = try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
        else { return nil }
        let lines = text.split(separator: "\n").map(String.init)
        guard let keyLine = lines.first, let aesKey = rsaDecryptKey(keyLine) else { return nil }
        return lines.dropFirst().compactMap { line in
            let parts = line.split(separator: ":").map(String.init)
            guard parts.count == 2, let iv = base64URLDecode(parts[0]), let body = base64URLDecode(parts[1]) else { return nil }
            return aesDecrypt(body, key: aesKey, iv: iv).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    /// Plain bytes of an encrypted audio upload file: line 1 = RSA key line, then one unterminated
    /// `base64url(iv):base64url(AES-128-CBC of the whole recording)`. nil if any step fails.
    static func decryptedAudio(_ folder: Folder, _ name: String) -> Data? {
        guard let dir = url(folder), let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        return decryptAudio(fileData: data)
    }

    static func decryptAudio(fileData: Data) -> Data? {
        guard let newline = fileData.firstIndex(of: 0x0A),
              let keyLine = String(data: fileData[..<newline], encoding: .ascii),
              let body = String(data: fileData[fileData.index(after: newline)...], encoding: .ascii),
              let aesKey = rsaDecryptKey(keyLine) else { return nil }
        let parts = body.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, let iv = base64URLDecode(parts[0]), let cipher = base64URLDecode(parts[1]) else { return nil }
        return aesDecrypt(cipher, key: aesKey, iv: iv)
    }

    static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

/// Push notifications on the simulator through uij's broker (the runner cannot call simctl itself): writes <n>.apns
/// into BEIWE_PUSH_DIR, uij sends it with `simctl push` and answers <n>.ack ("rc=N").
enum SimPushNotification {
    static var available: Bool { ProcessInfo.processInfo.environment["BEIWE_PUSH_DIR"] != nil }
    private static var sent = 0

    /// Returns the broker's ack ("rc=0" = simctl accepted it), or nil without a broker or after `timeout`.
    static func send(_ payload: [String: Any], timeout: TimeInterval = 20) -> String? {
        guard let path = ProcessInfo.processInfo.environment["BEIWE_PUSH_DIR"] else { return nil }
        let dir = URL(fileURLWithPath: path)
        sent += 1
        let stem = "\(AppFiles.nowMs())-\(sent)"
        let partial = dir.appendingPathComponent(stem + ".partial")
        guard let data = try? JSONSerialization.data(withJSONObject: payload), (try? data.write(to: partial)) != nil,
              (try? FileManager.default.moveItem(at: partial, to: dir.appendingPathComponent(stem + ".apns"))) != nil
        else { return nil }
        let ack = dir.appendingPathComponent(stem + ".ack")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let text = try? String(contentsOf: ack, encoding: .utf8) {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            usleep(250_000)
        }
        return nil
    }
}

private func metadataIdentifier(_ dir: URL) -> String? {
    let plist = dir.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
    return NSDictionary(contentsOf: plist)?["MCMMetadataIdentifier"] as? String
}

private func modified(_ url: URL) -> Date {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
}

private func base64URLDecode(_ s: String) -> Data? {
    var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    b += String(repeating: "=", count: (4 - b.count % 4) % 4)
    return Data(base64Encoded: b)
}

private let testPrivateKey: SecKey? = {
    guard let der = Data(base64Encoded: Fixtures.uitestOnlyPrivateKeyBase64) else { return nil }
    let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
    return SecKeyCreateWithData(der as CFData, attrs as CFDictionary, nil)
}()

private func rsaDecryptKey(_ line: String) -> Data? {
    guard let key = testPrivateKey, let cipher = base64URLDecode(line),
          let raw = SecKeyCreateDecryptedData(key, .rsaEncryptionRaw, cipher as CFData, nil) as Data? else { return nil }
    // no padding: the plaintext (base64url of the AES key) sits right-aligned behind zero bytes
    let plain = raw.drop { $0 == 0 }
    return String(data: plain, encoding: .utf8).flatMap(base64URLDecode)
}

private func aesDecrypt(_ data: Data, key: Data, iv: Data) -> Data? {
    var out = Data(count: data.count + kCCBlockSizeAES128)
    let outCapacity = out.count
    var moved = 0
    let status = out.withUnsafeMutableBytes { o in
        data.withUnsafeBytes { d in
            key.withUnsafeBytes { k in
                iv.withUnsafeBytes { v in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            k.baseAddress, key.count, v.baseAddress, d.baseAddress, data.count,
                            o.baseAddress, outCapacity, &moved)
                }
            }
        }
    }
    guard status == kCCSuccess else { return nil }
    return out.prefix(moved)
}
