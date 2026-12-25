// swift-tools-version: 6.2
import PackageDescription

// A local preview replaces the application targets entirely. CI cannot request it,
// and the regular target never sees the synthetic data or preview capture code.
let environment = Context.environment
let preview = environment["SPRINT_MOCKS"] == "1"
    && environment["CI"] == nil && environment["GITHUB_ACTIONS"] == nil
let previewFlags: [SwiftSetting] = [.define("SPRINT_MOCKS", .when(configuration: .debug))]

let package = Package(
    name: "Sprint",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../RyokuDesign")],
    targets: preview ? [
        .executableTarget(
            name: "SprintPreview", dependencies: ["RyokuDesign"], path: "Sources/Sprint",
            exclude: ["Engine.swift", "Updates.swift"], swiftSettings: previewFlags),
        .testTarget(name: "PreviewTests", dependencies: ["SprintPreview"], swiftSettings: previewFlags),
    ] : [
        .executableTarget(name: "Sprint", dependencies: ["RyokuDesign"], exclude: ["Mocks"]),
        .executableTarget(name: "SprintInstaller"),
        .testTarget(name: "SprintTests", dependencies: ["Sprint"]),
    ],
    swiftLanguageModes: [.v5]
)
