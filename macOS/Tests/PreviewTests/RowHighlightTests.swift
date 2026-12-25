import RyokuDesign
import SwiftUI
import XCTest

@testable import SprintPreview

private struct RowHighlightFixture: View {
    var body: some View {
        PreferencesGroup {
            Toggle("Track agents", isOn: .constant(true)).ryokuFullRow()
            RyokuRowButton(height: 40, inset: 16) {
            } label: {
                Text("Statuses")
            }.ryokuFullRow()
            Toggle("Details", isOn: .constant(false)).ryokuFullRow()
        }
        .frame(width: 240)
        .padding(20)
        .frame(width: 280, height: 164, alignment: .top)
        .background(Color(white: 0.21))
        .ryokuTheme()
        .controlSize(.small)
    }
}

extension PanelPreviewTests {
    @MainActor func testRowHighlights() async throws {
        guard let path = ProcessInfo.processInfo.environment["SPRINT_PREVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SPRINT_PREVIEW_DIR to capture pressed form rows.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let size = CGSize(width: 280, height: 164)
        let host = NSHostingController(rootView: RowHighlightFixture())
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentViewController = host
        window.setContentSize(size)
        let edge = try XCTUnwrap(NSScreen.screens.map(\.frame).min { $0.minY < $1.minY })
        window.setFrameOrigin(CGPoint(x: edge.minX + 8 - size.width, y: edge.minY + 8 - size.height))
        window.orderBack(nil)
        host.view.layoutSubtreeIfNeeded()

        @MainActor func capture(_ name: String) async throws -> NSBitmapImageRep {
            try await Task.sleep(for: .milliseconds(350))
            let image = try await snapshot(window)
            let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent("row-" + name + ".png"))
            return image
        }
        let idle = try await capture("idle")
        for (index, name) in ["first", "middle", "last"].enumerated() {
            let y = 40 + 40 * index
            func send(_ type: NSEvent.EventType) throws {
                let event = try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type, location: CGPoint(x: 140, y: 164 - y), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
                )
                window.sendEvent(event)
            }
            try send(.leftMouseDown)
            let pressed = try await capture(name)
            try send(.leftMouseUp)
            try await Task.sleep(for: .milliseconds(350))
            // Sample the empty inset outside the labels. Only the two exposed
            // corners should stay clear. Edges between rows should meet flush.
            func change(at offset: Int) throws -> CGFloat {
                let before = try XCTUnwrap(idle.colorAt(x: 44, y: (y + offset) * 2)?.usingColorSpace(.sRGB))
                let after = try XCTUnwrap(pressed.colorAt(x: 44, y: (y + offset) * 2)?.usingColorSpace(.sRGB))
                return abs(after.blueComponent - before.blueComponent)
            }
            let fill = try change(at: 0)
            XCTAssertGreaterThan(fill, 0.025, name)
            XCTAssertEqual(try change(at: -17), index == 0 ? 0 : fill, accuracy: 0.016, name)
            XCTAssertEqual(try change(at: 18), index == 2 ? 0 : fill, accuracy: 0.016, name)
        }
    }
}
