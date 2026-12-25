import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

enum InstallerFailure: Error {
    case arguments, filesystem, archive, bundle, handoff, launch, transactionInUse
}

@main
struct SprintInstaller {
    @MainActor
    static func main() async {
        do {
            let arguments = CommandLine.arguments
            guard arguments.count >= 4 else { throw InstallerFailure.arguments }
            let paths = try InstallerPaths(appPath: arguments[2])
            let version = try InstallerVersion(arguments[3])
            switch arguments[1] {
            case "recover":
                guard arguments.count == 4 else { throw InstallerFailure.arguments }
                if try paths.recover() { exit(2) }
            case "stage":
                guard arguments.count == 6 else { throw InstallerFailure.arguments }
                let lock = try paths.lock(paths.transaction)
                defer { close(lock) }
                try paths.stage(version: version, digest: arguments[4], minimumOS: arguments[5])
            case "install":
                guard arguments.count == 5, let parent = pid_t(arguments[4]), parent > 1,
                      parent == getppid() else { throw InstallerFailure.arguments }
                _ = setsid()
                let lock = try paths.lock(paths.transaction)
                defer { close(lock) }
                try await paths.install(version: version, parent: parent)
            default:
                throw InstallerFailure.arguments
            }
        } catch {
            FileHandle.standardError.write(Data("SprintInstaller: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
}

private struct InstallerVersion: Comparable {
    let parts: [Int]

    init(_ text: String, minimumComponents: Int = 3) throws {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (minimumComponents...3).contains(fields.count) else { throw InstallerFailure.arguments }
        let numbers = try fields.map { field in
            guard !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }),
                  field.count == 1 || field.first != "0", let number = Int(field) else {
                throw InstallerFailure.arguments
            }
            return number
        }
        parts = numbers + Array(repeating: 0, count: 3 - numbers.count)
    }

    var text: String { parts.map(String.init).joined(separator: ".") }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }
}

private struct InstallerPaths {
    static let identifier = "io.github.stslex.RyokuSprint"
    let app: URL
    let workspace: URL
    let transaction: URL

    var stagedApp: URL { transaction.appendingPathComponent("Sprint.app", isDirectory: true) }
    var archive: URL { transaction.appendingPathComponent("update.zip") }
    var rejected: URL { workspace.appendingPathComponent("rejected") }

    init(appPath: String) throws {
        guard getuid() != 0, getuid() == geteuid(), appPath.hasPrefix("/") else {
            throw InstallerFailure.arguments
        }
        app = URL(fileURLWithPath: appPath, isDirectory: true).standardizedFileURL
        guard app.path == appPath, app.path == app.resolvingSymlinksInPath().path,
              app.pathExtension == "app", Self.isDirectory(app) else { throw InstallerFailure.filesystem }
        let hash = SHA256.hash(data: Data(app.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        workspace = app.deletingLastPathComponent().appendingPathComponent(".sprint-update-\(hash)", isDirectory: true)
        transaction = workspace.appendingPathComponent("transaction", isDirectory: true)
        guard Self.isDirectory(workspace, privateToUser: true),
              Self.isDirectory(transaction, privateToUser: true) else { throw InstallerFailure.filesystem }

        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        guard executable.path == app.appendingPathComponent("Contents/MacOS/SprintInstaller").path else {
            throw InstallerFailure.arguments
        }
    }

    static func isDirectory(_ url: URL, privateToUser: Bool = false) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return false }
        return !privateToUser || (info.st_uid == getuid() && info.st_mode & 0o077 == 0)
    }

    func marker(_ name: String) -> URL {
        transaction.appendingPathComponent(name)
    }

    func lock(_ directory: URL) throws -> Int32 {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw InstallerFailure.transactionInUse }
        return fd
    }

    func recover() throws -> Bool {
        let outer = try lock(workspace)
        defer { close(outer) }
        let inner = try lock(transaction)
        defer { close(inner) }
        let files = FileManager.default
        var restored = false
        if files.fileExists(atPath: marker("commit").path) {
            let target = try InstallerVersion(String(contentsOf: marker("staged"), encoding: .utf8))
            let current = try Self.bundleVersion(app)
            if current == target {
                if files.fileExists(atPath: rejected.path) {
                    // Power loss after the swap but before the ready marker.
                    guard try String(contentsOf: rejected, encoding: .utf8) == target.text,
                          try Self.bundleVersion(stagedApp) < current else { throw InstallerFailure.bundle }
                    try Self.verifyCode(stagedApp, deep: true)
                    try exchangeApps()
                    restored = true
                }
                // Removing 'rejected' commits a successful install.
            } else {
                guard current < target, try Self.bundleVersion(stagedApp) == target else {
                    throw InstallerFailure.bundle
                }
            }
        }
        try files.removeItem(at: transaction)
        return restored
    }

