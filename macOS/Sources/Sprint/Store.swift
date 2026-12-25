import SwiftUI

struct Notice: Identifiable {
    let id = UUID()
    let at = Date()
    let data: Object
}
struct TabState {
    var focus: String?
    var expanded: String?
    var child: String?
    var folds: [String: Bool] = [:]
}
enum Layer { case history, filters }
@MainActor final class Store: ObservableObject {
    private let defaults: UserDefaults?
    @Published var islandSelection: IslandSelection {
        didSet {
            guard islandSelection != oldValue else { return }
            defaults?.set(islandSelection.items.map(\.rawValue), forKey: "islandMetrics")
            redraw()
        }
    }
    @Published var indicatorMode: IndicatorMode {
        didSet {
            guard indicatorMode != oldValue else { return }
            defaults?.set(indicatorMode.rawValue, forKey: "indicatorMode")
            redraw()
        }
    }
    @Published var language: AppLanguage {
        didSet {
            guard language != oldValue else { return }
            defaults?.set(language.rawValue, forKey: "interfaceLanguage")
            applyLanguage()
        }
    }
    @Published var dashboard = Dashboard()
    @Published var tab = 0
    @Published var layer: Layer? {
        didSet { if layer == .history { acknowledgeEvents() } }
    }
    @Published var views = Array(repeating: TabState(), count: 4)
    private enum Problem { case engine, data }
    @Published private var failure: Problem?
    var problem: String {
        switch failure {
        case .engine:
            L(
                "Ядро недоступно. Проверьте, не запущена ли другая копия Sprint.",
                "Engine unavailable. Check whether another copy of Sprint is running.")
        case .data: L("Не удалось прочитать данные Sprint", "Could not read Sprint data")
        case nil: ""
        }
    }
    @Published var feedback = ""
    @Published var undoCount = 0
    @Published var history: [Notice] = []
    @Published var notices: [Notice] = []
    @Published private(set) var unreadEvents = Set<UUID>()
    let engine = Engine()
    let connections = Connections()
    private var loaded = false
    // The first dashboard can describe an inaccessible Keychain. Wait for the
    // first usable dashboard, including one produced by an explicit retry.
    private var needsConfirmation = CommandLine.arguments.contains("--sprint-update-ready")
    private var probing = false
    private var confirmation: Task<Void, Never>?
    private var ending = false
    private var expires = Date.distantFuture
    private var clearAt = Date.distantFuture
    private var nextRefresh = Date.distantFuture
    private var nextPoll = Date.distantFuture
    var redraw: () -> Void = {}
    var close: () -> Void = {}
    var settings: (SectionID?) -> Void = { _ in }
    var notify: (Notice) -> Void = { _ in }
    var resetNotifications: () -> Void = {}
    var ready: () -> Void = {}
    var options: Object { dashboard.options }
    var index: Int { layer == .history ? 3 : tab }
    var view: TabState {
        get { views[index] }
        set { views[index] = newValue }
    }
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        islandSelection = IslandSelection(defaults?.stringArray(forKey: "islandMetrics") ?? [])
        indicatorMode = IndicatorMode(rawValue: defaults?.string(forKey: "indicatorMode") ?? "") ?? .menu
        language = AppLanguage(rawValue: defaults?.string(forKey: "interfaceLanguage") ?? "") ?? .system
        language.activate()
        engine.received = { [weak self] in self?.receive($0) }
        engine.stopped = { [weak self] in self?.disconnected() }
        connections.send = { [weak self] in self?.engine.send($0) ?? false }
    }
    func applyLanguage() {
        language.activate()
        objectWillChange.send()
        #if DEBUG && SPRINT_MOCKS
            engine.refreshLanguage()
        #endif
        redraw()
    }

    func start() {
        ending = false
        do { try engine.start() } catch { disconnected() }
    }
    private func disconnected() {
        connections.disconnected()
        loaded = false
        cancelProbe()
        if !ending {
            failure = .engine
            dashboard = Dashboard()
            resetProfile()
            redraw()
        }
    }
    func shutdown() async -> Bool {
        guard !connections.busy, !connections.editing else { return false }
        ending = true
        let done = await engine.drain()
        if !done { ending = false }
        return done
    }
    func flash(_ message: String, count: Int = 0) {
        feedback = message
        undoCount = count
        clearAt = Date().addingTimeInterval(8)
    }
    func command(_ line: String) {
        if !engine.send(line) { flash(L("Нет связи со Sprint", "Cannot connect to Sprint")) }
    }
    func patch(_ values: Object) {
        guard let json = values.wire else { return }
        command("patch " + json)
    }
    func choose(_ next: Int) {
        guard (0...2).contains(next), next != 2 || dashboard.showAgents else { return }
        if layer == .history { layer = nil }
        tab = next
        if options.flag("rememberTab", true) { command("tab \(next)") }
    }
    func toggle(_ key: String) {
        var next = view
        next.expanded = next.expanded == key ? nil : key
        next.child = nil
        next.focus = key
        view = next
    }
    func escape() {
        if layer != nil {
            layer = nil
        } else if view.child != nil {
            view.child = nil
        } else if view.expanded != nil {
            view.expanded = nil
        } else {
            close()
        }
    }
    func session(_ action: String, _ id: String) {
        guard !id.isEmpty, id.range(of: "[^A-Za-z0-9._-]", options: .regularExpression) == nil else {
            flash(L("Сессия недоступна", "Session unavailable"))
            return
        }
        command(action + " " + id)
        if action == "open" { close() }
    }
    func open(_ url: URL) {
        guard URL.sprintLink(url.absoluteString) != nil else { return }
        #if DEBUG && SPRINT_MOCKS
            flash(L("Предпросмотр · Ссылка не открывается", "Preview · Links are disabled"))
        #else
            if NSWorkspace.shared.open(url) {
                close()
            } else {
                flash(L("Не удалось открыть ссылку", "Could not open link"))
            }
        #endif
    }
    @discardableResult func follow(_ item: Notice) -> Bool {
        let data = item.data
        let target = data.str("target")
        if data.int("tab") == 1, let url = URL.sprintLink(target) {
            open(url)
        } else if data.int("tab") == 2, dashboard.showAgents, !target.isEmpty {
            session("open", target)
        } else {
            return false
        }
        unreadEvents.remove(item.id)
        notices.removeAll { $0.id == item.id }
        expireLater()
        redraw()
        return true
    }
    private func acknowledgeEvents() {
        unreadEvents.removeAll()
        // The separate, bar-only channel has no copy in history.
        let shown = Set(history.map(\.id))
        if notices.contains(where: { shown.contains($0.id) }) {
            notices.removeAll { shown.contains($0.id) }
            expireLater()
            redraw()
        }
    }
    func clearHistory() {
        acknowledgeEvents()
        history = []
    }
    func refresh() {
        if !engine.running {
            start()
            return
        }
        command("refresh")
        nextRefresh = Date().addingTimeInterval(Double(options.int("refreshMinutes", 3)) * 60)
        poll()
    }
    func poll() {
        if engine.running && dashboard.showAgents { command("agents") }
        nextPoll = Date().addingTimeInterval(30)
    }
    func tick(_ now: Date) {
        if !notices.isEmpty && now >= expires {
            notices.removeFirst()
            expireLater()
            redraw()
        }
        if now >= clearAt {
            feedback = ""
            undoCount = 0
            clearAt = .distantFuture
        }
        guard loaded && engine.running && !ending else { return }
        if now >= nextRefresh { refresh() } else if now >= nextPoll { poll() }
    }
    private func resetProfile() {
        layer = nil
        views = Array(repeating: TabState(), count: 4)
        history = []
        unreadEvents = []
        notices = []
        feedback = ""
        undoCount = 0
        resetNotifications()
    }
    private func expireLater() {
        expires = Date().addingTimeInterval(Double(options.int("noticeSeconds", 15)))
    }
    private func cancelProbe() {
        confirmation?.cancel()
        confirmation = nil
        probing = false
    }

    private func confirmUpdate(_ result: Object) {
        guard probing, confirmation == nil else { return }
        guard result.flag("ok"), result.flag("healthy") else {
            cancelProbe()
            return
        }
        confirmation = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, !Task.isCancelled, self.probing, self.loaded,
                self.engine.running, !self.ending, self.failure == nil,
                self.dashboard.data.str("error").isEmpty
            else { return }
            self.probing = false
            self.confirmation = nil
            self.needsConfirmation = false
            self.ready()
        }
    }

    func receive(_ object: Object?) {
        if object?.flag("setup") == true {
            settings(.connections)
            return
        }
        if let result = object?["connections"] as? Object {
            if result.int("id", -1) == 0 {
                confirmUpdate(result)
                return
            }
            connections.receive(result)
            return
        }
        guard let object, let fresh = Dashboard.decode(object) else {
            cancelProbe()
            failure = .data
            redraw()
            return
        }
        let changed = !loaded || dashboard.data.int("generation") != object.int("generation")
        let old = dashboard
        dashboard = fresh
        failure = nil
        if changed {
            resetProfile()
            tab = min(2, max(0, object.int("tab")))
        }
        if !fresh.showAgents && tab == 2 {
            tab = fresh.tabOrder.first ?? 0
            if layer == .history { layer = nil }
        }
        if changed || old.options.int("refreshMinutes") != options.int("refreshMinutes") {
            nextRefresh = Date().addingTimeInterval(Double(options.int("refreshMinutes", 3)) * 60)
        }
        if changed || fresh.showAgents != old.showAgents {
            if fresh.showAgents { poll() } else if engine.running { command("hide-agents") }
        }
        if !loaded {
            loaded = true
            connections.workerDidStart()
        }
        if needsConfirmation && !ending {
            if !object.str("error").isEmpty {
                cancelProbe()
            } else if !probing {
                probing = engine.send(#"connections {"op":"health","id":0}"#)
            }
        }
        let hide = old.options.flag("showNames", true) && !options.flag("showNames", true)
        func allowed(_ event: Notice, _ channel: String) -> Bool {
            let data = event.data
            if data.int("tab") == 2 && (hide || !fresh.showAgents) { return false }
            return options.obj("delivery").obj(data.str("kind")).flag(channel, true)
        }
        if hide || (!fresh.showAgents && old.showAgents) { resetNotifications() }
        history.removeAll { !allowed($0, "history") }
        notices.removeAll { !allowed($0, "bar") }
        for item in object.rows("notices") {
            let notice = Notice(data: item)
            if item.flag("history") && allowed(notice, "history") {
                if layer != .history { unreadEvents.insert(notice.id) }
                history.insert(notice, at: 0)
                history = Array(history.prefix(40))
            }
            if item.flag("bar") && allowed(notice, "bar")
                && !(layer == .history && history.first?.id == notice.id)
            {
                if notices.isEmpty { expireLater() }
                notices = Array((notices + [notice]).suffix(8))
            }
            if item.flag("desktop") && allowed(notice, "desktop") { notify(notice) }
        }
        if !unreadEvents.isEmpty { unreadEvents.formIntersection(history.map(\.id)) }
        if object.flag("restored") { flash(L("Сессии восстановлены", "Sessions restored")) }
        if let count = object["archivedCount"] as? Int {
            flash(L("В архиве · \(count)", "Archived · \(count)"), count: count)
        }
        for key in ["uiError", "launchError"] {
            if let message = object[key] as? String { flash(appText(message)) }
        }
        redraw()
    }
}
