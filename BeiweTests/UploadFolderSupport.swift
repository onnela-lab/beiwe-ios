import Foundation
import XCTest
@testable import Beiwe2

// P5 layer 2: shared pieces of the "every data file reaches uploaddata/" tests.
// currentdata/ and uploaddata/ are fixed to the host app's Application Support (no scratch-folder seam), so every
// test clears them first and works with the simulator's real folders.

enum UploadFolders {
    static let patient = "p6stress"  // patientId of the StressStudy seed

    static var current: URL { DataStorageManager.currentDataDirectory() }
    static var upload: URL { DataStorageManager.uploadDataDirectory() }
    static var temp: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }

    /// Names in a folder, sorted, one level (the app never nests files there).
    static func names(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    /// Audio temp files of the seed patient (the temp dir is shared with the system: touch only our own).
    static func tempNames() -> [String] { names(temp).filter { $0.hasPrefix(patient + "_") } }

    /// `<patient>_<stream>[_<survey id>]_<ms>.<ext>`: a name of exactly this stream, ms is 13 digits.
    static func nameRegex(stream: String, surveyId: String? = nil, ext: String) -> String {
        let middle = surveyId.map { "\(stream)_\($0)" } ?? stream
        return "^\(NSRegularExpression.escapedPattern(for: patient))_\(NSRegularExpression.escapedPattern(for: middle))_[0-9]{13}\\.\(ext)$"
    }

    static func matches(_ name: String, stream: String, surveyId: String? = nil, ext: String = "csv") -> Bool {
        name.range(of: nameRegex(stream: stream, surveyId: surveyId, ext: ext), options: .regularExpression) != nil
    }

    /// Files of this stream in a folder (other streams, e.g. a logged ios_log row, are ignored).
    static func files(_ dir: URL, stream: String, surveyId: String? = nil, ext: String = "csv") -> [String] {
        names(dir).filter { matches($0, stream: stream, surveyId: surveyId, ext: ext) }
    }

    static func clearAll() {
        for dir in [current, upload] {
            for name in names(dir) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        }
        for name in tempNames() { try? FileManager.default.removeItem(at: temp.appendingPathComponent(name)) }
    }
}

/// Test RSA key pair (BeiweTests/Fixtures/test_rsa_key.json, from the package's encryption vectors). The seed study
/// carries another public key, so `seed` swaps it in: the files the app writes then decrypt in the test.
enum UploadRsa {
    private struct Pair: Decodable { let public_key_base64: String; let private_key_pkcs1_der_base64: String }

    private static let pair: Pair = {
        guard let url = Bundle(for: UploadFolderSanityTests.self).url(forResource: "test_rsa_key", withExtension: "json",
                                                                       subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url),
              let pair = try? JSONDecoder().decode(Pair.self, from: data) else {
            fatalError("test_rsa_key.json missing from the BeiweTests bundle")
        }
        return pair
    }()

    static var publicKeyBase64: String { pair.public_key_base64 }

    static let privateKey: SecKey = {
        let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        return SecKeyCreateWithData(Data(base64Encoded: pair.private_key_pkcs1_der_base64)! as CFData, attrs as CFDictionary, nil)!
    }()
}

enum UploadStudy {
    /// Seed study with the test key, `dataStorageManagerInit` called (createStore / createEncryptedFile need it),
    /// no ios_log store, empty left-behind list, both data folders and the audio temp files cleared.
    @discardableResult
    static func seed(activeKeys: [String] = []) -> Study {
        let study = StressStudy.seed(activeKeys: activeKeys)
        study.studySettings?.clientPublicKey = UploadRsa.publicKeyBase64
        StudyManager.sharedInstance.setApiCredentials()  // imports the key the writers encrypt with
        DataStorageManager.sharedInstance.dataStorageManagerInit()
        AppEventManager.sharedInstance.dataStorage = nil  // a store left by an earlier test would write ios_log rows
        LEFT_BEHIND_FILES_LOCK.lock(); LEFT_BEHIND_FILES.removeAll(); LEFT_BEHIND_FILES_LOCK.unlock()
        DataStorageManager.sharedInstance.ensureDirectoriesExist()
        UploadFolders.clearAll()
        return study
    }

