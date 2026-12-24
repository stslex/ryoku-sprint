// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Sprint",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "Sprint"),
        .executableTarget(name: "SprintInstaller"),
        .testTarget(name: "SprintTests", dependencies: ["Sprint"])
    ],
    swiftLanguageModes: [.v5]
)
