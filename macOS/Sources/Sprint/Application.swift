import AppKit
import Combine
import SwiftUI
import UserNotifications

@main @MainActor
enum SprintMain {
    static func main() {
        let app = NSApplication.shared
        let controller = Application()
        app.setActivationPolicy(.accessory)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}

@MainActor
final class Application: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSPopoverDelegate {
    private let store = Store()
    private let updates = Updates()
    private let route = SettingsRoute()
    private let panel = NSPopover()
    private var preferences: NSWindow?
    private var indicator: NSStatusItem!
    private var observations = Set<AnyCancellable>()
    private var nextUpdate = Date.distantPast
    private var timer: Timer?
    private var notifications: [String: Notice] = [:]
    private var stopping = false
    private var wasBusy = false
    private var hasAuthorization = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        if updates.recoverIfNeeded() { return }
        indicator = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = indicator.button else {
            NSApp.terminate(nil)
            return
        }
        button.target = self
        button.action = #selector(toggle)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        panel.behavior = .transient
        panel.delegate = self
        let host = NSHostingController(rootView: Panel(store: store, updates: updates))
        host.sizingOptions = []
        panel.contentViewController = host
        installMenu()
        UNUserNotificationCenter.current().delegate = self
        store.close = { [weak self] in self?.panel.performClose(nil) }
        store.settings = { [weak self] in self?.showSettings(SectionID(rawValue: $0) ?? .overview) }
        store.notify = { [weak self] in self?.deliver($0) }
        store.resetNotifications = { [weak self] in
            self?.notifications.removeAll()
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        }
        store.redraw = { [weak self] in self?.render() }
        store.ready = { [weak self] in self?.updates.markReady() }
        updates.prepareToQuit = { [weak self] in
            guard let self, !self.store.connections.busy, !self.store.connections.editing else { return false }
            self.panel.performClose(nil)
            return await self.store.shutdown()
        }
        updates.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self else { return }
            // An install can fail after draining the child. Keep this instance usable.
            if self.wasBusy && !self.updates.busy && !self.store.engine.running && !self.stopping {
                self.store.start()
            }
            self.wasBusy = self.updates.busy
            self.render()
        }.store(in: &observations)
        store.start()
        if CommandLine.arguments.contains("--settings") { showSettings(.connections) }
        render()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }
    private func tick() {
        let now = Date()
        store.tick(now)
        if updates.automatic && now >= nextUpdate && !updates.busy {
            nextUpdate = now.addingTimeInterval(6 * 3600)
            updates.check()
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let preferences, preferences.isVisible {
            preferences.makeKeyAndOrderFront(nil)
        } else if !panel.isShown {
            displayPanel()
        }
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if stopping { return .terminateNow }
        stopping = true
        timer?.invalidate()
        store.engine.quit()
        return .terminateNow
    }
    private func installMenu() {
        let bar = NSMenu()
        let app = NSMenu()
        let edit = NSMenu()
        for menu in [app, edit] {
            let item = NSMenuItem()
            item.submenu = menu
            bar.addItem(item)
        }
        app.addItem(withTitle: "Настройки…", action: #selector(settings), keyEquivalent: ",").target = self
        app.addItem(withTitle: "Проверить обновления…", action: #selector(check), keyEquivalent: "").target =
            self
        app.addItem(.separator())
        app.addItem(
            withTitle: "Завершить Sprint", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        edit.title = "Правка"
        for (name, action, key) in [
            ("Отменить", "undo:", "z"), ("Вырезать", "cut:", "x"), ("Копировать", "copy:", "c"),
            ("Вставить", "paste:", "v"), ("Выделить всё", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: name, action: Selector(action), keyEquivalent: key)
        }
        NSApp.mainMenu = bar
    }
    @objc private func settings() { showSettings(.overview) }
    @objc private func check() {
        showSettings(.updates)
        updates.check()
    }
    private func showSettings(_ page: SectionID) {
        panel.performClose(nil)
        if preferences == nil {
            let view = PreferencesView(store: store, route: route, updates: updates)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.title = "Sprint"
            window.setContentSize(NSSize(width: 800, height: 610))
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.center()
            window.setFrameAutosaveName("SprintPreferences")
            preferences = window
        }
        if !store.connections.editing { route.page = page }
        NSApp.activate()
        preferences?.makeKeyAndOrderFront(nil)
    }
    @objc private func toggle() {
        if NSApp.currentEvent?.type == .leftMouseUp, let event = store.notices.first, store.follow(event) {
            return
        }
        if panel.isShown { panel.performClose(nil) } else { displayPanel() }
    }
    private func displayPanel() {
        guard let button = indicator?.button else { return }
        let visible = button.window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        panel.contentSize = NSSize(
            width: min(456, max(320, visible.width - 32)), height: min(594, max(280, visible.height - 44)))
        panel.animates =
            store.options.flag("animateTabs", true)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        store.poll()
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        panel.contentViewController?.view.window?.makeKey()
    }
    func popoverDidClose(_ notification: Notification) { store.layer = nil }
    private func render() {
        guard let button = indicator?.button else { return }
        let metrics = store.dashboard.metrics
        let labels = metrics.map { $0.label + " " + $0.value }.joined(separator: ", ")
        let note = store.notices.first?.data.str("text")
        button.setAccessibilityLabel("Sprint · " + (note ?? store.problem.nonempty ?? labels))
        button.toolTip = note ?? store.problem.nonempty ?? labels
        let style = store.options.str("barStyle")
        func title(_ details: Bool) -> NSAttributedString {
            let result = NSMutableAttributedString()
            for (index, metric) in metrics.enumerated() {
                let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                let value = (details ? metric.label + " " : "") + metric.value
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
                if index > 0 { result.append(NSAttributedString(string: "  ", attributes: attrs)) }
                var symbol = metric.symbol
                if index == 0 {
                    if note != nil {
                        symbol = "bell.fill"
                    } else if !store.problem.isEmpty || store.dashboard.stale {
                        symbol = "icloud.slash"
                    } else if updates.available != nil {
                        symbol = "arrow.down.circle.fill"
                    }
                }
                let attachment = NSTextAttachment()
                let image = NSImage(systemSymbolName: symbol, accessibilityDescription: metric.label)
                attachment.image = image?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
                attachment.bounds = CGRect(x: 0, y: -3, width: 16, height: 16)
                result.append(NSAttributedString(attachment: attachment))
                if !value.isEmpty { result.append(NSAttributedString(string: " " + value, attributes: attrs)) }
            }
            return result
        }
        var result = title(style == "detail" || style == "attention")
        if result.size().width > 220 { result = title(false) }
        button.attributedTitle = result
    }
    private func deliver(_ notice: Notice) {
        let id = notice.id.uuidString
        if notifications.count >= 40, let first = notifications.min(by: { $0.value.at < $1.value.at }) {
            notifications[first.key] = nil
        }
        notifications[id] = notice
        Task {
            let center = UNUserNotificationCenter.current()
            do {
                if !hasAuthorization {
                    hasAuthorization = try await center.requestAuthorization(options: [.alert])
                }
                guard hasAuthorization else {
                    store.flash("Уведомления отключены в macOS")
                    return
                }
                guard notifications[id] != nil else { return }
                let content = UNMutableNotificationContent()
                content.title = "Sprint"
                content.body = notice.data.str("text")
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            } catch { store.flash("Не удалось показать уведомление") }
        }
    }
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = response.notification.request.identifier
        Task { @MainActor in
            if let notice = notifications[id] { store.follow(notice) }
            completionHandler()
        }
    }
}
