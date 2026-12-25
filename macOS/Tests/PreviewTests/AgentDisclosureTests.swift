import SwiftUI
import XCTest

@testable import SprintPreview

extension PanelPreviewTests {
    @MainActor func testAgentDisclosures() async throws {
        guard let path = ProcessInfo.processInfo.environment["SPRINT_PREVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SPRINT_PREVIEW_DIR to test agent settings in a graphical session.")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let store = Store()
        store.language = .english
        store.start()
        let route = SettingsRoute()
        route.page = .agents
        let host = NSHostingController(
            rootView: PreferencesView(store: store, route: route, updates: Updates()))
        host.sizingOptions = []
        let size = CGSize(width: 800, height: 610)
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
        let edge = try XCTUnwrap(NSScreen.screens.map(\.frame).min { $0.minY < $1.minY })
        window.setFrameOrigin(CGPoint(x: edge.minX + 8 - size.width, y: edge.minY + 8 - size.height))
        window.orderBack(nil)
        host.view.layoutSubtreeIfNeeded()

        @MainActor @discardableResult
        func capture(_ name: String, after ms: Int = 560) async throws -> NSBitmapImageRep {
            try await Task.sleep(for: .milliseconds(ms))
            let image = try await snapshot(window)
            let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent("agents-" + name + ".png"))
            return image
        }
        func detail(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.width > size.width / 2 { return scroll }
            return view.subviews.lazy.compactMap { detail(in: $0) }.first
        }
        let top = try await capture("tracking")
        let scroll = try XCTUnwrap(detail(in: host.view))
        let clip = scroll.contentView
        let document = try XCTUnwrap(scroll.documentView)
        var viewport: CGRect { clip.convert(clip.bounds, to: nil) }
        func bottom() {
            let y = document.isFlipped ? document.bounds.maxY - clip.bounds.height : document.bounds.minY
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
        }
        func click(_ y: CGFloat, x: CGFloat? = nil) throws {
            // The default targets the gap between the label and the switch.
            let point = CGPoint(x: x ?? viewport.midX, y: y)
            XCTAssertTrue(viewport.contains(point))
            try window.sendClick(at: point)
        }
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let original = store.options
        let initialHeight = document.bounds.height
        let tracking = try XCTUnwrap(top.agentRows(in: viewport).first)
        try click(tracking)
        try await Task.sleep(for: .milliseconds(95))
        let closing = document.bounds.height
        try await capture("tracking-off")
        if animated {
            XCTAssertLessThan(closing, initialHeight)
            XCTAssertGreaterThan(closing, document.bounds.height)
        }
        var expected = original
        expected["showAgents"] = false
        XCTAssertEqual(store.options as NSDictionary, expected as NSDictionary)
        try click(tracking, x: viewport.maxX - 60)
        try await capture("tracking-on")
        XCTAssertEqual(document.bounds.height, initialHeight, accuracy: 1)
        XCTAssertEqual(clip.bounds.minY, 0, accuracy: 1)
        XCTAssertEqual(store.options as NSDictionary, original as NSDictionary)

        bottom()
        let collapsed = try await capture("collapsed")
        let height = document.bounds.height
        XCTAssertGreaterThan(height, clip.bounds.height)
        let rows = collapsed.agentRows(in: viewport)
        let statuses = try XCTUnwrap(rows.dropLast(2).last)
        let anchor = document.convert(CGPoint(x: viewport.midX, y: statuses), from: nil)
        try click(statuses)
        try await Task.sleep(for: .milliseconds(80))
        let opening = document.bounds.height
        try await capture("statuses-opening", after: 0)
        let expanded = try await capture("statuses")
        XCTAssertGreaterThan(document.bounds.height, height)
        if animated {
            XCTAssertGreaterThan(opening, height)
            XCTAssertLessThan(opening, document.bounds.height)
        }
        let header = document.convert(anchor, to: nil)
        XCTAssertGreaterThan(header.y, statuses)
        XCTAssertGreaterThanOrEqual(header.y - (document.bounds.height - height) - 21, viewport.minY - 1)
        XCTAssertTrue(viewport.contains(header), "The disclosure header scrolled out of view")
        let first = try XCTUnwrap(expanded.agentRows(in: viewport).first { $0 < header.y - 20 })
        try click(first)
        try await capture("status-changed")
        expected = original
        expected["hiddenStates"] = original.strings("hiddenStates") + ["waiting"]
        XCTAssertEqual(store.options as NSDictionary, expected as NSDictionary)

