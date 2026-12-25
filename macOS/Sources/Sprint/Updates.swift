import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation

@MainActor
final class Updates: ObservableObject {
    @Published var automatic: Bool {
        didSet { defaults.set(automatic, forKey: Self.automaticKey) }
    }
    @Published private(set) var busy = false
    @Published private(set) var available: String?
    @Published private var statusText: () -> String = { "" }
    var status: String { statusText() }

    var prepareToQuit: (() async -> Bool)?
    var resumeAfterFailedInstall: () -> Void = {}

    private static let automaticKey = "SprintAutomaticUpdateChecks"
    private let defaults: UserDefaults
    private var candidate: UpdateManifest?

    init() {
        defaults = .standard
        automatic = defaults.object(forKey: Self.automaticKey) as? Bool ?? true
        if let location = try? UpdateLocation.current(),
            let rejected = location.rejectedVersion,
            let installed = UpdateVersion(
                Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""),
            rejected > installed
        {
            statusText = {
                L(
                    "Предыдущая версия Sprint восстановлена или обновление прервано.",
                    "The previous version of Sprint was restored or the update was interrupted.")
            }
        }
    }

    // A force-quit can bypass the download task's defer. Only the helper
    // decides whether a transaction still has an owner or contains a backup.
    func recoverIfNeeded() -> Bool {
        guard !CommandLine.arguments.contains("--sprint-update-ready"),
            let location = try? UpdateLocation.current(),
            UpdateLocation.isPrivateDirectory(location.workspace),
            UpdateLocation.isPrivateDirectory(location.transaction)
        else { return false }
        do {
            let process = try location.helper(["recover", location.app.path, "0.0.0"])
            try process.run()
            process.waitUntilExit()
            guard process.terminationReason == .exit else { throw UpdateFailure.transaction }
            if process.terminationStatus == 2 {
                let config = NSWorkspace.OpenConfiguration()
                config.createsNewApplicationInstance = true
                config.arguments = ["--background"]
                NSWorkspace.shared.openApplication(at: location.app, configuration: config) { _, _ in
                    DispatchQueue.main.async { NSApp.terminate(nil) }
                }
                return true
            }
            guard process.terminationStatus == 0 else { throw UpdateFailure.transaction }
        } catch { statusText = Self.message(for: error) }
        return false
    }

