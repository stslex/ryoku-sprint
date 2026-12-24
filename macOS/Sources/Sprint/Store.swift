import SwiftUI

struct Notice: Identifiable {
    let id = UUID()
    let at = Date()
    let data: Object
}
struct TabState {
    var focus: String?
    var anchor: String?
    var expanded: String?
    var child: String?
    var folds: [String: Bool] = [:]
}
enum Layer { case history, filters }

@MainActor final class Store: ObservableObject {
    @Published var dashboard = Dashboard()
    @Published var tab = 0
    @Published var layer: Layer?
    @Published var views = Array(repeating: TabState(), count: 4)
    @Published var problem = ""
    @Published var feedback = ""
    @Published var undoCount = 0
    @Published var history: [Notice] = []
    @Published var notices: [Notice] = []
    let engine = Engine()
    let connections = Connections()
    private var loaded = false
    private var probing = false
    private var ending = false
    private var expires = Date.distantFuture
    private var clearAt = Date.distantFuture
    private var nextRefresh = Date.distantFuture
    private var nextPoll = Date.distantFuture
    var redraw: () -> Void = {}
    var close: () -> Void = {}
    var settings: (String) -> Void = { _ in }
    var notify: (Notice) -> Void = { _ in }
    var resetNotifications: () -> Void = {}
    var ready: () -> Void = {}
    var options: Object { dashboard.options }
    var index: Int { layer == .history ? 3 : tab }
    var view: TabState {
        get { views[index] }
        set { views[index] = newValue }
    }
    init() {
        engine.received = { [weak self] in self?.receive($0) }
        engine.stopped = { [weak self] in self?.disconnected() }
        connections.send = { [weak self] in self?.engine.send($0) ?? false }
    }
    func start() {
        ending = false
        do { try engine.start() } catch { disconnected() }
    }
    private func disconnected() {
        connections.disconnected()
        loaded = false
        probing = false
        if !ending {
            problem = "Ядро недоступно. Проверьте, не запущена ли другая копия Sprint."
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
        if !engine.send(line) { flash("Нет связи со Sprint") }
    }
    func patch(_ values: Object) {
        guard let json = values.wire else { return }
        command("patch " + json)
    }
    func choose(_ next: Int) {
        guard (0...2).contains(next), next != 2 || dashboard.showAgents else { return }
        layer = nil
        tab = next
        if options.flag("rememberTab", true) { command("tab \(next)") }
    }
    func toggle(_ key: String) {
        view.expanded = view.expanded == key ? nil : key
        view.child = nil
        view.focus = key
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
            flash("Сессия недоступна")
            return
        }
        command(action + " " + id)
        if action == "open" { close() }
    }
    func open(_ url: URL) {
        guard URL.sprintLink(url.absoluteString) != nil else { return }
        if NSWorkspace.shared.open(url) { close() } else { flash("Не удалось открыть ссылку") }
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
        notices.removeAll { $0.id == item.id }
        expireLater()
        redraw()
        return true
    }
    func clearHistory() { history = [] }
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
        notices = []
        feedback = ""
        undoCount = 0
        resetNotifications()
    }
    private func expireLater() { expires = Date().addingTimeInterval(Double(options.int("noticeSeconds", 15))) }
    func receive(_ object: Object?) {
        if object?.flag("setup") == true {
            settings("connections")
            return
        }
        if let result = object?["connections"] as? Object {
            if result.int("id", -1) == 0 {
                guard probing, result.flag("ok"), result.flag("healthy") else { return }
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    guard probing, loaded, engine.running, !ending, dashboard.data.str("error").isEmpty else {
                        return
                    }
                    probing = false
                    ready()
                }
                return
            }
            connections.receive(result)
            return
        }
        guard let object, let fresh = Dashboard.decode(object) else {
            problem = "Не удалось прочитать данные Sprint"
            redraw()
            return
        }
        let changed = !loaded || dashboard.data.int("generation") != object.int("generation")
        let old = dashboard
        dashboard = fresh
        problem = ""
        if changed {
            resetProfile()
            tab = min(2, max(0, object.int("tab")))
        }
        if !fresh.showAgents && tab == 2 {
            tab = 0
            layer = nil
        }
        if changed || old.options.int("refreshMinutes") != options.int("refreshMinutes") {
            nextRefresh = Date().addingTimeInterval(Double(options.int("refreshMinutes", 3)) * 60)
        }
        if changed || fresh.showAgents != old.showAgents {
            if fresh.showAgents { poll() } else if engine.running { command("hide-agents") }
        }
        if !loaded {
            loaded = true
            if object.str("error").isEmpty && CommandLine.arguments.contains("--sprint-update-ready") {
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
                history.insert(notice, at: 0)
                history = Array(history.prefix(40))
            }
            if item.flag("bar") && allowed(notice, "bar") {
                if notices.isEmpty { expireLater() }
                notices = Array((notices + [notice]).suffix(8))
            }
            if item.flag("desktop") && allowed(notice, "desktop") { notify(notice) }
        }
        if object.flag("restored") { flash("Сессии восстановлены") }
        if let count = object["archivedCount"] as? Int { flash("В архиве · \(count)", count: count) }
        for key in ["uiError", "launchError"] { if let message = object[key] as? String { flash(message) } }
        redraw()
    }
}
