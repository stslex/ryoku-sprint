// swift macOS/Scripts/documentation_movie.swift <WindowRecorder directory> <Sprint.mp4>
import AVFoundation
import ImageIO

struct MovieError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

struct Frame {
    let file: URL
    let duration: CMTime

    func image() throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw MovieError("Could not decode \(file.lastPathComponent)") }
        return image
    }

    static func read(from folder: URL) throws -> [Frame] {
        let manifest = try String(contentsOf: folder.appendingPathComponent("frames.txt"), encoding: .utf8)
        return try manifest.split(whereSeparator: \.isNewline).enumerated().map { index, line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            let name = String(format: "%04d.png", index)
            guard fields.count == 2, fields[0] == name, let ms = Int32(fields[1]), ms > 0 else {
                throw MovieError("Invalid frame or duration on line \(index + 1)")
            }
            return Frame(
                file: folder.appendingPathComponent(name), duration: .init(value: Int64(ms), timescale: 1000))
        }
    }
}

func encode(_ frames: [Frame], to output: URL) async throws {
    guard let first = frames.first else { throw MovieError("No frames") }
    let image = try first.image()
    let width = image.width
    let height = image.height
    guard width.isMultiple(of: 2), height.isMultiple(of: 2) else {
        throw MovieError("H.264 requires even frame dimensions")
    }
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let pool = try CVMutablePixelBuffer.Pool(
        pixelBufferAttributes: .init(
            pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
            size: .init(width: width, height: height)))
    let folder = output.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let temporary = folder.appendingPathComponent(".\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: temporary) }
    let writer = try AVAssetWriter(outputURL: temporary, fileType: .mp4)
    writer.shouldOptimizeForNetworkUse = true
    writer.metadata = []
    writer.movieTimeScale = 1000
    let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAverageBitRateKey: 6_000_000,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoH264EntropyModeKey: AVVideoH264EntropyModeCABAC,
            ],
        ])
    input.mediaTimeScale = 1000
    input.metadata = []
    let receiver = writer.inputReceiver(for: input)
    try writer.start()
    writer.startSession(atSourceTime: .zero)
    defer { if writer.status == .writing { writer.cancelWriting() } }

    // Keep every original timestamp, including the final frame's hold. Only
    // decoded sRGB pixels enter the single video track, at native resolution.
    var time = CMTime.zero
    for (index, frame) in frames.enumerated() {
        let pixels = try autoreleasepool {
            let source = try index == 0 ? image : frame.image()
            guard source.width == width, source.height == height else {
                throw MovieError("Size changed at \(frame.file.lastPathComponent)")
            }
            var buffer = try pool.makeMutablePixelBuffer()
            try buffer.accessUnsafeMutableRawPlaneBytes { planes in
                guard let plane = planes.first, let data = plane.bytes.baseAddress,
                    let context = CGContext(
                        data: data, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: plane.properties.bytesPerRow, space: colorSpace,
                        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                            | CGImageAlphaInfo.premultipliedFirst.rawValue)
                else { throw MovieError("Could not map the pixel buffer") }
                context.setBlendMode(.copy)
                context.interpolationQuality = .none
                context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return CVReadOnlyPixelBuffer(buffer)
        }
        let sample = CMReadySampleBuffer(
            pixelBuffer: pixels, presentationTimeStamp: time, duration: frame.duration)
        try await receiver.append(.init(sample))
        time = time + frame.duration
    }
    writer.endSession(atSourceTime: time)
    receiver.finish()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? MovieError("Encoding failed") }
    guard rename(temporary.path, output.path) == 0 else { throw MovieError("Could not save the MP4") }
    print("\(frames.count) frames, \(width)×\(height), \(time.seconds) s")
}

do {
    let args = CommandLine.arguments
    guard args.count == 3, args[2].lowercased().hasSuffix(".mp4") else {
        throw MovieError("Usage: swift documentation_movie.swift <frames directory> <Sprint.mp4>")
    }
    let frames = try Frame.read(from: URL(fileURLWithPath: args[1], isDirectory: true))
    try await encode(frames, to: URL(fileURLWithPath: args[2]))
} catch {
    FileHandle.standardError.write(Data("Movie export failed: \(error)\n".utf8))
    exit(1)
}
