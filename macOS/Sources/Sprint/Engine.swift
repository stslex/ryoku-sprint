import Foundation

/// Framing is byte based: read() may split a Unicode scalar or return many records.
/// The only consumer is the private parent process. Never log the wire contents.
struct Records {
    private var data = Data()
    mutating func append(_ bytes: Data, receive: (Object?) -> Void) {
        data.append(bytes)
        var start = data.startIndex
        while let end = data[start...].firstIndex(of: 10) {
            let frame = data[start..<end]
            receive((try? JSONSerialization.jsonObject(with: frame)) as? Object)
            start = end + 1
        }
        if start > data.startIndex { data = Data(data[start...]) }
    }
}

@MainActor final class Engine {
    private let output = DispatchQueue(label: "sprint.engine.write", qos: .userInitiated)
    private var process: Process?
    private var input: FileHandle?
    var running: Bool { process?.isRunning == true && input != nil }
    var received: ((Object?) -> Void)?
    var stopped: (() -> Void)?

    func start(url: URL? = Bundle.main.url(forAuxiliaryExecutable: "sprintctl")) throws {
        guard process == nil else { return }
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        let task = Process()
        let source = Pipe()
        let sink = Pipe()
        task.executableURL = url
        task.arguments = ["watch"]
        task.standardInput = source
        task.standardOutput = sink
        task.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        let paths = [
            "/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin",
            ".local/bin", ".cargo/bin", ".bun/bin", ".npm-global/bin",
        ].map {
            $0.hasPrefix("/") ? $0 : NSHomeDirectory() + "/" + $0
        }
        env["PATH"] =
            (paths + (env["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") })
            .joined(separator: ":")
        task.environment = env
        try task.run()
        process = task
        input = source.fileHandleForWriting
        let file = sink.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var records = Records()
            // FileHandle.read(upToCount:) can block on pipes until its buffer
            // fills or the writer exits. A quiet watch still needs immediate UI.
            while true {
                let chunk = file.availableData
                if chunk.isEmpty { break }
                records.append(chunk) { value in
                    DispatchQueue.main.async { [weak self] in
                        guard self?.process === task else { return }
                        self?.received?(value)
                    }
                }
            }
            task.waitUntilExit()
            DispatchQueue.main.async { [weak self] in
                guard self?.process === task else { return }
                self?.input = nil
                self?.process = nil
                self?.stopped?()
            }
        }
    }

    @discardableResult func send(_ line: String) -> Bool {
        guard running, let input, !line.contains("\n"), !line.contains("\r") else { return false }
        let bytes = Data((line + "\n").utf8)
        output.async { try? input.write(contentsOf: bytes) }
        return true
    }

    func quit() {
        guard let handle = input else { return }
        send("quit")
        input = nil
        output.async { try? handle.close() }
    }

    func drain() async -> Bool {
        quit()
        for _ in 0..<100 {
            if process == nil { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return process == nil
    }
}
extension Object {
    var wire: String? {
        guard JSONSerialization.isValidJSONObject(self),
            let bytes = try? JSONSerialization.data(withJSONObject: self, options: .withoutEscapingSlashes)
        else { return nil }
        return String(data: bytes, encoding: .utf8)
    }
}
