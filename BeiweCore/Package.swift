// swift-tools-version:5.5
import PackageDescription

// Pure logic shared by the app (local package reference in Beiwe.xcodeproj) and tests/ (path dependency).
// Foundation only: no UIKit, ResearchKit, Couchbase, Pods.
let package = Package(
    name: "BeiweCore",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "BeiweCore", targets: ["BeiweCore"])],
    targets: [.target(name: "BeiweCore")]
)
