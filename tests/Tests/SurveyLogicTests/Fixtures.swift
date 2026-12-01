import Foundation

// a missing or broken fixture should crash the test run loudly, hence the force tries

/// fixtures are shared with the future Kotlin port
func loadFixture(_ name: String) -> Any {
    return try! JSONSerialization.jsonObject(with: fixtureData(name), options: [])  // swiftlint:disable:this force_try
}

private func fixtureData(_ name: String) -> Data {
    let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!
    return try! Data(contentsOf: url)  // swiftlint:disable:this force_try
}

/// Fixtures/*.json by name, so tests never deal with paths (beiwe-app-test-rules.md TR1)
enum Fixtures {
    /// the survey list the backend sends on survey download
    static var surveyDownloadPayload: Any { loadFixture("survey_download_payload") }
    /// BS7 selection table, decoded by RandomizeWithMemoryTests
    static var randomizeWithMemory: Data { fixtureData("randomize_with_memory") }
    /// display-logic scenario families (surveys + answer paths), shared with BeiweUITests: one copy, in its
    /// Fixtures folder, so the UI and unit tests can never drift apart
    static var logicScenarioFamilies: [[String: Any]] {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("BeiweUITests/Fixtures")
        let names = try! FileManager.default.contentsOfDirectory(atPath: folder.path)  // swiftlint:disable:this force_try
            .filter { $0.hasPrefix("logic_") && $0.hasSuffix(".json") }.sorted()
        return names.map {
            let data = try! Data(contentsOf: folder.appendingPathComponent($0))  // swiftlint:disable:this force_try
            return try! JSONSerialization.jsonObject(with: data) as! [String: Any]  // swiftlint:disable:this force_try
        }
    }

    /// test-only RSA key + encryption vectors from tests/scripts/make_encryption_vectors.py, decoded by EncryptionTests
    static var encryptionVectors: Data { fixtureData("encryption_vectors") }

    /// every Swift / ObjC source file of the app (Beiwe/), path relative to the repo root + text, for source guards
    static var appSources: [(path: String, text: String)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()  // SurveyLogicTests
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()  // Tests, tests, repo
        let files = FileManager.default.enumerator(at: root.appendingPathComponent("Beiwe"), includingPropertiesForKeys: nil)!
        return files.compactMap { $0 as? URL }
            .filter { ["swift", "m", "mm", "h"].contains($0.pathExtension) }
            .map { (String($0.path.dropFirst(root.path.count + 1)), try! String(contentsOf: $0, encoding: .utf8)) }  // swiftlint:disable:this force_try
    }
}
