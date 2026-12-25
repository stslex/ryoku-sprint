import RyokuDesign
import SwiftUI
import XCTest

@testable import SprintPreview

@MainActor private final class ControlState: ObservableObject {
    @Published var approvalMode = "all"
    @Published var active = true
}

private struct ControlFixture: View {
    @ObservedObject var state: ControlState

    var body: some View {
        VStack(spacing: 0) {
            GlassSegments(
                "Одобрения", choices: [("all", "Все ревьюеры"), ("fixed", "Заданный порог")],
                selection: $state.approvalMode
            ).frame(height: 64)
            GlassTabs(
                [
                    RyokuTab(id: 0, title: "Задачи", symbol: "checklist", count: 5),
                    RyokuTab(id: 1, title: "Агенты", symbol: "cpu", count: 3),
                ],
                selection: Binding(
                    get: { state.approvalMode == "all" ? 0 : 1 },
                    set: { state.approvalMode = $0 == 0 ? "all" : "fixed" })
            ).frame(height: 64)
        }
        // Two 200 pt slots and 3 pt track insets. Keep text and plate probes separate.
        .frame(width: 406).padding(.horizontal, 17)
        .background(Color(nsColor: .windowBackgroundColor))
        .ryokuTheme()
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.appearsActive, state.active)
        .animation(.smooth(duration: 0.7), value: state.approvalMode)
    }
}

