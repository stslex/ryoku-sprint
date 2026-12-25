import CoreImage
import RyokuDesign
import SwiftUI
import XCTest

@testable import SprintPreview

/// Capture only the mock executable's finite, scripted scenes. The wallpaper is
/// the same one used in Overview and never comes from the user's desktop.
private final class IslandStage: ObservableObject {
    @Published var hover = false
    @Published var menu = false
    @Published var closing = false
}

private struct DemoDesktop: View {
    @ObservedObject var store: Store
    @ObservedObject var stage: IslandStage
    let updates: Updates

    var body: some View {
        let docked = store.indicatorMode == .island
        let layout = IslandLayout.sample(store.islandSelection, camera: 136, height: 32)
        ZStack(alignment: .top) {
            DesktopWallpaper().saturation(0.82).brightness(-0.15)
            if docked {
                Rectangle().fill(.ultraThinMaterial).frame(height: layout.barHeight)
                IslandFace(summary: IslandSummary(store: store), layout: layout, expanded: stage.hover)
                    .opacity(stage.menu || stage.closing ? 0 : 1)
            }
            MenuSurface(
                store: store, updates: updates, presented: !docked || stage.menu, origin: .top,
                sourceSize: stage.closing ? layout.compactSize : layout.expandedSize,
                lift: docked ? layout.barHeight : 0, island: docked ? layout : nil
            )
            .frame(width: 456, height: 594)
            .padding(.top, docked ? layout.barHeight : 26)
            .opacity(!docked || stage.menu || stage.closing ? 1 : 0)
        }
        .ryokuTheme()
    }
}

