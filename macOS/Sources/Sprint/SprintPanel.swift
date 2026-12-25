import AppKit
import SwiftUI

/// AppKit uses bottom-left screen coordinates. SwiftUI uses a top-leading anchor.
struct MenuPlacement: Equatable {
    let source: CGRect
    let body: CGRect
    let frame: CGRect
    let origin: UnitPoint
    let lift: CGFloat

    init(button: CGRect, visible: CGRect, island: Bool = false) {
        let width = min(456, max(1, visible.width - 16))
        let height = min(594, max(1, visible.height - 28))
        let left = min(max(button.midX - width / 2, visible.minX + 8), visible.maxX - 8 - width)
        let top = island ? visible.maxY : min(button.minY, visible.maxY) - 6
        let box = CGRect(x: left.rounded(), y: top - height, width: width, height: height)
        source = button
        body = box
        lift = max(0, button.maxY - top)
        origin = UnitPoint(x: min(1, max(0, (button.midX - box.minX) / width)), y: 0)
        // Transparent margins keep the moving shape and its shadow inside one window.
        let margin = island ? max(22, (button.width - width) / 2 + 12) : 22
        frame = CGRect(
            x: box.minX - margin, y: box.minY - 26, width: width + margin * 2, height: height + 26 + lift)
    }
}

@MainActor private final class Presentation: ObservableObject {
    @Published var open = false
    @Published var placement: MenuPlacement?
    var strip: StatusStrip?
    var island: IslandLayout?
    var islandSize: CGSize?
    var height: CGFloat = 0
}

private struct WindowContent: View {
    @ObservedObject var state: Presentation
    let store: Store
    let updates: Updates

    var body: some View {
        if let position = state.placement {
            MenuSurface(
                store: store, updates: updates, presented: state.open, origin: position.origin,
                sourceSize: state.islandSize ?? position.source.size, lift: position.lift,
                desktop: true, island: state.island,
                strip: state.strip, onHeightChange: { state.height = $0 }
            )
            .frame(width: position.body.width, height: position.body.height)
            .padding(.top, position.lift).padding(.bottom, 26)
            .padding(.horizontal, position.body.minX - position.frame.minX)
        }
    }
}

/// A transient, nonactivating menu. Retain the hosting view so scroll positions and
/// keyboard selection survive a second click on the menu bar item.
@MainActor final class SprintPanel: NSPanel {
    private let store: Store
    private let state = Presentation()
    var statusStrip: StatusStrip?
    var onDismiss: () -> Void = {}
    private var localMouse: Any?
    private var outsideMouse: Any?
    private var opening: Task<Void, Never>?
    private var presentationID = 0
    private(set) var isShown = false
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(store: Store, updates: Updates) {
        self.store = store
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isRestorable = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        level = .popUpMenu
        let host = NSHostingController(rootView: WindowContent(state: state, store: store, updates: updates))
        host.sizingOptions = []
        host.safeAreaRegions = []
        contentViewController = host
    }

    func present(from button: NSStatusBarButton) {
        guard let window = button.window, let screen = window.screen ?? NSScreen.main else { return }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        present(from: rect, in: screen.visibleFrame)
    }

    func present(from button: CGRect, in visible: CGRect, island: IslandLayout? = nil) {
        opening?.cancel()
        presentationID += 1
        let placement = MenuPlacement(button: button, visible: visible, island: island != nil)
        state.island = island
        state.islandSize = island == nil ? nil : button.size
        state.strip = statusStrip
        state.placement = placement
        setFrame(placement.frame, display: false)
        contentView?.layoutSubtreeIfNeeded()
        isShown = true
        ignoresMouseEvents = false
        makeKeyAndOrderFront(nil)
        monitorClicks()
        // Commit the starting capsule before asking SwiftUI to expand it.
        opening = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled, isShown else { return }
            state.open = true
        }
    }

    func dismiss() {
        guard isShown else { return }
        isShown = false
        stopMonitoring()
        opening?.cancel()
        ignoresMouseEvents = true
        let animate =
            state.open && store.options.flag("animateTabs", true)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        state.strip = statusStrip
        state.islandSize = state.island?.compactSize
        guard animate else {
            state.open = false
            finishDismissal()
            return
        }
        // Wait for the rendered transition, including the handoff to the status
        // item. An interrupted close must never remove a subsequent presentation.
        withAnimation(MenuPhase.closing, completionCriteria: .removed) {
            state.open = false
        } completion: { [weak self, presentationID] in
            guard let self, self.presentationID == presentationID else { return }
            self.finishDismissal()
        }
    }

    private func finishDismissal() {
        guard !isShown else { return }
        onDismiss()
        orderOut(nil)
        store.layer = nil
    }

    override func cancelOperation(_ sender: Any?) { store.escape() }

    override func resignKey() {
        super.resignKey()
        // The status item's mouse-up action toggles the menu itself.
        if state.islandSize != nil || state.placement?.source.contains(NSEvent.mouseLocation) != true {
            dismiss()
        }
    }

    private func monitorClicks() {
        stopMonitoring()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMouse = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            guard let self, let placement = self.state.placement else { return event }
            let point = NSEvent.mouseLocation
            if self.state.islandSize == nil && placement.source.contains(point) {
                if event.window === self { self.dismiss() }
                return event
            }
            let inside = placement.body.contains(point) && point.y >= placement.body.maxY - self.state.height
            if !inside && event.window?.parent !== self { self.dismiss() }
            return event
        }
        outsideMouse = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.dismiss()
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    @objc private func spaceChanged() { dismiss() }

    private func stopMonitoring() {
        if let localMouse { NSEvent.removeMonitor(localMouse) }
        if let outsideMouse { NSEvent.removeMonitor(outsideMouse) }
        localMouse = nil
        outsideMouse = nil
        NSWorkspace.shared.notificationCenter.removeObserver(
            self,
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }
}