    static func cleanUp() {
        AppEventManager.sharedInstance.dataStorage = nil
        UploadFolders.clearAll()
    }
}

/// Decrypts a data file the way the backend does (BackendDecryptor.swift, a copy of the package test helper).
func decryptedText(_ url: URL, file: StaticString = #filePath, line: UInt = #line) -> String? {
    do {
        let plain = try backendDecryptFile(try Data(contentsOf: url), privateKey: UploadRsa.privateKey)
        return String(data: plain, encoding: .utf8)
    } catch {
        XCTFail("backend decrypt failed for \(url.lastPathComponent): \(error)", file: file, line: line)
        return nil
    }
}

class UploadFolderTestCase: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    override func tearDown() {
        UploadStudy.cleanUp()
        super.tearDown()
    }

    /// Exactly one file of the stream is in `uploaddata/`, none of the stream in `currentdata/` or the temp dir.
    /// Returns the name in `uploaddata/`.
    @discardableResult
    func assertLanded(stream: String, surveyId: String? = nil, ext: String = "csv",
                      file: StaticString = #filePath, line: UInt = #line) -> String? {
        let uploaded = UploadFolders.files(UploadFolders.upload, stream: stream, surveyId: surveyId, ext: ext)
        XCTAssertEqual(uploaded.count, 1, "uploaddata/ holds \(UploadFolders.names(UploadFolders.upload))", file: file, line: line)
        XCTAssertEqual(UploadFolders.files(UploadFolders.current, stream: stream, surveyId: surveyId, ext: ext), [],
                       "left in currentdata/", file: file, line: line)
        XCTAssertEqual(UploadFolders.tempNames().filter { $0.hasSuffix("." + ext) && $0.contains(stream) }, [],
                       "left in the temp dir", file: file, line: line)
        return uploaded.first
    }

    /// Decrypted CSV lines of a file in `uploaddata/`: the header first, then the rows.
    func csvLines(_ name: String, file: StaticString = #filePath, line: UInt = #line) -> [String] {
        let text = decryptedText(UploadFolders.upload.appendingPathComponent(name), file: file, line: line) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }
}

/// One sanity test of the helper itself: folders clear, name check strict, decrypt round trip through a real store.
final class UploadFolderSanityTests: UploadFolderTestCase {
    func testSeedClearsFoldersAndAStoreFileRoundTrips() throws {
        let junk = UploadFolders.current.appendingPathComponent("stale.csv")
        UploadStudy.seed()
        FileManager.default.createFile(atPath: junk.path, contents: Data("x".utf8))
        UploadStudy.seed()  // clears again
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [])
        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [])

        let store = DataStorageManager.sharedInstance.createStore("proximity", headers: ["timestamp", "event"])
        store.store(["1", "NearUser"])
        store.reset()
        let name = try XCTUnwrap(assertLanded(stream: "proximity"))
        XCTAssertEqual(csvLines(name), ["timestamp,event", "1,NearUser"])
    }

    func testNameCheckIsStrict() {
        let ok = "p6stress_accel_1765300000000.csv"
        XCTAssertTrue(UploadFolders.matches(ok, stream: "accel"))
        XCTAssertFalse(UploadFolders.matches("p6stress_accel_176530000000.csv", stream: "accel"), "12 digits")
        XCTAssertFalse(UploadFolders.matches("p6stress_gyro_1765300000000.csv", stream: "accel"))
        XCTAssertFalse(UploadFolders.matches(ok, stream: "accel", ext: "mp4"))
        XCTAssertTrue(UploadFolders.matches("p6stress_surveyAnswers_abc123_1765300000000.csv", stream: "surveyAnswers", surveyId: "abc123"))
    }
}