        bottom()
        let lower = try await capture("sources-collapsed")
        let sources = try XCTUnwrap(lower.agentRows(in: viewport).dropLast().last)
        let previous = document.bounds.height
        let sourceAnchor = document.convert(CGPoint(x: viewport.midX, y: sources), from: nil)
        // The last few points of the card, beyond the chevron, belong to the button.
        try click(sources, x: viewport.maxX - 27)
        try await capture("sources-opening", after: 85)
        try await capture("sources")
        let expandedHeight = document.bounds.height
        XCTAssertGreaterThan(expandedHeight, previous)
        let sourceHeader = document.convert(sourceAnchor, to: nil)
        XCTAssertGreaterThan(sourceHeader.y, sources)
        XCTAssertGreaterThanOrEqual(sourceHeader.y - (expandedHeight - previous) - 21, viewport.minY - 1)
        try click(sourceHeader.y)
        try await Task.sleep(for: .milliseconds(95))
        if animated {
            XCTAssertLessThan(document.bounds.height, expandedHeight)
            XCTAssertGreaterThan(document.bounds.height, previous)
        }
        try await capture("sources-closed")
        XCTAssertEqual(document.bounds.height, previous, accuracy: 1)
        XCTAssertEqual(store.options as NSDictionary, expected as NSDictionary)

        // Reversing while the section is moving must cancel the pending scroll.
        bottom()
        try await Task.sleep(for: .milliseconds(150))
        if animated {
            try click(sources)
            try await Task.sleep(for: .milliseconds(75))
            try click(sources)
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(document.bounds.height, previous, accuracy: 1)
            XCTAssertEqual(clip.bounds.maxY, document.bounds.maxY, accuracy: 1)
            XCTAssertEqual(store.options as NSDictionary, expected as NSDictionary)
        }

        store.patch(["animateTabs": false])
        try await Task.sleep(for: .milliseconds(180))
        let details = try XCTUnwrap(lower.agentRows(in: viewport).last)
        try click(details)
        try await Task.sleep(for: .milliseconds(120))
        let immediate = document.bounds.height
        try await capture("details")
        XCTAssertGreaterThan(immediate, previous)
        XCTAssertEqual(document.bounds.height, immediate, accuracy: 1)
        XCTAssertGreaterThan(clip.bounds.maxY, previous)
        expected["animateTabs"] = false
        XCTAssertEqual(store.options as NSDictionary, expected as NSDictionary)
    }

    @MainActor func testPanelDisclosureHits() async throws {
        guard ProcessInfo.processInfo.environment["SPRINT_PREVIEW_DIR"]?.isEmpty == false else {
            throw XCTSkip("Set SPRINT_PREVIEW_DIR to test panel clicks in a graphical session.")
        }
        _ = NSApplication.shared
        let store = Store()
        store.language = .english
        store.dashboard = Dashboard(MockBoard().snapshot())
        let group = try XCTUnwrap(store.dashboard.groups(0).first)
        let first = try XCTUnwrap(group.items.first)
        let size = CGSize(width: 456, height: 594)
        let host = NSHostingController(rootView: Panel(store: store, updates: Updates()))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.close()
            store.language = .system
        }
        window.ignoresMouseEvents = true
        window.contentViewController = host
        window.setContentSize(size)
        let edge = try XCTUnwrap(NSScreen.screens.map(\.frame).min { $0.minY < $1.minY })
        window.setFrameOrigin(CGPoint(x: edge.minX + 8 - size.width, y: edge.minY + 8 - size.height))
        window.orderBack(nil)
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(460))

        // Click inside the 10 pt row inset, then within the noninteractive details.
        let row = CGPoint(x: 12, y: size.height - 180)
        try window.sendClick(at: row)
        try await Task.sleep(for: .milliseconds(420))
        XCTAssertEqual(store.view.expanded, first.key)
        try window.sendClick(at: CGPoint(x: row.x, y: row.y - 56))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(store.view.expanded, first.key)
        try window.sendClick(at: CGPoint(x: size.width - 12, y: row.y))
        try await Task.sleep(for: .milliseconds(420))
        XCTAssertNil(store.view.expanded)

        // The entire group header should work, including the space after its badge.
        let header = CGPoint(x: size.width - 12, y: size.height - 139)
        try window.sendClick(at: header)
        try await Task.sleep(for: .milliseconds(420))
        XCTAssertEqual(store.view.folds[group.id], true)
        try window.sendClick(at: header)
        try await Task.sleep(for: .milliseconds(420))
        XCTAssertEqual(store.view.folds[group.id], false)
        XCTAssertNil(store.view.expanded)
    }
}

extension NSWindow {
    fileprivate func sendClick(at point: CGPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0))
            sendEvent(event)
        }
    }
}

extension NSBitmapImageRep {
    // Locate the rendered switch thumbs and disclosure counts in the trailing column.
    // The preview above them can change height. No fixed row offsets or system AX access.
    fileprivate func agentRows(in viewport: CGRect) -> [CGFloat] {
        var spans: [ClosedRange<Int>] = []
        for y in Int(viewport.minY)..<Int(viewport.maxY) {
            let lit = stride(from: Int(viewport.maxX) - 100, through: Int(viewport.maxX) - 42, by: 2)
                .contains { x in
                    let color = colorAt(x: x * 2, y: pixelsHigh - 1 - y * 2)?.usingColorSpace(.sRGB)
                    return (color?.greenComponent ?? 0) > 0.65
                }
            guard lit else { continue }
            if let last = spans.last, y - last.upperBound < 9 {
                spans[spans.count - 1] = last.lowerBound...y
            } else {
                spans.append(y...y)
            }
        }
        return spans.reversed().map { CGFloat($0.lowerBound + $0.upperBound) / 2 }
    }
}