    func check() {
        guard !busy else { return }
        busy = true
        candidate = nil
        available = nil
        statusText = { L("Проверка обновлений…", "Checking for updates…") }
        Task {
            defer { busy = false }
            do {
                guard
                    let installed = UpdateVersion(
                        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                else {
                    throw UpdateFailure.version
                }
                let key = try Self.updateKey()
                let location = try? UpdateLocation.current()
                let rejected = location?.rejectedVersion
                candidate = try await UpdateFeed.latest(after: installed, rejected: rejected, key: key)
                available = candidate?.version
                if let available {
                    statusText = {
                        L("Доступно обновление Sprint \(available).", "Sprint \(available) is available.")
                    }
                } else if let rejected, rejected > installed {
                    statusText = {
                        L(
                            "Обновление Sprint \(rejected) прервано. Ожидается следующий выпуск.",
                            "The update to Sprint \(rejected) was interrupted. Waiting for the next release.")
                    }
                } else {
                    statusText = { L("Установлена актуальная версия Sprint.", "Sprint is up to date.") }
                }
            } catch {
                statusText = Self.message(for: error)
            }
        }
    }

    func install() {
        guard !busy, let candidate else { return }
        guard let prepareToQuit else {
            statusText = {
                L(
                    "Sprint не готов к перезапуску. Обновление отложено.",
                    "Sprint is not ready to restart. The update has been postponed.")
            }
            return
        }
        busy = true
        statusText = { L("Загрузка обновления…", "Downloading the update…") }
        Task {
            var directory: URL?
            var helper: Process?
            var drained = false
            var handedOff = false
            defer {
                if !handedOff {
                    if let helper, helper.isRunning { helper.terminate() }
                    if let directory { try? FileManager.default.removeItem(at: directory) }
                    busy = false
                    if drained { resumeAfterFailedInstall() }
                }
            }

            do {
                _ = try Self.updateKey()
                let location = try UpdateLocation.current()
                guard
                    let installed = UpdateVersion(
                        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""),
                    let target = UpdateVersion(candidate.version), target > installed,
                    location.rejectedVersion.map({ target > $0 }) ?? true
                else { throw UpdateFailure.version }
                let files = FileManager.default
                try UpdateLocation.ensurePrivateDirectory(location.workspace)
                let lock = open(
                    location.workspace.path,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
                guard lock >= 0 else { throw UpdateFailure.transaction }
                defer { close(lock) }
                guard mkdir(location.transaction.path, 0o700) == 0 else { throw UpdateFailure.transaction }
                directory = location.transaction

                let archive = location.transaction.appendingPathComponent("update.zip")
                try await UpdateHTTP.fetch(
                    UpdateFeed.asset(tag: "macos-v\(candidate.version)", name: candidate.name),
                    limit: UpdateFeed.archiveLimit,
                    destination: archive
                )
                statusText = { L("Проверка пакета…", "Verifying the package…") }
                try await UpdateLocation.stage(location, candidate: candidate)

                let process = try location.helper([
                    "install", location.app.path, candidate.version,
                    String(ProcessInfo.processInfo.processIdentifier),
                ])
                helper = process
                try process.run()
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(15)
                let waiting = location.transaction.appendingPathComponent("waiting")
                while !files.fileExists(atPath: waiting.path) {
                    guard process.isRunning, clock.now < deadline else { throw UpdateFailure.transaction }
                    try await Task.sleep(for: .milliseconds(50))
                }

                statusText = { L("Подготовка к перезапуску…", "Preparing to restart…") }
                guard await prepareToQuit() else { throw UpdateFailure.prepare }
                drained = true
                try Data().write(to: location.transaction.appendingPathComponent("commit"), options: .atomic)
                handedOff = true
                NSApp.terminate(nil)
                // If termination was deferred or cancelled, the current bundle
                // stays active and the helper abandons the swap after its deadline.
                while process.isRunning { try await Task.sleep(for: .milliseconds(250)) }
                handedOff = false
                throw UpdateFailure.prepare
            } catch {
                statusText = Self.message(for: error)
            }
        }
    }

    func markReady() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--sprint-update-ready"),
            arguments.indices.contains(index + 1),
            let nonce = UUID(uuidString: arguments[index + 1]),
            let location = try? UpdateLocation.current(),
            UpdateLocation.isPrivateDirectory(location.workspace),
            UpdateLocation.isPrivateDirectory(location.transaction),
            let expected = try? String(
                contentsOf: location.transaction.appendingPathComponent("nonce"), encoding: .utf8),
            expected == nonce.uuidString
        else { return }

        let signal = "\(ProcessInfo.processInfo.processIdentifier)\n\(nonce.uuidString)"
        try? Data(signal.utf8).write(to: location.transaction.appendingPathComponent("ready"), options: .atomic)
    }

    private static func updateKey() throws -> Curve25519.Signing.PublicKey {
        guard let value = Bundle.main.infoDictionary?["SprintUpdateKey"] as? String,
            let data = Data(base64Encoded: value),
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: data)
        else {
            throw UpdateFailure.disabled
        }
        return key
    }

    private static func message(for error: Error) -> () -> String {
        switch error as? UpdateFailure {
        case .disabled:
            return {
                L("Проверка подписанных обновлений отключена.", "Checks for signed updates are disabled.")
            }
        case .version:
            return {
                L(
                    "Не удалось определить допустимую версию Sprint.",
                    "Could not determine a valid Sprint version.")
            }
        case .signature:
            return {
                L(
                    "Не удалось подтвердить подпись обновления Sprint.",
                    "Could not verify the Sprint update signature.")
            }
        case .manifest:
            return {
                L("Некорректное описание обновления Sprint.", "The Sprint update manifest is invalid.")
            }
        case .transaction:
            return {
                L(
                    "Не удалось подготовить замену Sprint. Проверьте права на папку приложения и наличие незавершённого обновления.",
                    "Could not prepare to replace Sprint. Check the app folder permissions and look for an unfinished update."
                )
            }
        case .package:
            return { L("Пакет Sprint не прошёл проверку.", "The Sprint package failed verification.") }
        case .prepare:
            return {
                L(
                    "Sprint не готов к перезапуску. Обновление отложено.",
                    "Sprint is not ready to restart. The update has been postponed.")
            }
        case .network, nil:
            return {
                L(
                    "Не удалось получить или установить обновление Sprint.",
                    "Could not download or install the Sprint update.")
            }
        }
    }
}

