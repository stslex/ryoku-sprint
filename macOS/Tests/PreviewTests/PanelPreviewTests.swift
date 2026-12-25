import ScreenCaptureKit
import SwiftUI
import XCTest

@testable import SprintPreview

/// Opt in with SPRINT_PREVIEW_DIR pointing to a local output directory.
/// Only synthetic data and the hosted content are captured. No engine or desktop capture.
final class PanelPreviewTests: XCTestCase {
    private enum PreviewError: Error { case missingWindow(CGWindowID) }

    @MainActor func snapshot(_ window: NSWindow) async throws -> NSBitmapImageRep {
        // AppKit's cacheDisplay omits the compositor's glass and vibrant text layers.
        let id = CGWindowID(window.windowNumber)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * 2)
        configuration.height = Int(window.frame.height * 2)
        configuration.ignoreShadowsSingleWindow = true
        configuration.showsCursor = false
        // ScreenCaptureKit can advertise the window before it has a surface,
        // or invalidate a stale surface after a resize. Fetch a fresh filter.
        for attempt in 0..<5 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(150)) }
            let content = try await SCShareableContent.currentProcess
            guard let preview = content.windows.first(where: { $0.windowID == id }) else { continue }
            do {
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: preview),
                    configuration: configuration)
                return NSBitmapImageRep(cgImage: image)
            } catch {
                if attempt == 4 || Task.isCancelled { throw error }
            }
        }
        throw PreviewError.missingWindow(id)
    }

    @MainActor func testStatusPanelPresentation() async throws {
        guard let path = ProcessInfo.processInfo.environment["SPRINT_PREVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SPRINT_PREVIEW_DIR to test the native menu in a graphical session.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let store = Store()
        store.start()
        let panel = SprintPanel(store: store, updates: Updates())
        let strip = StatusStrip(metrics: store.dashboard.metrics, style: "compact")
        panel.statusStrip = strip
        defer {
            panel.dismiss()
            panel.orderOut(nil)
            store.engine.quit()
        }
        let edge = try XCTUnwrap(NSScreen.screens.map(\.frame).min { $0.minY < $1.minY })
        let visible = CGRect(x: edge.minX - 809, y: edge.minY - 819, width: 800, height: 800)
        let width = strip.title.size().width + 12
        let button = CGRect(x: visible.maxX - width, y: visible.maxY, width: width, height: 24)
        panel.present(from: button, in: visible)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.styleMask.contains(.titled))
        XCTAssertFalse(panel.isOpaque)
        try await Task.sleep(for: .milliseconds(65))
        let opening = try await snapshot(panel)
        try await Task.sleep(for: .milliseconds(520))
        XCTAssertTrue(panel.isShown && panel.isVisible)
        let opened = try await snapshot(panel)
        for (name, image) in [("native-opening", opening), ("native-panel", opened)] {
            let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        }
        XCTAssertEqual(opened.colorAt(x: 0, y: 0)?.alphaComponent, 0)
        let interior = try XCTUnwrap(opened.colorAt(x: opened.pixelsWide / 2, y: 240))
        XCTAssertGreaterThan(interior.alphaComponent, 0.1)
        // A second click while closing must cancel the deferred orderOut.
        panel.dismiss()
        try await Task.sleep(for: .milliseconds(90))
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertTrue(panel.isVisible)
        }
        panel.present(from: button, in: visible)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(panel.isShown && panel.isVisible)
        store.layer = .filters
        panel.dismiss()
        for _ in 0..<50 where panel.isVisible { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(panel.isShown || panel.isVisible)
        XCTAssertNil(store.layer)
        store.patch(["animateTabs": false])
        panel.present(from: button, in: visible)
        try await Task.sleep(for: .milliseconds(50))
        panel.dismiss()
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor func testIslandHoverClickAndReturn() async throws {
        guard let path = ProcessInfo.processInfo.environment["SPRINT_PREVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SPRINT_PREVIEW_DIR to test the island in a graphical session.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let store = Store()
        store.start()
        store.language = .russian
        store.indicatorMode = .island
        store.engine.show(.event)
        let island = IslandPanel(store: store)
        let panel = SprintPanel(store: store, updates: Updates())
        defer {
            panel.onDismiss = {}
            panel.dismiss()
            panel.orderOut(nil)
            island.hideIsland()
            island.onOpen = { _ in }
            store.engine.quit()
            store.language = .system
        }
        let edge = try XCTUnwrap(NSScreen.screens.map(\.frame).min { $0.minY < $1.minY })
        let visible = CGRect(x: edge.minX - 498, y: edge.minY - 794, width: 800, height: 800)
        let fixture = IslandLayout(
            screen: visible,
            workArea: visible.insetBy(dx: 0, dy: 34), safeTop: 32,
            left: CGRect(x: visible.minX, y: visible.maxY - 32, width: 307.5, height: 32),
            right: CGRect(x: visible.midX + 92.5, y: visible.maxY - 32, width: 307.5, height: 32),
            fallbackHeight: 22, selection: store.islandSelection)
        let layout: IslandLayout
        if ProcessInfo.processInfo.environment["SPRINT_CHECK_SCREEN_EDGE"] == "1" {
            layout = IslandLayout(try XCTUnwrap(NSScreen.screens.first), selection: store.islandSelection)
        } else {
            layout = fixture
        }
        island.onOpen = { source in
            XCTAssertEqual(source, island.frame)
            panel.present(from: source, in: layout.visible, island: layout)
            island.hideIsland()
        }
        panel.onDismiss = { island.display(in: layout) }
        func save(_ window: NSWindow, _ name: String) async throws {
            let bitmap = try await snapshot(window)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        }
        func target(in view: NSView) -> NSButton? {
            if let button = view as? NSButton { return button }
            for child in view.subviews { if let button = target(in: child) { return button } }
            return nil
        }
        func move(_ type: NSEvent.EventType, _ button: NSButton) throws {
            let event = try XCTUnwrap(
                NSEvent.enterExitEvent(
                    with: type, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: island.windowNumber,
                    context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
            if type == .mouseEntered {
                button.mouseEntered(with: event)
            } else {
                button.mouseExited(with: event)
            }
        }
        island.display(in: layout)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(island.canBecomeKey)
        XCTAssertEqual(island.frame.size, layout.compactSize)
        XCTAssertEqual(island.frame.maxY, layout.top.y)
        XCTAssertEqual(island.frame.minY, layout.visible.maxY)
        try await save(island, "island-compact")
        let button = try XCTUnwrap(target(in: XCTUnwrap(island.contentView)))
        XCTAssertEqual(button.bounds.size, layout.compactSize)
        try move(.mouseEntered, button)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(island.expanded)
        XCTAssertEqual(island.frame.size, layout.expandedSize)
        XCTAssertEqual(button.bounds.size, layout.expandedSize)
        try await save(island, "island-expanded")
        try move(.mouseExited, button)
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertFalse(island.expanded)
        XCTAssertEqual(island.frame.size, layout.compactSize)
        try move(.mouseEntered, button)
        try await Task.sleep(for: .milliseconds(470))
        button.performClick(nil)
        try await Task.sleep(for: .milliseconds(620))
        XCTAssertTrue(panel.isShown && panel.isVisible)
        XCTAssertFalse(island.isVisible)
        XCTAssertEqual(panel.frame.maxY, layout.top.y)
        try await save(panel, "island-menu")
        panel.dismiss()
        try await Task.sleep(for: .milliseconds(510))
        XCTAssertTrue(island.isVisible && !panel.isVisible)
        XCTAssertEqual(island.frame.size, layout.compactSize)
        store.language = .english
        var activation: CGRect?
        island.onOpen = { activation = $0 }
        island.setExpanded(true)
        // The window grows immediately. Its hit target still tracks the visible capsule.
        try await Task.sleep(for: .milliseconds(50))
        let current = try XCTUnwrap(button.window).convertToScreen(button.convert(button.bounds, to: nil))
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertEqual(activation, current)
        XCTAssertEqual(current.maxY, island.frame.maxY, accuracy: 1)
        XCTAssertEqual(current.midX, island.frame.midX, accuracy: 1)
        XCTAssertTrue((layout.compactSize.width...layout.expandedSize.width).contains(current.width))
        try move(.mouseEntered, button)
        try await Task.sleep(for: .milliseconds(500))
        try await save(island, "island-english")
    }

    @MainActor func testPreferencesNavigation() async throws {
        guard let path = ProcessInfo.processInfo.environment["SPRINT_PREVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SPRINT_PREVIEW_DIR to test live settings navigation.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let store = Store()
        store.language = .english
        store.start()
        let route = SettingsRoute()
        let size = CGSize(width: 800, height: 610)
        let view = PreferencesView(store: store, route: route, updates: Updates())
        let host = NSHostingController(
            rootView: view.frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor)))
        host.sizingOptions = []
        let edge = try XCTUnwrap(NSScreen.screens.first).frame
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
        window.contentViewController = host
        window.setContentSize(size)
        window.setFrameOrigin(CGPoint(x: edge.minX + 8 - size.width, y: edge.minY + 8 - size.height))
        window.orderBack(nil)
        host.view.layoutSubtreeIfNeeded()
        func frame(_ name: String, after milliseconds: Int = 640) async throws -> Data {
            try await Task.sleep(for: .milliseconds(milliseconds))
            let image = try await snapshot(window)
            let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent("navigation-" + name + ".png"), options: .atomic)
            return data
        }
        let initial = try await frame("overview")
        store.indicatorMode = .island
        let island = try await frame("island")
        XCTAssertNotEqual(initial, island)
        route.page = .bar
        let between = try await frame("transition", after: 100)
        let bar = try await frame("compact")
        XCTAssertNotEqual(island, bar)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertNotEqual(between, island)
            XCTAssertNotEqual(between, bar)
        }
        store.patch(["barStyle": "detail"])
        let labels = try await frame("labels")
        XCTAssertNotEqual(bar, labels)
        route.page = .appearance
        route.page = .connections
        let connections = try await frame("connections")
        XCTAssertNotEqual(labels, connections)
        XCTAssertTrue(store.connections.servicesByID.obj("jira").flag("configured"))
        route.page = .bar
        _ = try await frame("back")
        XCTAssertEqual(store.options.str("barStyle"), "detail")
        window.appearance = NSAppearance(named: .darkAqua)
        route.page = .pulls
        _ = try await frame("approvals-opening", after: 160)
        _ = try await frame("approvals-all")
        store.patch(["approvalMode": "fixed"])
        _ = try await frame("approvals-moving", after: 65)
        _ = try await frame("approvals-fixed")
        XCTAssertEqual(store.options.str("approvalMode"), "fixed")
        store.patch(["approvalMode": "all"])
        _ = try await frame("approvals-return", after: 95)
        _ = try await frame("approvals-back")
        XCTAssertEqual(store.options.str("approvalMode"), "all")
    }

    @MainActor func testPanelPreviews() async throws {
        guard let path = ProcessInfo.processInfo.environment["SPRINT_PREVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SPRINT_PREVIEW_DIR to export native previews.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let store = Store()
        store.start()
        defer { store.engine.quit() }
        let board = MockBoard()
        let updates = Updates()
        // Reuse a single compositor surface. Retaining a window per scene can
        // leave dozens of animated glass layers rendering during the next shot.
        let edge = try XCTUnwrap(NSScreen.screens.map(\.frame).min { $0.minY < $1.minY })
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 504, height: 690),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.hasShadow = false
        window.ignoresMouseEvents = true
        defer { window.close() }
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            func capture<V: View>(_ name: String, _ view: V, width: CGFloat = 456, height: CGFloat = 594)
                async throws
            {
                let host = NSHostingController(
                    rootView: view.frame(width: width, height: height)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .environment(\.colorScheme, dark ? .dark : .light))
                host.sizingOptions = []
                window.contentViewController = host
                defer { window.contentViewController = nil }
                window.setContentSize(NSSize(width: width, height: height))
                // Keep a small corner on screen. A single pixel may be culled after a display change.
                window.setFrameOrigin(NSPoint(x: edge.minX + 8 - width, y: edge.minY + 8 - height))
                if !window.isVisible { window.orderBack(nil) }
                host.view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(580))
                XCTAssertEqual(window.frame.size, CGSize(width: width, height: height), name)
                let bitmap = try await snapshot(window)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let file = output.appendingPathComponent(name + (dark ? "-dark.png" : "-light.png"))
                try data.write(to: file, options: .atomic)
            }
            store.language = .system
            board.scenario = .normal
            board.options.removeValue(forKey: "agentOrder")
            store.clearHistory()
            store.dashboard = Dashboard(board.snapshot())
            store.tab = 0
            store.views = Array(repeating: TabState(), count: 4)
            let panel = MenuSurface(store: store, updates: updates, presented: true, origin: .top)
            try await capture("preview", MockPanel(store: store, updates: updates), width: 504, height: 690)
            try await capture("tasks", panel)
            try await capture("narrow", panel, width: 320, height: 280)
            let advanced = MockBoard()
            advanced.finishRefresh()
            advanced.finishRefresh()
            store.dashboard = Dashboard(advanced.snapshot())
            XCTAssertEqual(store.dashboard.progress?.counts, "3/5")
            try await capture("progress", panel, height: 384)
            store.dashboard = Dashboard(board.snapshot())
            store.toggle(store.dashboard.tasks[0].key)
            try await capture("expanded", panel)
            store.tab = 1
            store.toggle(store.dashboard.pulls[0].key)
            try await capture("pulls", panel)
            store.tab = 2
            try await capture("agents", panel)
            board.options["agentOrder"] = ["running"]
            store.dashboard = Dashboard(board.snapshot())
            let running = try XCTUnwrap(store.dashboard.agents.first { $0.str("state") == "running" })
            store.toggle(running.key)
            try await capture("agent-expanded", panel)
            board.scenario = .event
            store.history = board.events().reversed().map { Notice(data: $0) }
            store.layer = .history
            try await capture("history", panel)
            store.layer = .filters
            try await capture("filters", panel)
            try await capture("filters-narrow", panel, width: 320, height: 280)
            store.tab = 0
            try await capture("editor", panel)
            store.tab = 1
            try await capture("editor-narrow", panel, width: 320, height: 280)
            store.layer = nil
            let route = SettingsRoute()
            let settings = PreferencesView(store: store, route: route, updates: updates)
            store.language = .russian
            store.indicatorMode = .island
            try await capture("settings-island-ru", settings, width: 800, height: 610)
            store.indicatorMode = .menu
            store.language = .english
            try await capture("settings", settings, width: 800, height: 610)
            for page in SectionID.allCases where page != .overview {
                route.page = page
                try await capture("settings-" + page.rawValue, settings, width: 800, height: 610)
                if page == .bar {
                    for style in ["detail", "attention"] {
                        store.patch(["barStyle": style])
                        try await capture("settings-bar-" + style, settings, width: 800, height: 610)
                    }
                    store.patch(["barStyle": "compact"])
                }
                if page == .connections {
                    store.language = .russian
                    try await capture("settings-connections-ru", settings, width: 730, height: 510)
                    store.language = .english
                }
            }
            store.tab = 0
            store.views = Array(repeating: TabState(), count: 4)
            for scene in [MockScenario.long, .setup, .loading, .empty, .offline] {
                board.scenario = scene
                store.dashboard = Dashboard(board.snapshot())
                try await capture(String(describing: scene), panel)
            }
        }
        store.language = .system
        XCTAssertTrue(store.engine.running)
    }
}
