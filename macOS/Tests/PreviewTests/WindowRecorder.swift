import AppKit
import CoreImage
import ScreenCaptureKit
import os

/// Records one synthetic preview window. The caller owns its lifetime and output directory.
@MainActor final class WindowRecorder {
    private enum RecordingError: Error { case missingWindow, noFrames }
    private var stream: SCStream?
    private let frames: WindowFrames

    private init(stream: SCStream, frames: WindowFrames) {
        self.stream = stream
        self.frames = frames
    }

    static func start(window: NSWindow, directory: URL) async throws -> WindowRecorder {
        let id = CGWindowID(window.windowNumber)
        let content = try await SCShareableContent.currentProcess
        guard let preview = content.windows.first(where: { $0.windowID == id }) else {
            throw RecordingError.missingWindow
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = SCStreamConfiguration()
        // Match the native Retina backing surface. Fractional capture softens fine type.
        config.width = Int(window.frame.width * 2)
        config.height = Int(window.frame.height * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 5
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.ignoreShadowsSingleWindow = true
        config.includeChildWindows = false
        config.showsCursor = false
        config.showMouseClicks = false
        config.capturesAudio = false
        config.captureMicrophone = false

        let frames = WindowFrames(directory: directory)
        let stream = SCStream(
            filter: SCContentFilter(desktopIndependentWindow: preview),
            configuration: config, delegate: frames)
        try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.queue)
        try await stream.startCapture()
        let recorder = WindowRecorder(stream: stream, frames: frames)
        // Let the first image land before the caller starts animating.
        for _ in 0..<100 {
            if try frames.queue.sync(execute: { try frames.hasImage() }) { return recorder }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw RecordingError.noFrames
    }

    func stop() async throws {
        guard let stream else { return }
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        try await stream.stopCapture()
        self.stream = nil
        try frames.queue.sync { try frames.finish(at: end) }
    }

    deinit { stream?.stopCapture(completionHandler: nil) }
}

/// Keep sample times ordered, but compress up to four frames concurrently so PNG
/// encoding does not block the next display refresh or retain an unbounded queue.
private final class WindowFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "SprintPreview.WindowFrames", qos: .userInitiated)
    private let directory: URL
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var timestamps: [Int64] = []
    private let failure = OSAllocatedUnfairLock<Error?>(initialState: nil)
    private let slots = DispatchSemaphore(value: 4)
    private let writes = DispatchGroup()

    init(directory: URL) { self.directory = directory }

    func hasImage() throws -> Bool {
        if let error = failure.withLock({ $0 }) { throw error }
        return !timestamps.isEmpty
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        failure.withLock { $0 = error }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType)
    {
        guard failure.withLock({ $0 == nil }), type == .screen, sample.isValid,
            let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let raw = info.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw),
            status == .complete || status == .started, let pixels = sample.imageBuffer
        else { return }
        let time =
            (info.first?[.displayTime] as? UInt64).map(CMClockMakeHostTimeFromSystemUnits)
            ?? sample.presentationTimeStamp
        guard time.isNumeric else { return }
        let ms = time.convertScale(1000, method: .roundHalfAwayFromZero).value
        if let last = timestamps.last, ms <= last { return }
        slots.wait()
        let image = CIImage(cvPixelBuffer: pixels)
        let file = directory.appendingPathComponent(name(timestamps.count))
        timestamps.append(ms)
        DispatchQueue.global(qos: .userInitiated).async(group: writes) { [self] in
            defer { slots.signal() }
            do {
                try context.writePNGRepresentation(
                    of: image, to: file, format: .RGBA8, colorSpace: colorSpace)
            } catch { failure.withLock { $0 = error } }
        }
    }

    func finish(at end: CMTime) throws {
        writes.wait()
        if let error = failure.withLock({ $0 }) { throw error }
        // Idle and dropped samples extend the preceding frame, including the final hold.
        let times = timestamps + [end.convertScale(1000, method: .roundHalfAwayFromZero).value]
        let manifest = timestamps.indices.map { i in
            "\(name(i)) \(max(1, times[i + 1] - times[i]))\n"
        }.joined()
        try manifest.write(
            to: directory.appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
    }

    private func name(_ index: Int) -> String { String(format: "%04d.png", index) }
}
