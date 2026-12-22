// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Only the packaged release has an embedded framework and an update feed.
let environment = ProcessInfo.processInfo.environment
let updates = (environment["PON_PACKAGE_UPDATES"] ?? environment["PULL_PACKAGE_UPDATES"]) == "1"
let package = Package(
    name: "Pon",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Pon", targets: ["Pon"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")],
    targets: [
        .target(name: "PonLayout"),
        .executableTarget(
            name: "Pon",
            dependencies: [.target(name: "PonLayout")]
                + (updates ? [.product(name: "Sparkle", package: "Sparkle")] : []),
            resources: [.process("Localization")],
            swiftSettings: updates ? [.define("PON_UPDATES")] : [],
            linkerSettings: updates
                ? [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])] : []
        ),
    ]
)
