import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import Sprint

final class UpdatesTests: XCTestCase {
    private let macOS26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)

    func testVersionOrderingAndCanonicalFormat() throws {
        let older = try XCTUnwrap(UpdateVersion("2.9.9"))
        let newer = try XCTUnwrap(UpdateVersion("2.10.0"))
        XCTAssertLessThan(older, newer)
        XCTAssertLessThan(newer, try XCTUnwrap(UpdateVersion("10.0.0")))
        for value in ["2.0", "02.0.0", "2.0.-1", "2.0.0-rc.1", "2.0.0 ", "２.0.0", "2..0", "999999999999999999999.0.0"] {
            XCTAssertNil(UpdateVersion(value), value)
        }
    }

    func testManifestVerifiesExactBytesWithPinnedKey() throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let otherKey = Curve25519.Signing.PrivateKey()
        let version = try XCTUnwrap(UpdateVersion("2.10.0"))
        let data = try manifest(version.description)
        let signature = try signingKey.signature(for: data)

        let valid = try UpdateManifest.verified(data, signature: signature, key: signingKey.publicKey, release: version)
        XCTAssertTrue(valid.supports(macOS26))
        XCTAssertFalse(valid.supports(OperatingSystemVersion(majorVersion: 25, minorVersion: 9, patchVersion: 9)))

        var edited = data
        edited.append(0x20)
        XCTAssertThrowsError(try UpdateManifest.verified(edited, signature: signature, key: signingKey.publicKey, release: version))
        XCTAssertThrowsError(try UpdateManifest.verified(data, signature: signature, key: otherKey.publicKey, release: version))
        XCTAssertThrowsError(try UpdateManifest.verified(data, signature: Data(signature.dropLast()), key: signingKey.publicKey, release: version))
    }

    func testSignedManifestCannotOverrideReleaseAndPackageIdentity() throws {
        let key = Curve25519.Signing.PrivateKey()
        let release = try XCTUnwrap(UpdateVersion("2.10.0"))
        let invalid = [
            try manifest("2.9.0"),
            try manifest("2.10.0", name: "../Sprint-2.10.0-arm64.zip"),
            try manifest("2.10.0", arch: "x86_64"),
            try manifest("2.10.0", minOS: "25.0"),
            try manifest("2.10.0", minOS: "26"),
            try manifest("2.10.0", sha256: String(repeating: "g", count: 64))
        ]
        for data in invalid {
            let signature = try key.signature(for: data)
            XCTAssertThrowsError(try UpdateManifest.verified(data, signature: signature, key: key.publicKey, release: release))
        }
    }

    func testFeedSelectsHighestCompatibleStableReleaseAcrossPagesWithoutZIP() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let first = [
            release("macos-v2.9.9"),
            release("macos-v20.0.0", draft: true),
            release("macos-v19.0.0", prerelease: true),
            release("macos-v18.0.0", includeZIP: false),
            release("v17.0.0"),
            release("macos-v16.0.0-beta.1"),
            release("macos-v2.0.0")
        ] + Array(repeating: release("v1.0.0"), count: 93)
        let second = [release("macos-v10.0.0"), release("macos-v2.10.0"), release("macos-v11.0.0")]
        let page1 = try JSONSerialization.data(withJSONObject: first)
        let page2 = try JSONSerialization.data(withJSONObject: second)
        let tooNew = try manifest("10.0.0", minOS: "26.3")
        let compatible = try manifest("2.10.0", minOS: "26.2.0")
        let fixtures: [String: Data] = [
            "https://api.github.com/repos/stslex/ryoku-sprint/releases?per_page=100&page=1": page1,
            "https://api.github.com/repos/stslex/ryoku-sprint/releases?per_page=100&page=2": page2,
            "https://github.com/stslex/ryoku-sprint/releases/download/macos-v10.0.0/manifest.json": tooNew,
            "https://github.com/stslex/ryoku-sprint/releases/download/macos-v10.0.0/manifest.sig": try key.signature(for: tooNew),
            "https://github.com/stslex/ryoku-sprint/releases/download/macos-v2.10.0/manifest.json": compatible,
            "https://github.com/stslex/ryoku-sprint/releases/download/macos-v2.10.0/manifest.sig": try key.signature(for: compatible)
        ]
        var requests: [URL] = []
        let installed = try XCTUnwrap(UpdateVersion("2.0.0"))
        let chosen = try await UpdateFeed.latest(after: installed, rejected: nil, key: key.publicKey, os: macOS26, arm64: true) { url, limit in
            requests.append(url)
            if url.path.contains("macos-v11.0.0") { throw URLError(.resourceUnavailable) }
            let data = try XCTUnwrap(fixtures[url.absoluteString], "Unexpected request \(url)")
            XCTAssertLessThanOrEqual(Int64(data.count), limit)
            return data
        }
        XCTAssertEqual(chosen?.version, "2.10.0")
        XCTAssertEqual(requests.count, 7)
        XCTAssertFalse(requests.contains { $0.pathExtension == "zip" })
    }

    func testFeedSkipsPreviousFailedVersionAndDowngrades() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let installed = try XCTUnwrap(UpdateVersion("2.0.0"))
        let rejected = try XCTUnwrap(UpdateVersion("3.0.0"))
        let data = try JSONSerialization.data(withJSONObject: [
            release("macos-v1.9.0"), release("macos-v2.0.0"),
            release("macos-v2.9.0"), release("macos-v3.0.0")
        ])
        let selected = try await UpdateFeed.latest(
            after: installed, rejected: rejected, key: key.publicKey, os: macOS26, arm64: true
        ) { url, _ in
            XCTAssertEqual(url.host, "api.github.com")
            return data
        }
        XCTAssertNil(selected)
    }

    func testFeedDoesNotFetchOnUnsupportedHardware() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let installed = try XCTUnwrap(UpdateVersion("2.0.0"))
        let selected = try await UpdateFeed.latest(
            after: installed, rejected: nil, key: key.publicKey, os: macOS26, arm64: false
        ) { _, _ in
            XCTFail("Unexpected request")
            throw UpdateFailure.network
        }
        XCTAssertNil(selected)
    }

    func testReleaseRedirectsStayOnApprovedHTTPSHosts() throws {
        let initial = UpdateFeed.asset(tag: "macos-v2.10.0", name: "manifest.json")
        let cdn = try XCTUnwrap(URL(string: "https://release-assets.githubusercontent.com/path?token=fixture"))
        let api = try XCTUnwrap(URL(string: "https://api.github.com/repos/stslex/ryoku-sprint/releases"))
        XCTAssertTrue(UpdateFeed.permitsRedirect(from: initial, to: initial))
        XCTAssertTrue(UpdateFeed.permitsRedirect(from: initial, to: cdn))
        XCTAssertTrue(UpdateFeed.permitsRedirect(from: api, to: api))
        XCTAssertFalse(UpdateFeed.permitsRedirect(from: api, to: cdn))
        for value in [
            "http://release-assets.githubusercontent.com/path",
            "https://release-assets.githubusercontent.com.example.test/path",
            "https://user@release-assets.githubusercontent.com/path",
            "https://release-assets.githubusercontent.com:443/path",
            "https://github.com/another/project/releases/download/macos-v2.10.0/manifest.json"
        ] {
            XCTAssertFalse(UpdateFeed.permitsRedirect(from: initial, to: try XCTUnwrap(URL(string: value))))
        }
    }

    func testInstallerInflatesZIPAndRejectsTraversalAndWrongDigest() throws {
        // One raw-DEFLATE file in a bundle, and one stored file with a ".." component.
        let deflated = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAIAAAAAACsLGB1DQAAAAgAAAAfAAAAU3ByaW50LmFwcC9Db250ZW50cy9maXh0dXJlLnR4dAEIAPf/Zml4dHVyZQpQSwECFAMUAAAACAAAAAAArCxgdQ0AAAAIAAAAHwAAAAAAAAAAAAAApIEAAAAAU3ByaW50LmFwcC9Db250ZW50cy9maXh0dXJlLnR4dFBLBQYAAAAAAQABAE0AAABKAAAAAAA="))
        let traversal = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAAAAAAAAAEQPI4BwAAAAcAAAAZAAAAU3ByaW50LmFwcC8uLi9vdXRzaWRlLnR4dGVzY2FwZQpQSwECFAMUAAAAAAAAAAAABEDyOAcAAAAHAAAAGQAAAAAAAAAAAAAApIEAAAAAU3ByaW50LmFwcC8uLi9vdXRzaWRlLnR4dFBLBQYAAAAAAQABAEcAAAA+AAAAAAA="))

        try stageFixture(deflated) { transaction in
            let extracted = transaction.appendingPathComponent("Sprint.app/Contents/fixture.txt")
            XCTAssertEqual(try Data(contentsOf: extracted), Data("fixture\n".utf8))
        }
        try stageFixture(traversal) { transaction in
            XCTAssertFalse(FileManager.default.fileExists(atPath: transaction.appendingPathComponent("outside.txt").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: transaction.appendingPathComponent("Sprint.app").path))
        }
        try stageFixture(deflated, expectedDigest: String(repeating: "0", count: 64)) { transaction in
            XCTAssertFalse(FileManager.default.fileExists(atPath: transaction.appendingPathComponent("Sprint.app").path))
        }
    }

    private func stageFixture(_ zip: Data, expectedDigest: String? = nil, inspect: (URL) throws -> Void) throws {
        let files = FileManager.default
        let products = Bundle(for: UpdatesTests.self).bundleURL.deletingLastPathComponent()
        let helper = products.appendingPathComponent("SprintInstaller")
        guard getuid() != 0, files.isExecutableFile(atPath: helper.path) else {
            throw XCTSkip("Build the SprintInstaller product beside the test bundle and run as a regular user.")
        }

        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("SprintUpdateTest-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let app = root.appendingPathComponent("Sprint.app", isDirectory: true)
        let executables = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try files.createDirectory(at: executables, withIntermediateDirectories: true)
        let executable = executables.appendingPathComponent("SprintInstaller")
        try files.copyItem(at: helper, to: executable)
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "io.github.stslex.RyokuSprint",
            "CFBundleShortVersionString": "1.0.0"
        ], format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))

        let pathHash = SHA256.hash(data: Data(app.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let workspace = root.appendingPathComponent(".sprint-update-\(pathHash)", isDirectory: true)
        let transaction = workspace.appendingPathComponent("transaction", isDirectory: true)
        for directory in [workspace, transaction] {
            try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try zip.write(to: transaction.appendingPathComponent("update.zip"))
        let digest = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()

        let process = Process()
        process.executableURL = executable
        process.arguments = ["stage", app.path, "2.0.0", expectedDigest ?? digest, "26.0"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .exit)
        // The extracted fixture has no Info.plist or code signature, so staging
        // rejects it at bundle validation. The traversal fixture fails earlier.
        XCTAssertNotEqual(process.terminationStatus, 0)
        try inspect(transaction)
    }

    private func manifest(
        _ version: String, name: String? = nil, arch: String = "arm64", minOS: String = "26.0",
        sha256: String = String(repeating: "0", count: 64)
    ) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "version": version,
            "name": name ?? "Sprint-\(version)-arm64.zip",
            "arch": arch,
            "minOS": minOS,
            "sha256": sha256
        ], options: [.sortedKeys])
    }

    private func release(
        _ tag: String, draft: Bool = false, prerelease: Bool = false, includeZIP: Bool = true
    ) -> [String: Any] {
        let version = String(tag.dropFirst("macos-v".count))
        var names = ["manifest.json", "manifest.sig"]
        if includeZIP { names.append("Sprint-\(version)-arm64.zip") }
        return ["tag_name": tag, "draft": draft, "prerelease": prerelease, "assets": names.map { ["name": $0] }]
    }
}
