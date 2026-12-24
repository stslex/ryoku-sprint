import Compression
import CryptoKit
import Darwin
import Foundation

/// A bounded ZIP reader for the release format. Extraction never writes
/// through archive-controlled links and never runs executables from the ZIP.
struct InstallerZIP {
    private static let maxArchive = 512 * 1_024 * 1_024
    private static let maxMember = 256 * 1_024 * 1_024
    private static let maxExpanded = 1_024 * 1_024 * 1_024

    private enum Kind { case directory, file, link }

    private struct Entry {
        let path: String
        let name: Data
        let kind: Kind
        let mode: UInt16
        let flags: UInt16
        let method: UInt16
        let crc: UInt32
        let compressed: Int
        let expanded: Int
        let offset: Int
    }

    private let data: Data

    init(_ url: URL, expectedSHA256: String) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size >= 22, info.st_size <= off_t(Self.maxArchive) else { throw InstallerFailure.archive }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard bytes.count == Int(info.st_size) else { throw InstallerFailure.archive }
        let actual = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard actual == expectedSHA256 else { throw InstallerFailure.archive }
        data = bytes
    }

    func extract(into destination: URL) throws {
        let (entries, central) = try directory()
        let ordered = entries.sorted { $0.offset < $1.offset }
        guard ordered.first?.offset == 0 else { throw InstallerFailure.archive }

        var payloads: [String: Range<Int>] = [:]
        for (index, entry) in ordered.enumerated() {
            let next = index + 1 == ordered.count ? central : ordered[index + 1].offset
            payloads[entry.path] = try payload(entry, endingAt: next)
        }

        let folders = try folderPaths(entries)
        for folder in folders.sorted(by: {
            let leftDepth = $0.utf8.filter { $0 == 47 }.count
            let rightDepth = $1.utf8.filter { $0 == 47 }.count
            return leftDepth == rightDepth ? $0 < $1 : leftDepth < rightDepth
        }) {
            let url = destination.appendingPathComponent(folder, isDirectory: true)
            guard mkdir(url.path, 0o755) == 0 else { throw InstallerFailure.filesystem }
        }

        var links: [(url: URL, target: String)] = []
        for entry in entries {
            guard let range = payloads[entry.path] else { throw InstallerFailure.archive }
            let bytes = try expand(entry, range: range)
            let url = destination.appendingPathComponent(entry.path)
            switch entry.kind {
            case .directory:
                guard bytes.isEmpty else { throw InstallerFailure.archive }
            case .file:
                let permissions: mode_t = entry.mode & 0o111 != 0 ? 0o755 : 0o644
                let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, permissions)
                guard fd >= 0 else { throw InstallerFailure.filesystem }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                try handle.write(contentsOf: bytes)
                try handle.close()
            case .link:
                guard let target = String(data: bytes, encoding: .utf8),
                      validLink(target, at: entry.path) else { throw InstallerFailure.archive }
                links.append((url, target))
            }
        }

        for (url, target) in links {
            guard symlink(target, url.path) == 0 else { throw InstallerFailure.filesystem }
        }
        let bundle = destination.appendingPathComponent("Sprint.app", isDirectory: true)
        guard let root = canonicalPath(bundle) else { throw InstallerFailure.archive }
        for (url, _) in links {
            guard let resolved = canonicalPath(url), resolved.hasPrefix(root + "/") else {
                throw InstallerFailure.archive
            }
        }
    }

    private func directory() throws -> ([Entry], Int) {
        let lowerBound = max(0, data.count - 22 - 65_535)
        guard let end = stride(from: data.count - 22, through: lowerBound, by: -1).first(where: {
            u32($0) == 0x0605_4b50 && $0 + 22 + Int(u16($0 + 20)) == data.count
        }) else { throw InstallerFailure.archive }
        let count = Int(u16(end + 10))
        let centralSize = Int(u32(end + 12))
        let central = Int(u32(end + 16))
        guard u16(end + 4) == 0, u16(end + 6) == 0, Int(u16(end + 8)) == count,
              (1...20_000).contains(count), central > 0, central + centralSize == end else {
            throw InstallerFailure.archive
        }

        var entries: [Entry] = []
        var cursor = central
        var expandedTotal = 0
        for _ in 0..<count {
            guard cursor + 46 <= end, u32(cursor) == 0x0201_4b50, u16(cursor + 34) == 0 else {
                throw InstallerFailure.archive
            }
            let flags = u16(cursor + 8)
            let method = u16(cursor + 10)
            let compressed = Int(u32(cursor + 20))
            let expanded = Int(u32(cursor + 24))
            let nameLength = Int(u16(cursor + 28))
            let extraLength = Int(u16(cursor + 30))
            let commentLength = Int(u16(cursor + 32))
            let nameStart = cursor + 46
            let next = nameStart + nameLength + extraLength + commentLength
            let offset = Int(u32(cursor + 42))
            expandedTotal += expanded
            guard next <= end, (1...1_024).contains(nameLength), offset < central,
                  extraLength == 0, commentLength == 0,
                  flags & ~UInt16(0x080e) == 0, method == 0 || method == 8,
                  compressed <= data.count, expanded <= Self.maxMember, expandedTotal <= Self.maxExpanded else {
                throw InstallerFailure.archive
            }

            let name = data.subdata(in: nameStart..<(nameStart + nameLength))
            guard let raw = String(data: name, encoding: .utf8) else { throw InstallerFailure.archive }
            let isFolder = raw.hasSuffix("/")
            let path = isFolder ? String(raw.dropLast()) : raw
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.first == "Sprint.app", parts.allSatisfy(validComponent),
                  parts.count <= 64, parts.count > 1 || isFolder else { throw InstallerFailure.archive }

            let creator = u16(cursor + 4) >> 8
            let attributes = u32(cursor + 38)
            let mode = (creator == 3 || creator == 19) ? UInt16(attributes >> 16) : 0
            let type = mode & 0o170000
            let kind: Kind
            if isFolder {
                guard type == 0 || type == 0o040000, expanded == 0 else { throw InstallerFailure.archive }
                kind = .directory
            } else if type == 0o120000 {
                guard (1...1_024).contains(expanded) else { throw InstallerFailure.archive }
                kind = .link
            } else {
                guard type == 0 || type == 0o100000 else { throw InstallerFailure.archive }
                kind = .file
            }

            entries.append(Entry(path: path, name: name, kind: kind, mode: mode,
                                 flags: flags, method: method, crc: u32(cursor + 16),
                                 compressed: compressed, expanded: expanded, offset: offset))
            cursor = next
        }
        guard cursor == end else { throw InstallerFailure.archive }
        return (entries, central)
    }

    private func payload(_ entry: Entry, endingAt end: Int) throws -> Range<Int> {
        let start = entry.offset
        guard start + 30 <= end, u32(start) == 0x0403_4b50,
              u16(start + 6) == entry.flags, u16(start + 8) == entry.method, u16(start + 28) == 0 else {
            throw InstallerFailure.archive
        }
        let nameStart = start + 30
        let nameEnd = nameStart + Int(u16(start + 26))
        let payload = nameEnd + Int(u16(start + 28))
        let payloadEnd = payload + entry.compressed
        guard payloadEnd <= end, data[nameStart..<nameEnd].elementsEqual(entry.name) else {
            throw InstallerFailure.archive
        }
        if entry.flags & 8 == 0 {
            guard payloadEnd == end, u32(start + 14) == entry.crc,
                  Int(u32(start + 18)) == entry.compressed, Int(u32(start + 22)) == entry.expanded else {
                throw InstallerFailure.archive
            }
        } else {
            let descriptor: Int
            switch end - payloadEnd {
            case 12: descriptor = payloadEnd
            case 16 where u32(payloadEnd) == 0x0807_4b50: descriptor = payloadEnd + 4
            default: throw InstallerFailure.archive
            }
            guard u32(descriptor) == entry.crc, Int(u32(descriptor + 4)) == entry.compressed,
                  Int(u32(descriptor + 8)) == entry.expanded else { throw InstallerFailure.archive }
        }
        return payload..<payloadEnd
    }

    private func expand(_ entry: Entry, range: Range<Int>) throws -> Data {
        let expanded: Data
        if entry.method == 0 {
            guard entry.compressed == entry.expanded else { throw InstallerFailure.archive }
            expanded = data.subdata(in: range)
        } else {
            guard !range.isEmpty else { throw InstallerFailure.archive }
            var output = Data(count: entry.expanded + 1)
            try data.withUnsafeBytes { source in
                try output.withUnsafeMutableBytes { destination in
                    guard let input = source.bindMemory(to: UInt8.self).baseAddress,
                          let buffer = destination.bindMemory(to: UInt8.self).baseAddress else {
                        throw InstallerFailure.archive
                    }
                    var stream = compression_stream(
                        dst_ptr: buffer, dst_size: destination.count,
                        src_ptr: input.advanced(by: range.lowerBound), src_size: range.count,
                        state: nil
                    )
                    guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                        throw InstallerFailure.archive
                    }
                    defer { compression_stream_destroy(&stream) }
                    stream.src_ptr = input.advanced(by: range.lowerBound)
                    stream.src_size = range.count
                    stream.dst_ptr = buffer
                    stream.dst_size = destination.count
                    while true {
                        let previousInput = stream.src_size
                        let previousOutput = stream.dst_size
                        let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                        if status == COMPRESSION_STATUS_END {
                            guard stream.src_size == 0, stream.dst_size == 1 else { throw InstallerFailure.archive }
                            break
                        }
                        guard status == COMPRESSION_STATUS_OK, stream.dst_size > 0,
                              previousInput != stream.src_size || previousOutput != stream.dst_size else {
                            throw InstallerFailure.archive
                        }
                    }
                }
            }
            output.removeLast()
            expanded = output
        }
        guard Self.crc32(expanded) == entry.crc else { throw InstallerFailure.archive }
        return expanded
    }

    private func folderPaths(_ entries: [Entry]) throws -> Set<String> {
        var spellings: [String: String] = [:]
        var folders: Set<String> = []
        var members: Set<String> = []
        var leaves: Set<String> = []
        for entry in entries {
            let parts = entry.path.split(separator: "/")
            guard members.insert(entry.path).inserted else { throw InstallerFailure.archive }
            for index in parts.indices {
                let path = parts[...index].joined(separator: "/")
                let folded = path.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    .precomposedStringWithCanonicalMapping
                if let recorded = spellings[folded], !recorded.utf8.elementsEqual(path.utf8) {
                    throw InstallerFailure.archive
                }
                spellings[folded] = path
                if index + 1 < parts.count || entry.kind == .directory {
                    folders.insert(path)
                } else {
                    leaves.insert(path)
                }
            }
        }
        guard folders.isDisjoint(with: leaves), folders.contains("Sprint.app") else { throw InstallerFailure.archive }
        return folders
    }

    private func validComponent(_ part: Substring) -> Bool {
        !part.isEmpty && part != "." && part != ".." && part.utf8.count <= 255 &&
            !part.unicodeScalars.contains { $0.value < 32 || $0 == "\\" || $0 == ":" || $0.value == 127 }
    }

    private func validLink(_ target: String, at path: String) -> Bool {
        var parentDepth = path.split(separator: "/").count - 1
        var reachedChild = false
        for part in target.split(separator: "/", omittingEmptySubsequences: false) {
            if part == ".." {
                guard !reachedChild, parentDepth > 1 else { return false }
                parentDepth -= 1
            } else {
                guard validComponent(part) else { return false }
                reachedChild = true
            }
        }
        return reachedChild
    }

    private func canonicalPath(_ url: URL) -> String? {
        guard let pointer = realpath(url.path, nil) else { return nil }
        defer { free(pointer) }
        return String(validatingUTF8: pointer)
    }

    private func u16(_ offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    private func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }

    private static let crcTable: [UInt32] = (0..<256).map { entry in
        var value = UInt32(entry)
        for _ in 0..<8 {
            value = value & 1 == 0 ? value >> 1 : (value >> 1) ^ 0xedb8_8320
        }
        return value
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc = (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 0xff)]
        }
        return ~crc
    }
}