extension PanelPreviewTests {
    @MainActor func testAppearanceTabs() async throws {
        guard let path = ProcessInfo.processInfo.environment["SPRINT_PREVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SPRINT_PREVIEW_DIR to test the Appearance tab controls.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let store = Store()
        store.language = .english
        store.start()
        let size = CGSize(width: 496, height: 224)
        let host = NSHostingController(
            rootView: AppearancePreview(store: store).ryokuTheme()
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor)))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.close()
            store.engine.quit()
            store.language = .system
        }
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentViewController = host
        window.setContentSize(size)
        let edge = try XCTUnwrap(NSScreen.screens.first).frame
        window.setFrameOrigin(CGPoint(x: edge.minX + 8 - size.width, y: edge.minY + 8 - size.height))
        window.orderBack(nil)
        host.view.layoutSubtreeIfNeeded()

        func select(_ name: String) throws {
            let tabs = store.dashboard.tabs
            let index = try XCTUnwrap(tabs.firstIndex { $0.title == name })
            let width = (size.width - 6) / CGFloat(tabs.count)
            let point = CGPoint(x: 3 + (CGFloat(index) + 0.5) * width, y: size.height - 21)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let click = try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                        pressure: type == .leftMouseDown ? 1 : 0))
                window.sendEvent(click)
            }
        }
        func capture(_ name: String, selected: String? = nil, after ms: Int = 560) async throws {
            try await Task.sleep(for: .milliseconds(ms))
            let image = try await snapshot(window)
            let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent("tabs-" + name + ".png"))
            if let selected, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                // Sample the plate before the first label or symbol in each slot.
                let tabs = store.dashboard.tabs
                let width = (size.width - 6) / CGFloat(tabs.count)
                let levels = try tabs.indices.map { index in
                    try image.level(Int(22 + CGFloat(index) * width), 21)
                }
                let brightest = try XCTUnwrap(levels.indices.max { levels[$0] < levels[$1] })
                XCTAssertEqual(tabs[brightest].title, selected, name)
            }
        }
        try await capture("issues", selected: "Issues")
        try select("Agents")
        try await Task.sleep(for: .milliseconds(90))
        try select("PR")
        try await capture("retarget", after: 70)
        try await capture("pr", selected: "PR")
        try select("Agents")
        try await capture("agents", selected: "Agents")
        XCTAssertEqual(store.tab, 0, "The preview must not switch the actual panel")
        store.choose(2)
        store.patch(["tabOrder": ["agents", "pulls", "issues"]])
        try await capture("reordered", selected: "Agents")
        store.patch(["showAgents": false])
        try await capture("hidden", selected: "PR")
        XCTAssertFalse(store.dashboard.tabOrder.contains(2))
        try select("Issues")
        try await capture("back", selected: "Issues")
        XCTAssertEqual(store.tab, 1, "The actual panel still shows the first remaining tab")
    }

    @MainActor func testGlassControlTransitions() async throws {
        guard let path = ProcessInfo.processInfo.environment["SPRINT_PREVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SPRINT_PREVIEW_DIR to capture control transitions.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let state = ControlState()
        let host = NSHostingController(rootView: ControlFixture(state: state))
        host.sizingOptions = []
        let size = CGSize(width: 440, height: 128)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.hasShadow = false
        window.contentViewController = host
        window.setContentSize(size)
        let edge = try XCTUnwrap(NSScreen.screens.map(\.frame).min { $0.minY < $1.minY })
        window.setFrameOrigin(CGPoint(x: edge.minX + 8 - size.width, y: edge.minY + 8 - size.height))

        for dark in [true, false] {
            let theme = dark ? "dark" : "light"
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            if !window.isVisible { window.orderBack(nil) }
            host.view.layoutSubtreeIfNeeded()
            @MainActor func frame(_ name: String, after ms: Int) async throws -> NSBitmapImageRep {
                try await Task.sleep(for: .milliseconds(ms))
                let image = try await snapshot(window)
                let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                try data.write(to: output.appendingPathComponent("controls-\(theme)-\(name).png"))
                return image
            }

            let opening = try await frame("opening", after: 80)
            let initial = try await frame("initial", after: 560)
            state.active = false
            let inactive = try await frame("inactive", after: 45)
            state.active = true
            let focused = try await frame("focused", after: 45)
            try await Task.sleep(for: .milliseconds(150))
            let start = ContinuousClock.now
            state.approvalMode = dark ? "fixed" : "all"
            let early = try await frame("start", after: 32)
            let elapsed = start.duration(to: .now)
            let moving = try await frame("moving", after: 62)
            let landed = try await frame("landed", after: 760)

            for y in [32, 96] {
                for x in [120, 320] {
                    let reference = try initial.textInk(x, y, dark: dark)
                    for (phase, image) in [
                        ("opening", opening), ("inactive", inactive), ("focused", focused),
                    ] {
                        XCTAssertEqual(
                            try image.textInk(x, y, dark: dark), reference, accuracy: 0.16,
                            "Label changed at (\(x), \(y)) in \(theme) during \(phase)")
                    }
                }
                let before = try initial.plateBalance(y)
                let after = try landed.plateBalance(y)
                for x in [9, 431] {
                    for snapshot in [early, moving] {
                        XCTAssertEqual(
                            try snapshot.level(x, y), try initial.level(x, y), accuracy: 0.01,
                            "Selection escaped the track at \(x), \(y)")
                    }
                }
                if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency { continue }
                XCTAssertGreaterThan(abs(before - after), 0.025, "No glass movement in \(theme), y=\(y)")
                // A slow compositor may already have passed the midpoint when the first shot returns.
                if elapsed < .milliseconds(130), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    let first = try early.plateBalance(y)
                    XCTAssertLessThan(abs(first - before), abs(first - after), "Glass jumped at y=\(y)")
                }
            }
        }
    }
}

extension NSBitmapImageRep {
    // snapshot(_:) captures at 2×. Sample a percentile of glyph interiors, not one antialiased edge.
    fileprivate func textInk(_ x: Int, _ y: Int, dark: Bool) throws -> CGFloat {
        var values: [CGFloat] = []
        for i in -32...32 {
            for j in -11...11 {
                let color = try XCTUnwrap(colorAt(x: 2 * x + i, y: 2 * y + j)?.usingColorSpace(.sRGB))
                values.append(dark ? color.greenComponent : 1 - color.greenComponent)
            }
        }
        return values.sorted()[values.count * 95 / 100]
    }

    // Compare the surface on either side of the labels, independent of material brightness.
    fileprivate func level(_ x: Int, _ y: Int) throws -> CGFloat {
        let pixels = try (-6...6).map { offset in
            try XCTUnwrap(colorAt(x: x * 2 + offset, y: y * 2)?.usingColorSpace(.sRGB)).greenComponent
        }
        return pixels.reduce(0, +) / CGFloat(pixels.count)
    }
    fileprivate func plateBalance(_ y: Int) throws -> CGFloat {
        try level(50, y) - level(390, y)
    }
}
