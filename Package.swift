// swift-tools-version: 6.0
import Foundation
import PackageDescription

/// `make core` (or scripts/bundle.sh) builds the Rust core here before SwiftPM links it.
let coreLibraryDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("core/target/release")
    .path

let package = Package(
    name: "sawt",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sawt", targets: ["Sawt"]),
    ],
    dependencies: [
        // Test-only. CLT does not ship a complete Testing.framework.
        .package(url: "https://github.com/apple/swift-testing.git", from: "6.0.0"),
    ],
    targets: [
        .target(name: "SawtKit"),
        // Catalog, downloads, and transcription run in the Rust core; see core/.
        .systemLibrary(name: "CSawt", path: "Sources/CSawt"),
        .executableTarget(
            name: "Sawt",
            dependencies: ["SawtKit", "CSawt"],
            linkerSettings: [
                .unsafeFlags(["-L", coreLibraryDirectory]),
                // What the Rust static library needs from the system.
                .linkedFramework("Accelerate"),
                .linkedFramework("Foundation"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedLibrary("c++"),
                .linkedLibrary("iconv"),
            ]
        ),
        .testTarget(
            name: "SawtKitTests",
            dependencies: [
                "SawtKit",
                .product(name: "Testing", package: "swift-testing"),
            ]
        ),
    ]
)
