import RyokuDesign
import SwiftUI
import XCTest

@testable import SprintPreview

private final class FocusWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

@MainActor private final class ButtonFocus: ObservableObject {
    @Published var active = true
}

private struct FocusButtons: View {
    @ObservedObject var focus: ButtonFocus

    var body: some View {
        HStack(spacing: 0) {
            PreferencesAction(title: "Reset section", symbol: "arrow.counterclockwise") {}
                .frame(width: 144)
            Button(role: .destructive) {
            } label: {
                Label("Forget all", systemImage: "trash")
            }
            .buttonStyle(RyokuActionStyle(.destructive)).frame(width: 144)
            Button("Refresh", systemImage: "arrow.clockwise") {}
                .buttonStyle(RyokuActionStyle(.icon)).frame(width: 144)
            Button("Install", systemImage: "arrow.down.circle") {}
                .buttonStyle(RyokuActionStyle(.prominent)).frame(width: 144)
        }
        .frame(height: 64)
        .background(Color(nsColor: .windowBackgroundColor))
        .ryokuTheme()
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.appearsActive, focus.active)
    }
}

extension PanelPreviewTests {
    @MainActor func testGlassButtonFocus() async throws {
        guard let path = ProcessInfo.processInfo.environment["SPRINT_PREVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SPRINT_PREVIEW_DIR to test button colors in a graphical session.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let edge = try XCTUnwrap(NSScreen.screens.map(\.frame).min { $0.minY < $1.minY })
        let focus = ButtonFocus()
        let host = NSHostingController(rootView: FocusButtons(focus: focus))
        host.sizingOptions = []
        let size = CGSize(width: 576, height: 64)
        let window = FocusWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
            backing: .buffered, defer: false)
        let other = FocusWindow(
            contentRect: CGRect(x: edge.maxX - 8, y: edge.minY - 24, width: 32, height: 32),
            styleMask: .borderless, backing: .buffered, defer: false)
        defer {
            window.close()
            other.close()
        }
        window.contentViewController = host
        window.setContentSize(size)
        window.setFrameOrigin(CGPoint(x: edge.minX + 8 - size.width, y: edge.minY + 8 - size.height))
        for item in [window, other] {
            item.isReleasedWhenClosed = false
            item.ignoresMouseEvents = true
            item.hasShadow = false
            item.animationBehavior = .none
            item.orderBack(nil)
        }
        host.view.layoutSubtreeIfNeeded()

        for dark in [true, false] {
            let theme = dark ? "dark" : "light"
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            @MainActor func frame(_ phase: String, after ms: Int) async throws -> NSBitmapImageRep {
                try await Task.sleep(for: .milliseconds(ms))
                let image = try await snapshot(window)
                let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                try data.write(to: output.appendingPathComponent("buttons-\(theme)-\(phase).png"))
                return image
            }

            window.makeKey()
            let baseline = try await frame("active", after: 560)
            other.makeKey()
            focus.active = false
            let losing = try await frame("losing", after: 65)
            let inactive = try await frame("inactive", after: 400)
            window.makeKey()
            focus.active = true
            let gaining = try await frame("gaining", after: 65)
            let active = try await frame("restored", after: 400)

            for (index, name) in ["reset", "destructive", "icon", "prominent"].enumerated() {
                let initial = try baseline.buttonColors(index)
                XCTAssertGreaterThan(delta(initial.ink, initial.surface), 0.2, "\(theme) \(name) missing ink")
                for (phase, image) in [
                    ("losing", losing), ("inactive", inactive), ("gaining", gaining), ("restored", active),
                ] {
                    let sample = try image.buttonColors(index)
                    let note = "\(theme) \(name) \(phase)"
                    XCTAssertLessThan(delta(sample.surface, initial.surface), 0.03, "\(note) surface")
                    XCTAssertLessThan(delta(sample.ink, initial.ink), 0.08, "\(note) ink")
                }
            }
        }
    }
}

private typealias RGB = SIMD3<Double>

private func delta(_ a: RGB, _ b: RGB) -> Double {
    let d = a - b
    return max(abs(d.x), abs(d.y), abs(d.z))
}

extension NSBitmapImageRep {
    fileprivate func buttonColors(_ index: Int) throws -> (surface: RGB, ink: RGB) {
        // snapshot(_:) is 2×. Sample a clear strip below the label, away from the capsule stroke.
        func pixel(_ x: Int, _ y: Int) throws -> RGB {
            let color = try XCTUnwrap(colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            return RGB(Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
        }
        let x = (72 + 144 * index) * 2
        let y = pixelsHigh / 2
        let strip = try (-8...8).map { try pixel(x + $0, y + 22) }
        let surface = strip.reduce(.zero, +) / Double(strip.count)
        // Average glyph interiors rather than a single antialiased edge. The icon has no title.
        let center = index == 2 ? x : x + 18
        var glyph: [RGB] = []
        for row in -12...12 {
            for col in -12...12 { glyph.append(try pixel(center + col, y + row)) }
        }
        glyph.sort { delta($0, surface) > delta($1, surface) }
        return (surface, glyph.prefix(24).reduce(.zero, +) / 24)
    }
}
