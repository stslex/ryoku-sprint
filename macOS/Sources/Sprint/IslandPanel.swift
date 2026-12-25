import AppKit
import RyokuDesign
import SwiftUI

/// The idle window is only as big as the capsule. It never becomes key or
/// intercepts clicks in the rest of the future menu's frame.
@MainActor final class IslandPanel: NSPanel {
    private let store: Store
    private let hover = IslandHover()
    private var pending: Task<Void, Never>?
    var onOpen: (CGRect) -> Void = { _ in }
    var expanded: Bool { hover.expanded }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(store: Store) {
        self.store = store
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        animationBehavior = .none
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isRestorable = false
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let host = NSHostingController(
            rootView: IslandRoot(
                store: store, hover: hover,
                onHover: { [weak self] inside in self?.track(inside) },
                onOpen: { [weak self] rect in self?.onOpen(rect) }))
        host.sizingOptions = []
        host.safeAreaRegions = []
        contentViewController = host
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    func display(in layout: IslandLayout) {
        guard !isVisible || hover.layout != layout else { return }
        pending?.cancel()
        hover.expanded = false
        hover.layout = layout
        setFrame(layout.rect(expanded: false), display: false)
        contentView?.layoutSubtreeIfNeeded()
        orderFrontRegardless()
    }

    func hideIsland() {
        pending?.cancel()
        orderOut(nil)
        hover.expanded = false
    }

    private func track(_ inside: Bool) {
        pending?.cancel()
        guard inside != expanded, isVisible else { return }
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(inside ? 115 : 170)) } catch { return }
            guard let self, isVisible else { return }
            setExpanded(inside)
        }
    }

    func setExpanded(_ value: Bool) {
        guard value != expanded, isVisible else { return }
        if value {
            setFrame(hover.layout.rect(expanded: true), display: false)
            contentView?.layoutSubtreeIfNeeded()
        }
        let animate =
            store.options.flag("animateTabs", true)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let resize = Animation.timingCurve(0.24, 0.86, 0.26, 1, duration: value ? 0.26 : 0.20)
        withAnimation(animate ? resize : nil, completionCriteria: .removed) {
            hover.expanded = value
        } completion: { [weak self] in
            guard let self, !expanded, isVisible else { return }
            setFrame(hover.layout.rect(expanded: false), display: true)
        }
    }
}

@MainActor private final class IslandHover: ObservableObject {
    @Published var layout = IslandLayout.sample(IslandSelection())
    @Published var expanded = false
}

private struct IslandRoot: View {
    @ObservedObject var store: Store
    @ObservedObject var hover: IslandHover
    let onHover: (Bool) -> Void
    let onOpen: (CGRect) -> Void

    var body: some View {
        let summary = IslandSummary(store: store)
        IslandFace(summary: summary, layout: hover.layout, expanded: hover.expanded)
            .overlay {
                IslandControl(
                    label: L("Открыть Sprint", "Open Sprint") + " · " + summary.description,
                    onHover: onHover, onOpen: onOpen)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.locale, store.language.locale)
            .ryokuMotion(store.options.flag("animateTabs", true))
    }
}

/// Active-always tracking works while another application has keyboard focus.
private struct IslandControl: NSViewRepresentable {
    let label: String
    let onHover: (Bool) -> Void
    let onOpen: (CGRect) -> Void

    func makeNSView(context: Context) -> Target {
        let view = Target()
        view.isBordered = false
        view.title = ""
        view.target = view
        view.action = #selector(Target.openIsland)
        return view
    }

    func updateNSView(_ view: Target, context: Context) {
        view.setAccessibilityLabel(label)
        view.onHover = onHover
        view.onOpen = onOpen
    }

    final class Target: NSButton {
        var onHover: (Bool) -> Void = { _ in }
        var onOpen: (CGRect) -> Void = { _ in }
        private var area: NSTrackingArea?
        override func draw(_ dirtyRect: NSRect) {}
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard area == nil else { return }
            let area = NSTrackingArea(
                rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                owner: self, userInfo: nil)
            addTrackingArea(area)
            self.area = area
        }
        override func mouseEntered(with event: NSEvent) { onHover(true) }
        override func mouseExited(with event: NSEvent) { onHover(false) }
        @objc func openIsland() {
            // During hover the window already has its largest size. Only the button
            // follows the capsule's animated bounds at the instant of the click.
            guard let window else { return }
            onOpen(window.convertToScreen(convert(bounds, to: nil)))
        }
    }
}
