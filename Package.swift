// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Bufer",
    platforms: [.macOS(.v14)],
    targets: [
        // History storage and text logic without AppKit, so BuferCoreTests can check it.
        .target(
            name: "BuferCore",
            path: "Sources/BuferCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Bufer",
            dependencies: ["BuferCore"],
            path: "Sources/Bufer"
        ),
        // `swift run BuferCoreTests` — works with Command Line Tools only (no XCTest needed).
        // Uses a temporary folder of its own; never touches the real history.
        .executableTarget(
            name: "BuferCoreTests",
            dependencies: ["BuferCore"],
            path: "Sources/BuferCoreTests"
        ),
    ]
)