    func stage(version: InstallerVersion, digest: String, minimumOS: String) throws {
        let minimum = try InstallerVersion(minimumOS, minimumComponents: 2)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let current = try InstallerVersion("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
        guard try version > Self.bundleVersion(app),
              try minimum >= InstallerVersion("26.0.0"), current >= minimum else {
            throw InstallerFailure.bundle
        }

        let zip = try InstallerZIP(archive, expectedSHA256: digest)
        try zip.extract(into: transaction)
        try Self.verifyBundle(stagedApp, version: version, minimum: minimum)
        try preserveQuarantine()
        try FileManager.default.removeItem(at: archive)
        try Data(version.text.utf8).write(to: marker("staged"), options: .atomic)
    }

    @MainActor
    func install(version: InstallerVersion, parent: pid_t) async throws {
        let files = FileManager.default
        guard try String(contentsOf: marker("staged"), encoding: .utf8) == version.text,
              try Self.bundleVersion(stagedApp) == version,
              try Self.bundleVersion(app) < version else { throw InstallerFailure.bundle }

        let nonce = UUID().uuidString
        try Data(nonce.utf8).write(to: marker("nonce"), options: .atomic)
        try Data().write(to: marker("waiting"), options: .atomic)

        let clock = ContinuousClock()
        let commitDeadline = clock.now + .seconds(300)
        while !files.fileExists(atPath: marker("commit").path) {
            guard getppid() == parent else {
                try? files.removeItem(at: transaction)
                throw InstallerFailure.handoff
            }
            guard clock.now < commitDeadline else { throw InstallerFailure.handoff }
            try await Task.sleep(for: .milliseconds(100))
        }

        let exitDeadline = clock.now + .seconds(90)
        while getppid() == parent {
            guard clock.now < exitDeadline else { throw InstallerFailure.handoff }
            try await Task.sleep(for: .milliseconds(100))
        }

        do {
            // Record the attempt before the exchange, so a failed version is never
            // offered again if the machine stops during the first launch.
            try Data(version.text.utf8).write(to: rejected, options: .atomic)
            try exchangeApps()
        } catch {
            try? files.removeItem(at: transaction)
            _ = try? await launch()
            throw error
        }

        var restarted: NSRunningApplication?
        do {
            let running = try await launch(arguments: ["--sprint-update-ready", nonce])
            restarted = running
            let expected = "\(running.processIdentifier)\n\(nonce)"
            let readyDeadline = clock.now + .seconds(90)
            while clock.now < readyDeadline, !running.isTerminated {
                if (try? String(contentsOf: marker("ready"), encoding: .utf8)) == expected {
                    // Once the new engine is ready, keep the replacement even if
                    // retiring the old directory encounters a filesystem error.
                    try? files.removeItem(at: rejected)
                    try? files.removeItem(at: transaction)
                    return
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw InstallerFailure.launch
        } catch {
            let stopped = await stop(restarted)
            // Preserve the transaction, including the old app, if this exchange fails.
            try exchangeApps()
            if stopped {
                try? files.removeItem(at: transaction)
                _ = try? await launch()
            }
            throw error
        }
    }

    private func exchangeApps() throws {
        var installedInfo = stat()
        var stagedInfo = stat()
        guard Self.isDirectory(app), Self.isDirectory(stagedApp),
              lstat(app.path, &installedInfo) == 0, lstat(stagedApp.path, &stagedInfo) == 0,
              installedInfo.st_dev == stagedInfo.st_dev,
              renameatx_np(AT_FDCWD, app.path, AT_FDCWD, stagedApp.path, UInt32(RENAME_SWAP)) == 0 else {
            throw InstallerFailure.filesystem
        }
    }

    @MainActor
    private func launch(arguments: [String] = ["--background"]) async throws -> NSRunningApplication {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        configuration.arguments = arguments
        return try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    @MainActor
    private func stop(_ application: NSRunningApplication?) async -> Bool {
        guard let application, !application.isTerminated else { return true }
        _ = application.terminate()
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while !application.isTerminated, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if !application.isTerminated { _ = application.forceTerminate() }
        let forceDeadline = clock.now + .seconds(5)
        while !application.isTerminated, clock.now < forceDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return application.isTerminated
    }

    private func preserveQuarantine() throws {
        let key = "com.apple.quarantine"
        let size = getxattr(archive.path, key, nil, 0, 0, XATTR_NOFOLLOW)
        if size == -1, errno == ENOATTR { return }
        guard size > 0, size <= 4_096 else { throw InstallerFailure.filesystem }
        var value = Data(count: size)
        let length = value.withUnsafeMutableBytes { bytes in
            getxattr(archive.path, key, bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
        }
        guard length == size else { throw InstallerFailure.filesystem }
        let result = value.withUnsafeBytes { bytes in
            setxattr(stagedApp.path, key, bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
        }
        guard result == 0 else { throw InstallerFailure.filesystem }
    }

    private static func plist(_ app: URL) throws -> [String: Any] {
        let url = app.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: url)
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == identifier else { throw InstallerFailure.bundle }
        return info
    }

    private static func bundleVersion(_ app: URL) throws -> InstallerVersion {
        guard let text = try plist(app)["CFBundleShortVersionString"] as? String else { throw InstallerFailure.bundle }
        return try InstallerVersion(text)
    }

    private static func verifyBundle(_ app: URL, version: InstallerVersion, minimum: InstallerVersion) throws {
        let info = try plist(app)
        guard info["CFBundleExecutable"] as? String == "Sprint",
              info["CFBundleShortVersionString"] as? String == version.text else {
            throw InstallerFailure.bundle
        }
        if let text = info["LSMinimumSystemVersion"] as? String {
            guard try InstallerVersion(text, minimumComponents: 2) <= minimum else { throw InstallerFailure.bundle }
        }
        try verifyCode(app, deep: true)

        let executables = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        for name in ["Sprint", "sprintctl", "SprintInstaller"] {
            let url = executables.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  info.st_mode & 0o111 != 0, try isArm64(url) else { throw InstallerFailure.bundle }
        }

        // Deep verification checks conventional bundle locations. Also verify
        // Mach-O code placed in resources or elsewhere in the sealed directory.
        var enumerationFailed = false
        guard let entries = FileManager.default.enumerator(
            at: app, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            errorHandler: { _, _ in
                enumerationFailed = true
                return false
            }
        ) else { throw InstallerFailure.bundle }
        for case let url as URL in entries {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                entries.skipDescendants()
                continue
            }
            if values.isRegularFile == true, try isMachO(url) { try verifyCode(url, deep: false) }
        }
        guard !enumerationFailed else { throw InstallerFailure.bundle }
    }

    private static func header(_ url: URL) throws -> [UInt8] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return Array(try file.read(upToCount: 8) ?? Data())
    }

    private static func isArm64(_ url: URL) throws -> Bool {
        // Release executables are thin, little-endian Mach-O, CPU_TYPE_ARM64.
        try header(url) == [0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0, 0, 0x01]
    }

    private static func isMachO(_ url: URL) throws -> Bool {
        let magic = Array(try header(url).prefix(4))
        return [
            [0xfe, 0xed, 0xfa, 0xce], [0xce, 0xfa, 0xed, 0xfe],
            [0xfe, 0xed, 0xfa, 0xcf], [0xcf, 0xfa, 0xed, 0xfe],
            [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca],
            [0xca, 0xfe, 0xba, 0xbf], [0xbf, 0xba, 0xfe, 0xca]
        ].contains(magic)
    }

    private static func verifyCode(_ url: URL, deep: Bool) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--verify", "--strict", "--all-architectures"] + (deep ? ["--deep"] : []) + [url.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw InstallerFailure.bundle
        }

        var code: SecStaticCode?
        var information: CFDictionary?
        let defaultFlags = SecCSFlags(rawValue: 0)
        let signingFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecStaticCodeCreateWithPath(url as CFURL, defaultFlags, &code) == errSecSuccess,
              let code, SecCodeCopySigningInformation(code, signingFlags, &information) == errSecSuccess,
              let information, let details = information as? [String: Any],
              let flags = details[kSecCodeInfoFlags as String] as? NSNumber,
              flags.uint32Value & 0x0002 != 0 else { throw InstallerFailure.bundle } // CS_ADHOC
        if deep, details[kSecCodeInfoIdentifier as String] as? String != identifier {
            throw InstallerFailure.bundle
        }
    }
}
