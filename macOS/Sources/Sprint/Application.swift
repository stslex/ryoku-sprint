import AppKit
import Combine
import SwiftUI
import UserNotifications

extension SettingsRoute {
    static func launchPage(arguments: [String], event: NSAppleEventDescriptor?) -> SectionID? {
        if arguments.contains("--settings") { return .connections }
        if arguments.contains("--background") || arguments.contains("--sprint-update-ready") { return nil }
        if let event, event.eventID == kAEOpenApplication,
            event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        {
            return nil
        }
        return .overview
    }

    // A reopen brings the retained window back without replacing its selection.
    func select(_ requested: SectionID?, blocked: Bool) {
        guard !blocked, let requested, requested != page else { return }
        page = requested
    }
}

@main @MainActor
enum SprintMain {
    static func main() {
        let app = NSApplication.shared
        let controller = Application()
        #if DEBUG && SPRINT_MOCKS
            app.setActivationPolicy(.regular)
        #else
            app.setActivationPolicy(.accessory)
        #endif
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}

@MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    #if DEBUG && SPRINT_MOCKS
        private let store = Store()
    #else
        private let store = Store(defaults: .standard)
    #endif
    private lazy var island = IslandPanel(store: store)
    private var menuLanguage: AppLanguage?
    private let updates = Updates()
    private let route = SettingsRoute()
    private lazy var panel = SprintPanel(store: store, updates: updates)
    private var preferences: NSWindow?
    #if DEBUG && SPRINT_MOCKS
        private var preview: NSWindow?
    #endif
    private var indicator: NSStatusItem!
    private var observations = Set<AnyCancellable>()
    private var nextUpdate = Date.distantPast
    private var timer: Timer?
    private var notifications: [String: Notice] = [:]
    private var stopping = false
    private var hasAuthorization = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        #if !(DEBUG && SPRINT_MOCKS)
            let launchPage = SettingsRoute.launchPage(
                arguments: CommandLine.arguments, event: NSAppleEventManager.shared().currentAppleEvent)
        #endif
        if updates.recoverIfNeeded() { return }
        indicator = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = indicator.button else {
            NSApp.terminate(nil)
            return
        }
        button.target = self
        button.action = #selector(toggle)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        installMenu()
        island.canHide = false
        island.onOpen = { [weak self] source in self?.displayPanel(from: source) }
        panel.onDismiss = { [weak self] in self?.restoreIndicator() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(displayChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(localeChanged),
            name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        store.close = { [weak self] in self?.panel.dismiss() }
        store.settings = { [weak self] in self?.showSettings($0) }
        #if DEBUG && SPRINT_MOCKS
            preview = MockPanel.makeWindow(store: store, updates: updates)
            store.engine.animateAgents = { [weak self] in
                guard let self else { return false }
                return (self.panel.isShown || self.preview?.isVisible == true)
                    && self.store.index == 2 && self.store.layer == nil && self.store.view.expanded != nil
            }
            preview?.makeKeyAndOrderFront(nil)
            NSApp.activate()
        #else
            UNUserNotificationCenter.current().delegate = self
            store.notify = { [weak self] in self?.deliver($0) }
            store.resetNotifications = { [weak self] in
                self?.notifications.removeAll()
                UNUserNotificationCenter.current().removeAllDeliveredNotifications()
                UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
            }
        #endif
        store.redraw = { [weak self] in self?.render() }
        store.ready = { [weak self] in self?.updates.markReady() }
        updates.prepareToQuit = { [weak self] in
            guard let self, !self.stopping, !self.store.connections.busy, !self.settingsBlocked else {
                return false
            }
            self.panel.dismiss()
            return await self.store.shutdown()
        }
        #if !(DEBUG && SPRINT_MOCKS)
            updates.resumeAfterFailedInstall = { [weak self] in
                guard let self, !self.stopping, !self.store.engine.running else { return }
                self.store.start()
            }
        #endif
        updates.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.render()
        }.store(in: &observations)
        store.start()
        #if DEBUG && SPRINT_MOCKS
            if CommandLine.arguments.contains("--settings") { showSettings(.connections) }
            if CommandLine.arguments.contains("--overview") { showSettings(.overview) }
            if CommandLine.arguments.contains("--agents") { showSettings(.agents) }
        #else
            if let launchPage { showSettings(launchPage) }
        #endif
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
        #if DEBUG && SPRINT_MOCKS
            preview?.makeKeyAndOrderFront(nil)
            return true
        #else
            showSettings()
            return false
        #endif
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if stopping { return .terminateNow }
        stopping = true
        timer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        island.hideIsland()
        store.engine.quit()
        return .terminateNow
    }
    private func installMenu() {
        menuLanguage = AppLanguage.current
        let bar = NSMenu()
        let app = NSMenu()
        let edit = NSMenu()
        for menu in [app, edit] {
            let item = NSMenuItem()
            item.submenu = menu
            bar.addItem(item)
        }
        app.addItem(withTitle: L("Настройки…", "Settings…"), action: #selector(settings), keyEquivalent: ",")
            .target = self
        app.addItem(
            withTitle: L("Проверить обновления…", "Check for Updates…"), action: #selector(check),
            keyEquivalent: ""
        ).target =
            self
        app.addItem(.separator())
        #if DEBUG && SPRINT_MOCKS
            let quitKey = "q"
        #else
            app.addItem(
                withTitle: L("Закрыть настройки", "Close Settings"), action: #selector(closeSettings),
                keyEquivalent: "w"
            ).target = self
            app.addItem(
                withTitle: L("Оставить Sprint в фоне", "Keep Sprint in Background"),
                action: #selector(closeSettings), keyEquivalent: "q"
            ).target = self
            app.addItem(.separator())
            let quitKey = ""
        #endif
        app.addItem(
            withTitle: L("Завершить Sprint", "Quit Sprint"), action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: quitKey
        ).target = NSApp
        edit.title = L("Правка", "Edit")
        for (name, action, key) in [
            (L("Отменить", "Undo"), "undo:", "z"), (L("Вырезать", "Cut"), "cut:", "x"),
            (L("Копировать", "Copy"), "copy:", "c"),
            (L("Вставить", "Paste"), "paste:", "v"), (L("Выделить всё", "Select All"), "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: name, action: Selector(action), keyEquivalent: key)
        }
        NSApp.mainMenu = bar
    }
    @objc private func settings() { showSettings() }
    @objc private func check() {
        showSettings(.updates)
        updates.check()
    }
    private var settingsBlocked: Bool {
        store.connections.editing || preferences?.attachedSheet != nil
    }
    @objc private func closeSettings() { preferences?.performClose(nil) }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender !== preferences || !settingsBlocked
    }
    func windowWillClose(_ notification: Notification) {
        #if !(DEBUG && SPRINT_MOCKS)
            guard !stopping, let window = notification.object as? NSWindow, window === preferences else {
                return
            }
            NSApp.setActivationPolicy(.accessory)
        #endif
    }
    private func showSettings(_ page: SectionID? = nil) {
        guard !stopping else { return }
        panel.dismiss()
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        route.select(page, blocked: settingsBlocked)
        if preferences == nil {
            let view = PreferencesView(store: store, route: route, updates: updates)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.delegate = self
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.title =
                Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Sprint"
            window.setContentSize(NSSize(width: 800, height: 610))
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.center()
            window.setFrameAutosaveName("SprintPreferences")
            preferences = window
        }
        if preferences?.isMiniaturized == true { preferences?.deminiaturize(nil) }
        preferences?.makeKeyAndOrderFront(nil)
        // LaunchServices starts Sprint as an agent. A normal activation can
        // leave Finder frontmost even after switching to the regular policy.
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
    }
    @objc private func toggle() {
        if NSApp.currentEvent?.type == .leftMouseUp, let event = store.notices.first, store.follow(event) {
            return
        }
        if panel.isShown { panel.dismiss() } else { displayPanel() }
    }
    /// The primary display is stable even while other apps take keyboard focus.
    private var islandScreen: IslandLayout? {
        guard store.indicatorMode == .island, let screen = NSScreen.screens.first else { return nil }
        return IslandLayout(screen, selection: store.islandSelection)
    }

    @objc private func displayChanged() {
        if panel.isShown { panel.dismiss() }
        render()
    }

    @objc private func localeChanged() {
        if store.language == .system { store.applyLanguage() }
    }

    private func restoreIndicator() {
        guard !stopping, let layout = islandScreen else { return }
        island.display(in: layout)
    }

    private func displayPanel(from islandFrame: CGRect? = nil) {
        guard !panel.isShown else { return }
        store.poll()
        if let layout = islandScreen {
            let source = islandFrame ?? layout.rect(expanded: island.expanded)
            panel.present(from: source, in: layout.visible, island: layout)
            island.hideIsland()
        } else if let button = indicator?.button {
            panel.present(from: button)
        }
    }
    private func render() {
        guard !stopping, let indicator else { return }
        if menuLanguage != AppLanguage.current {
            installMenu()
            #if DEBUG && SPRINT_MOCKS
                preview?.title = MockPanel.windowTitle
            #endif
        }
        let useIsland = islandScreen != nil
        if indicator.isVisible == useIsland {
            if panel.isShown { panel.dismiss() }
            indicator.isVisible = !useIsland
        }
        if useIsland {
            if !panel.isVisible { restoreIndicator() }
            return
        }
        if island.isVisible { island.hideIsland() }
        guard let button = indicator.button else { return }
        let metrics = store.dashboard.metrics
        let labels = metrics.map { $0.label + " " + $0.value }.joined(separator: ", ")
        let note = store.notices.first.map { appText($0.data.str("text")) }
        button.setAccessibilityLabel("Sprint · " + (note ?? store.problem.nonempty ?? labels))
        button.toolTip = note ?? store.problem.nonempty ?? labels
        let symbol: String?
        if note != nil {
            symbol = "bell.fill"
        } else if !store.problem.isEmpty || store.dashboard.stale {
            symbol = "icloud.slash"
        } else if updates.available != nil {
            symbol = "arrow.down.circle.fill"
        } else {
            symbol = nil
        }
        let strip = StatusStrip(metrics: metrics, style: store.options.str("barStyle"), leadingSymbol: symbol)
        button.attributedTitle = strip.title
        panel.statusStrip = strip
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
                    store.flash(L("Уведомления отключены в macOS", "Notifications are disabled in macOS"))
                    return
                }
                guard notifications[id] != nil else { return }
                let content = UNMutableNotificationContent()
                content.title = "Sprint"
                content.body = appText(notice.data.str("text"))
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            } catch { store.flash(L("Не удалось показать уведомление", "Could not display notification")) }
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
