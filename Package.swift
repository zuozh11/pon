// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WindowIsle",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "WindowIsle", targets: ["WindowIsle"])],
    targets: [
        .executableTarget(name: "WindowIsle", resources: [.process("Localization")]),
        .testTarget(name: "WindowIsleTests", dependencies: ["WindowIsle"])
    ]
)
