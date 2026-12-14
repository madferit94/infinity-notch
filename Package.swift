// swift-tools-version:5.10
// Infinity Notch — macOS notch-resident personal memory harness.
// Builds with Command Line Tools only (no Xcode): `scripts/build.sh`, `scripts/test.sh`, `scripts/bundle-app.sh`.
import PackageDescription

let package = Package(
    name: "InfinityNotch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "InfinityNotch", targets: ["InfinityNotchApp"]),
        .executable(name: "inotch", targets: ["inotch"]),
        .library(name: "InfinityCore", targets: ["InfinityCore"]),
    ],
    targets: [
        // UI-independent core: event model, policy gate, SQLite store, snap transaction, publisher.
        .target(name: "InfinityCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        // Hook receiver CLI (ingest) + diagnostics. Not installed into any agent by this build.
        .executableTarget(name: "inotch", dependencies: ["InfinityCore"]),
        // Notch-resident AppKit/SwiftUI app.
        .executableTarget(name: "InfinityNotchApp", dependencies: ["InfinityCore"], resources: [.copy("GraphView")]),
        .testTarget(name: "InfinityCoreTests", dependencies: ["InfinityCore"], resources: [.copy("Fixtures")]),
    ]
)