enum UpdateFailure: Error {
    case disabled, version, signature, manifest, transaction, package, prepare, network
}

struct UpdateVersion: Comparable, CustomStringConvertible {
    private let parts: [Int]

    init?(_ raw: String, minimumComponents: Int = 3) {
        let fields = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard (minimumComponents...3).contains(fields.count) else { return nil }
        var values: [Int] = []
        for field in fields {
            guard !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }),
                field.count == 1 || field.first != "0",
                let value = Int(field)
            else { return nil }
            values.append(value)
        }
        parts = values + Array(repeating: 0, count: 3 - values.count)
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }
}

struct UpdateManifest: Codable {
    let version: String
    let name: String
    let arch: String
    let minOS: String
    let sha256: String

    static func verified(
        _ data: Data, signature: Data, key: Curve25519.Signing.PublicKey, release: UpdateVersion
    ) throws -> Self {
        guard signature.count == 64, key.isValidSignature(signature, for: data) else {
            throw UpdateFailure.signature
        }
        guard let manifest = try? JSONDecoder().decode(Self.self, from: data),
            manifest.version == release.description,
            manifest.name == UpdateFeed.archiveName(release),
            manifest.arch == "arm64",
            let minimum = UpdateVersion(manifest.minOS, minimumComponents: 2),
            let floor = UpdateVersion("26.0", minimumComponents: 2), minimum >= floor,
            manifest.sha256.utf8.count == 64,
            manifest.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else {
            throw UpdateFailure.manifest
        }
        return manifest
    }

    func supports(_ os: OperatingSystemVersion) -> Bool {
        guard let minimum = UpdateVersion(minOS, minimumComponents: 2),
            let current = UpdateVersion("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
        else {
            return false
        }
        return current >= minimum
    }
}

struct UpdateRelease: Decodable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    struct Asset: Decodable {
        let name: String
    }

    var version: UpdateVersion? {
        guard !draft, !prerelease, tag_name.hasPrefix("macos-v"),
            let version = UpdateVersion(String(tag_name.dropFirst("macos-v".count)))
        else { return nil }
        let names = Set(assets.map(\.name))
        guard names.isSuperset(of: ["manifest.json", "manifest.sig", UpdateFeed.archiveName(version)]) else {
            return nil
        }
        return version
    }
}

enum UpdateFeed {
    static let apiHost = "api.github.com"
    static let webHost = "github.com"
    static let repository = "/stslex/ryoku-sprint"
    static let archiveLimit: Int64 = 512 * 1_024 * 1_024

    static func archiveName(_ version: UpdateVersion) -> String {
        "Sprint-\(version)-arm64.zip"
    }

    static func asset(tag: String, name: String) -> URL {
        URL(string: "https://\(webHost)\(repository)/releases/download/\(tag)/\(name)")!
    }

    static func permitsRedirect(from initial: URL, to proposed: URL) -> Bool {
        guard proposed.scheme == "https", proposed.port == nil,
            proposed.user == nil, proposed.password == nil, proposed.fragment == nil
        else { return false }
        if initial.host == apiHost { return proposed == initial }
        guard initial.host == webHost else { return false }
        switch proposed.host {
        case webHost: return proposed == initial
        case "release-assets.githubusercontent.com", "objects.githubusercontent.com":
            return true
        default: return false
        }
    }

    static func latest(
        after installed: UpdateVersion, rejected: UpdateVersion?, key: Curve25519.Signing.PublicKey,
        os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        arm64: Bool = canRunARM64,
        fetch: (URL, Int64) async throws -> Data = { try await UpdateHTTP.fetch($0, limit: $1) }
    ) async throws -> UpdateManifest? {
        guard arm64 else { return nil }
        var versions: Set<String> = []
        var found: [(tag: String, version: UpdateVersion)] = []
        var page = 1
        while true {
            let url = URL(string: "https://\(apiHost)/repos\(repository)/releases?per_page=100&page=\(page)")!
            let data = try await fetch(url, 16 * 1_024 * 1_024)
            let releases = try JSONDecoder().decode([UpdateRelease].self, from: data)
            for release in releases {
                guard let version = release.version, version > installed,
                    rejected.map({ version > $0 }) ?? true,
                    versions.insert(version.description).inserted
                else { continue }
                found.append((release.tag_name, version))
            }
            if releases.count < 100 { break }
            page += 1
        }

        var verificationFailure: UpdateFailure?
        for release in found.sorted(by: { $0.version > $1.version }) {
            do {
                let data = try await fetch(asset(tag: release.tag, name: "manifest.json"), 64 * 1_024)
                let signature = try await fetch(asset(tag: release.tag, name: "manifest.sig"), 64)
                let manifest = try UpdateManifest.verified(
                    data, signature: signature, key: key, release: release.version)
                if manifest.supports(os) { return manifest }
            } catch {
                try Task.checkCancellation()
                if verificationFailure == nil { verificationFailure = (error as? UpdateFailure) ?? .network }
            }
        }
        if let verificationFailure { throw verificationFailure }
        return nil
    }

