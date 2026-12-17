// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Pull",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Pull", targets: ["Pull"])],
    targets: [
        .executableTarget(name: "Pull", path: "Sources/WindowIsle", resources: [.process("Localization")]),
        .testTarget(name: "PullTests", dependencies: ["Pull"], path: "Tests/WindowIsleTests")
    ]
)