extension PanelPreviewTests {
    @MainActor func testDocumentationMedia() async throws {
        guard let path = ProcessInfo.processInfo.environment["SPRINT_MEDIA_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SPRINT_MEDIA_DIR to export the documentation scenes.")
        }
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let store = Store()
        let updates = Updates()
        let stage = IslandStage()
        let route = SettingsRoute()
        store.language = .english
        store.start()
        defer {
            store.engine.quit()
            store.language = .system
        }
        let edge = try XCTUnwrap(
            NSScreen.screens.first { $0.backingScaleFactor == 2 }, "The guide requires a Retina display."
        ).frame
        @MainActor func present<Content: View>(_ view: Content, width: CGFloat, height: CGFloat) -> NSWindow {
            // Each size gets a fresh surface so capture never scales an earlier frame.
            let frame = CGRect(
                x: edge.minX + 8 - width, y: edge.minY + 8 - height, width: width, height: height)
            let window = NSWindow(
                contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.ignoresMouseEvents = true
            window.hasShadow = false
            window.animationBehavior = .none
            window.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingController(rootView: view.frame(width: width, height: height))
            host.sizingOptions = []
            window.contentViewController = host
            window.setFrame(frame, display: true)
            window.orderBack(nil)
            XCTAssertEqual(window.backingScaleFactor, 2)
            host.view.layoutSubtreeIfNeeded()
            return window
        }
        func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
        let context = CIContext(options: [.cacheIntermediates: false])
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        @MainActor func still(_ name: String, _ window: NSWindow) async throws {
            try await pause(650)
            let capture = try await snapshot(window)
            let image = try XCTUnwrap(capture.cgImage)
            try context.writePNGRepresentation(
                of: CIImage(cgImage: image), to: output.appendingPathComponent(name + ".png"),
                format: .RGBA8, colorSpace: srgb)
        }
        @MainActor func record(_ name: String, _ window: NSWindow, actions: () async throws -> Void)
            async throws
        {
            let directory = output.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await pause(650)
            let recorder = try await WindowRecorder.start(window: window, directory: directory)
            do { try await actions() } catch {
                try? await recorder.stop()
                throw error
            }
            try await recorder.stop()
        }

        let panel = present(
            DemoDesktop(store: store, stage: stage, updates: updates), width: 520, height: 646)
        defer { panel.close() }
        try await still("panel", panel)
        try await record("panel", panel) {
            try await pause(1000)
            store.toggle(try XCTUnwrap(store.dashboard.tasks.first).key)
            try await pause(1700)
            store.choose(1)
            try await pause(850)
            store.toggle(try XCTUnwrap(store.dashboard.pulls.first).key)
            try await pause(1650)
            store.choose(2)
            try await pause(900)
            let running = try XCTUnwrap(store.dashboard.agents.first { $0.str("state") == "running" })
            store.toggle(running.key)
            try await pause(1150)
            store.command("agents")
            try await pause(1300)
            store.views[0] = TabState()
            store.choose(0)
            try await pause(800)
        }

        store.engine.show(.normal, reset: true)
        store.views = Array(repeating: TabState(), count: 4)
        store.choose(1)
        store.toggle(try XCTUnwrap(store.dashboard.pulls.first).key)
        for dark in [true, false] {
            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            try await still(dark ? "review-dark" : "review-light", panel)
        }
        store.choose(2)
        let session = try XCTUnwrap(store.dashboard.agents.first { $0.str("state") == "running" })
        store.toggle(session.key)
        store.command("agents")
        for dark in [false, true] {
            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            try await still(dark ? "session-dark" : "session-light", panel)
        }

        store.views = Array(repeating: TabState(), count: 4)
        store.engine.show(.normal, reset: true)
        try await record("progress", panel) {
            try await pause(500)
            for done in 2...3 {
                store.command("refresh")
                try await pause(1650)
                XCTAssertEqual(store.dashboard.progress?.done, done)
            }
            try await pause(650)
        }

        store.engine.show(.event, reset: true)
        store.views = Array(repeating: TabState(), count: 4)
        store.indicatorMode = .island
        try await record("island", panel) {
            try await pause(800)
            withAnimation(.timingCurve(0.24, 0.86, 0.26, 1, duration: 0.26)) { stage.hover = true }
            try await pause(1750)
            stage.menu = true
            try await pause(1800)
            stage.closing = true
            stage.menu = false
            stage.hover = false
            try await pause(500)
            stage.closing = false
            try await pause(400)
        }

        // Frame the expanded island without the empty desktop below it.
        stage.hover = true
        let island = DemoDesktop(store: store, stage: stage, updates: updates)
            .frame(width: 520, height: 646)
            .frame(width: 520, height: 180, alignment: .top).clipped()
        panel.orderOut(nil)
        let strip = present(island, width: 520, height: 180)
        defer { strip.close() }
        try await still("island-expanded", strip)
        strip.orderOut(nil)
        stage.hover = false

        store.clearHistory()
        store.notices = []
        store.indicatorMode = .island
        store.engine.show(.normal, reset: true)
        // Show a partially completed sprint in both appearance stills.
        store.engine.board.finishRefresh()
        store.engine.board.finishRefresh()
        store.dashboard = Dashboard(store.engine.board.snapshot())
        XCTAssertEqual(store.dashboard.progress?.counts, "3/5")
        let window = present(
            PreferencesView(store: store, route: route, updates: updates), width: 800, height: 780)
        defer { window.close() }
        for dark in [true, false] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for page in [SectionID.overview, .agents] {
                route.page = page
                try await still(page.rawValue + (dark ? "-dark" : "-light"), window)
            }
        }
        store.engine.show(.normal, reset: true)
        route.page = .overview
        store.indicatorMode = .menu
        try await record("settings", window) {
            try await pause(500)
            store.command("refresh")
            try await pause(1500)
            store.indicatorMode = .island
            try await pause(1500)
            route.page = .pulls
            try await pause(1100)
            store.patch(["approvalMode": "fixed"])
            try await pause(1300)
            route.page = .agents
            try await pause(1250)
            // Click the preview's "Show more" header in the 800 pt wide fixture.
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(
                    try XCTUnwrap(
                        NSEvent.mouseEvent(
                            with: type, location: CGPoint(x: 713, y: window.frame.height - 138),
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                            clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            }
            try await pause(1500)
            store.engine.show(.normal, reset: true)
            store.indicatorMode = .menu
            route.page = .overview
            try await pause(850)
        }
    }
}