    static var canRunARM64: Bool {
        var supported: Int32 = 0
        var size = MemoryLayout.size(ofValue: supported)
        return sysctlbyname("hw.optional.arm64", &supported, &size, nil, 0) == 0 && supported == 1
    }
}

private final class UpdateHTTP: NSObject, URLSessionDownloadDelegate {
    private let initial: URL
    private let limit: Int64
    private let destination: URL?
    private let continuation: CheckedContinuation<Data, Error>
    private var result: Result<Data, Error> = .failure(UpdateFailure.network)

    private init(initial: URL, limit: Int64, destination: URL?, continuation: CheckedContinuation<Data, Error>)
    {
        self.initial = initial
        self.limit = limit
        self.destination = destination
        self.continuation = continuation
    }

    @discardableResult
    static func fetch(_ url: URL, limit: Int64, destination: URL? = nil) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = UpdateHTTP(
                initial: url, limit: limit, destination: destination, continuation: continuation)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 45
            configuration.timeoutIntervalForResource = destination == nil ? 60 : 900
            let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            if url.host == UpdateFeed.apiHost {
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            }
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, UpdateFeed.permitsRedirect(from: initial, to: url) {
            var redirected = request
            redirected.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(redirected)
        } else {
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit { downloadTask.cancel() }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        do {
            let values = try location.resourceValues(forKeys: [.fileSizeKey])
            guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200,
                let final = response.url, UpdateFeed.permitsRedirect(from: initial, to: final),
                let size = values.fileSize, size > 0, size <= limit
            else { throw UpdateFailure.network }
            if let destination {
                try FileManager.default.moveItem(at: location, to: destination)
                result = .success(Data())
            } else {
                result = .success(try Data(contentsOf: location))
            }
        } catch {
            result = .failure(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume(with: result)
        }
        session.finishTasksAndInvalidate()
    }
}

private struct UpdateLocation {
    let app: URL
    let workspace: URL
    var transaction: URL { workspace.appendingPathComponent("transaction", isDirectory: true) }

    var rejectedVersion: UpdateVersion? {
        guard Self.isPrivateDirectory(workspace),
            let text = try? String(contentsOf: workspace.appendingPathComponent("rejected"), encoding: .utf8)
        else {
            return nil
        }
        return UpdateVersion(text)
    }

    static func current() throws -> Self {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        guard app.pathExtension == "app", Bundle.main.bundleIdentifier == "io.github.stslex.RyokuSprint" else {
            throw UpdateFailure.transaction
        }
        let hash = SHA256.hash(data: Data(app.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return Self(
            app: app,
            workspace: app.deletingLastPathComponent().appendingPathComponent(
                ".sprint-update-\(hash)", isDirectory: true))
    }

    static func ensurePrivateDirectory(_ url: URL) throws {
        if mkdir(url.path, 0o700) != 0 && errno != EEXIST { throw UpdateFailure.transaction }
        guard isPrivateDirectory(url) else { throw UpdateFailure.transaction }
    }

    static func isPrivateDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            && info.st_uid == getuid() && info.st_mode & 0o077 == 0
    }

    func helper(_ arguments: [String]) throws -> Process {
        let executable = app.appendingPathComponent("Contents/MacOS/SprintInstaller")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw UpdateFailure.package }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workspace
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    static func stage(_ location: Self, candidate: UpdateManifest) async throws {
        let process = try location.helper([
            "stage", location.app.path, candidate.version, candidate.sha256, candidate.minOS,
        ])
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { process in
                if process.terminationReason == .exit, process.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: UpdateFailure.package)
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
