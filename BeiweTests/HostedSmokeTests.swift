import ObjectMapper
import XCTest
@testable import Beiwe2

/// Phase A of P6: proves the bundle is hosted in the Beiwe2 app (real singletons reachable) and that the
/// run is under Thread Sanitizer. Stress tests for the survey / timer / notification paths come in phase B.
final class HostedSmokeTests: XCTestCase {
    func testHostedInAppAndSingletonsReachable() {
        XCTAssertNotNil(Bundle.main.bundleIdentifier)
        XCTAssertTrue(Bundle.main.bundlePath.hasSuffix("Beiwe2.app"), "tests must run inside the app: \(Bundle.main.bundlePath)")
        _ = StudyManager.sharedInstance
    }

    /// The TSan runtime is only loaded when the run was started with -enableThreadSanitizer YES.
    func testThreadSanitizerRuntimeLoaded() {
        let loaded = (0..<_dyld_image_count()).contains { i in
            _dyld_get_image_name(i).map { String(cString: $0).contains("libclang_rt.tsan") } ?? false
        }
        XCTAssertTrue(loaded, "run without -enableThreadSanitizer YES")
    }
}

/// BS1 / mBD22: `Recline.queryAll` returned every document twice, so `purgeStudies` (leaveStudy, the consent
/// discard button) purged each study twice and died on the nil document in `_purge`.
final class ReclineQueryTests: XCTestCase {
    private func ids(_ studies: [Study]) -> [String] { studies.compactMap { $0.patientId }.sorted() }

    /// Fresh database holding studies named p6stress and second (the seed fixture plus one copy).
    private func seedTwoStudies() {
        _ = StressStudy.seed()
        let second = Mapper<Study>().map(JSONString: StressStudy.json(uploadDue: false)
            .replacingOccurrences(of: "p6stress", with: "second"))!
        Recline.shared.save(second)
    }

    func testQueryAllReturnsEachDocumentOnce_BS1() {
        seedTwoStudies()
        let studies: [Study] = Recline.shared.queryAll()
        XCTAssertEqual(ids(studies), ["p6stress", "second"], "each stored document once, not twice")
    }

    func testPurgeStudiesAndSecondPurgeDoNotCrash_BS1() {
        seedTwoStudies()
        StudyManager.sharedInstance.purgeStudies()
        XCTAssertEqual((Recline.shared.queryAll() as [Study]).count, 0, "purgeStudies left a study behind")
        StudyManager.sharedInstance.purgeStudies()  // nothing stored: no-op
    }

    func testPurgeOfAnAlreadyPurgedDocumentSkipsAndKeepsTheOthers_BS1() {
        seedTwoStudies()
        let studies: [Study] = Recline.shared.queryAll()
        guard let first = studies.first(where: { $0.patientId == "p6stress" }) else { return XCTFail("seed study missing") }
        Recline.shared.purge(first)
        Recline.shared.purge(first)  // document is gone: skipped, no crash
        XCTAssertEqual(ids(Recline.shared.queryAll() as [Study]), ["second"], "purge touched another document")
        StudyManager.sharedInstance.purgeStudies()
    }
}
