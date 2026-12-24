import CryptoKit
import Darwin
import Foundation

private enum SigningError: Error, CustomStringConvertible {
    case usage, version, minimumOS, archive, key

    var description: String {
        switch self {
        case .usage: return "usage: swift macOS/Scripts/sign.swift VERSION ZIP_PATH | --generate-keypair"
        case .version: return "VERSION must be X.Y.Z with canonical decimal components"
        case .minimumOS: return "SPRINT_UPDATE_MIN_OS must be a canonical macOS version of at least 26.0"
        case .archive: return "expected a regular Sprint-VERSION-arm64.zip file of at most 512 MiB"
        case .key: return "SPRINT_SIGNING_KEY must be the base64 encoding of a 32-byte Ed25519 private key"
        }
    }
}

private struct Manifest: Encodable {
    let version: String
    let name: String
    let arch = "arm64"
    let minOS: String
    let sha256: String
}

private func versionParts(_ text: String, minimumComponents: Int) -> [Int]? {
    let fields = text.split(separator: ".", omittingEmptySubsequences: false)
    guard (minimumComponents...3).contains(fields.count) else { return nil }
    var parts: [Int] = []
    for field in fields {
        guard !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }),
              field.count == 1 || field.first != "0", let number = Int(field) else { return nil }
        parts.append(number)
    }
    return parts
}

private func hashArchive(_ url: URL) throws -> String {
    let limit = 512 * 1_024 * 1_024
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true,
          let expectedSize = values.fileSize, (22...limit).contains(expectedSize) else {
        throw SigningError.archive
    }

    var hash = SHA256()
    var total = 0
    let archive = try FileHandle(forReadingFrom: url)
    defer { try? archive.close() }
    while let chunk = try archive.read(upToCount: 1_024 * 1_024), !chunk.isEmpty {
        if total == 0, !chunk.starts(with: [0x50, 0x4b, 0x03, 0x04]) { throw SigningError.archive }
        total += chunk.count
        guard total <= limit else { throw SigningError.archive }
        hash.update(data: chunk)
    }
    guard total == expectedSize else { throw SigningError.archive }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

private func run() throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["--generate-keypair"] {
        guard isatty(STDOUT_FILENO) == 0 else {
            FileHandle.standardError.write(Data("Redirect key material to protected storage.\n".utf8))
            throw SigningError.usage
        }
        let key = Curve25519.Signing.PrivateKey()
        print("SPRINT_SIGNING_KEY=\(key.rawRepresentation.base64EncodedString())")
        print("SPRINT_UPDATE_KEY=\(key.publicKey.rawRepresentation.base64EncodedString())")
        return
    }

    guard arguments.count == 2 else { throw SigningError.usage }
    let version = arguments[0]
    guard versionParts(version, minimumComponents: 3) != nil else { throw SigningError.version }
    let archive = URL(fileURLWithPath: arguments[1]).standardizedFileURL
    let name = "Sprint-\(version)-arm64.zip"
    guard archive.lastPathComponent == name else { throw SigningError.archive }
    let environment = ProcessInfo.processInfo.environment
    let minOS = environment["SPRINT_UPDATE_MIN_OS"] ?? "26.0"
    guard let parts = versionParts(minOS, minimumComponents: 2), parts[0] >= 26 else {
        throw SigningError.minimumOS
    }
    guard let encoded = environment["SPRINT_SIGNING_KEY"], let raw = Data(base64Encoded: encoded),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { throw SigningError.key }

    let manifest = Manifest(version: version, name: name, minOS: minOS, sha256: try hashArchive(archive))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(manifest)
    let signature = try key.signature(for: data)
    guard let expected = environment["SPRINT_UPDATE_KEY"],
          key.publicKey.rawRepresentation.base64EncodedString() == expected,
          key.publicKey.isValidSignature(signature, for: data) else { throw SigningError.key }
    let directory = archive.deletingLastPathComponent()
    try data.write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
    try signature.write(to: directory.appendingPathComponent("manifest.sig"), options: .atomic)
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("sign.swift: \(error)\n".utf8))
    exit(EXIT_FAILURE)
}
