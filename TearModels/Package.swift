// swift-tools-version: 6.2
import PackageDescription

// Tear model tests for DogearCore, served as a tear host binary: scripts/tear.sh.
// Kept out of Core so DogearCore stays dependency-free. Not named "Tear": SwiftPM would take
// the directory for the tear package itself. TearHost isn't in a tagged release yet, so it
// tracks dev, pinned by Package.resolved.
let package = Package(
    name: "DogearTear",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../Core"),
        .package(url: "https://github.com/anomalyco/tear", branch: "dev"),
    ],
    targets: [
        .executableTarget(
            name: "dogear-tear",
            dependencies: [
                .product(name: "DogearCore", package: "Core"),
                .product(name: "TearHost", package: "tear"),
            ]
        ),
    ]
)
