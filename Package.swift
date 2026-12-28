// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StayWired",
    platforms: [.macOS("14.4")],
    targets: [
        .target(name: "StayWiredCore"),
        .executableTarget(name: "StayWired", dependencies: ["StayWiredCore"]),
        .testTarget(name: "StayWiredCoreTests", dependencies: ["StayWiredCore"]),
    ],
    swiftLanguageModes: [.v5]
)
