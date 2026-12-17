// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Only the packaged release has an embedded framework and an update feed.
let updates = ProcessInfo.processInfo.environment["PULL_PACKAGE_UPDATES"] == "1"
let package = Package(
    name: "Pull",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Pull", targets: ["Pull"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")],
    targets: [
        .executableTarget(
            name: "Pull",
            dependencies: updates ? [.product(name: "Sparkle", package: "Sparkle")] : [],
            path: "Sources/WindowIsle",
            resources: [.process("Localization")],
            swiftSettings: updates ? [.define("PULL_UPDATES")] : [],
            linkerSettings: updates ? [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])] : []
        ),
        .testTarget(name: "PullTests", dependencies: ["Pull"], path: "Tests/WindowIsleTests")
    ]
)
