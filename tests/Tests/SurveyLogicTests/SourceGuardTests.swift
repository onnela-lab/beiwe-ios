import Foundation
import XCTest

// Guards over the app's source text (Beiwe/), not its behavior.

private let bannedRawPointer = "Unsafe" + "MutableRawPointer"  // split so this file never matches a repo grep

class SourceGuardTests: XCTestCase {
    // mBD16: hand-allocated raw buffers were freed with the wrong call; the app uses Data / [UInt8] instead (mA98)
    func testAppSourceHasNoUnsafeMutableRawPointer() {
        let sources = Fixtures.appSources
        AssertTrue(sources.count > 50, "app sources not found: \(sources.count) files")
        let hits = sources.filter { $0.text.contains(bannedRawPointer) }.map(\.path)
        AssertEqual(hits, [])
    }
}
