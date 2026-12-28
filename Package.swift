// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AudioSwitch",
    platforms: [.macOS("14.4")],
    targets: [
        .target(name: "AudioSwitchCore"),
        .executableTarget(name: "AudioSwitch", dependencies: ["AudioSwitchCore"]),
        .testTarget(name: "AudioSwitchCoreTests", dependencies: ["AudioSwitchCore"]),
    ],
    swiftLanguageModes: [.v5]
)
