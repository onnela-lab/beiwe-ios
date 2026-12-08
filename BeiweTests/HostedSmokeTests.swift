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
