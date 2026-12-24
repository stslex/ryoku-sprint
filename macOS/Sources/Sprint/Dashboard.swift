import Foundation

// The engine owns filtering, deduplication, and ordering within each section.
// Unknown optional fields are compatible with older versions of the UI.
typealias Object = [String: Any]
extension Dictionary where Key == String, Value == Any {
    func str(_ key: String) -> String {
        self[key] as? String ?? (self[key] as? NSNumber)?.stringValue ?? ""
    }
    func flag(_ key: String, _ fallback: Bool = false) -> Bool { self[key] as? Bool ?? fallback }
    func int(_ key: String, _ fallback: Int = 0) -> Int { self[key] as? Int ?? fallback }
    func obj(_ key: String) -> Object { self[key] as? Object ?? [:] }
    func rows(_ key: String = "rows") -> [Object] { self[key] as? [Object] ?? [] }
    func strings(_ key: String) -> [String] { self[key] as? [String] ?? [] }
    func joined(_ fields: [String]) -> String { fields.map(str).compactJoined }
    var key: String { str("identity").nonempty ?? str("url").nonempty ?? str("id") }
    var label: String { str("title").nonempty ?? str("name").nonempty ?? str("id") }
    var isRoot: Bool { !flag("nested") && str("client") != "process" }
    var ready: Bool { isRoot && !flag("live") && str("state") == "ready" }
    var link: URL? { URL.sprintLink(str("url")) }
    var failed: Bool { flag("failed") || str("state") == "failed" }
    var buildTitle: String {
        if failed { return "Сборка упала" }
        return ["success": "Сборка прошла", "running": "Идёт сборка", "cancelled": "Сборка отменена"][
            str("state")] ?? str("status")
    }
}
extension String { var nonempty: String? { isEmpty ? nil : self } }
extension Array where Element == String {
    var compactJoined: String { filter { !$0.isEmpty }.joined(separator: "  ·  ") }
}
extension URL {
    static func sprintLink(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
            url.host?.isEmpty == false, url.user == nil, url.password == nil
        else { return nil }
        return url
    }
}
struct Metric: Identifiable {
    let id, symbol, label, value: String
}
struct RowGroup: Identifiable {
    let id, title: String
    let items: [Object]
    var collapsed: Bool {
        id == "done"
            || (["unknown", "read", "archived", "nested"].contains(id) && items.count > 3
                && !items.contains { $0.flag("live") })
    }
}
struct Dashboard {
    let data: Object
    let options: Object
    let tasks, pulls, agents: [Object]
    var ready: [Object] { agents.filter(\.ready) }
    var showAgents: Bool { options.flag("showAgents", true) }
    var stale: Bool { !data.str("error").isEmpty || services.contains { !data.obj($0).str("error").isEmpty } }
    init(_ data: Object = [:]) {
        self.data = data
        let config = data.obj("options")
        options = config
        tasks = data.obj("jira").rows()
        pulls = data.obj("bitbucket").rows()
        agents = config.flag("showAgents", true) ? data.obj("feed").rows() : []
    }
    static func decode(_ object: Object) -> Dashboard? {
        guard object["generation"] is Int, object["options"] is Object,
            ["jira", "bitbucket", "feed"].allSatisfy({ object.obj($0)["rows"] is [Object] })
        else { return nil }
        return Dashboard(object)
    }
    var metrics: [Metric] {
        let attention = Metric(
            id: "barAttention", symbol: "exclamationmark.circle", label: "К разбору",
            value: data.str("needsAttention").nonempty ?? "0")
        if options.str("barStyle") == "attention" { return [attention] }
        var result: [Metric] = []
        func add(_ id: String, _ symbol: String, _ label: String, _ source: String? = nil) {
            guard options.flag(id, true) else { return }
            let valid = source.map { data.obj($0).int("synced") > 0 } ?? true
            result.append(
                Metric(id: id, symbol: symbol, label: label, value: valid ? data.str(id).nonempty ?? "–" : "–"))
        }
        add("barIssues", "checklist", "Задачи", "jira")
        add(
            "barPrs", options.str("barPrMode") == "failed" ? "hammer" : "arrow.triangle.branch", "PR",
            "bitbucket")
        if showAgents { add("barAgents", "cpu", "AI") }
        if options.flag("barAttention", true) { result.append(attention) }
        return result.isEmpty ? [Metric(id: "app", symbol: "checklist", label: "Sprint", value: "")] : result
    }
    func linked(_ row: Object, _ field: String) -> [Object] {
        let list = field == "prs" ? pulls : agents
        return (row[field] as? [Int] ?? []).compactMap { list.indices.contains($0) ? list[$0] : nil }
    }
    func groups(_ tab: Int) -> [RowGroup] {
        let first = options.flag("prioritize", true)
        var groups: [RowGroup] = []
        func add(_ key: String, _ title: String, _ rows: [Object]) {
            if !rows.isEmpty { groups.append(RowGroup(id: key, title: title, items: rows)) }
        }
        if tab < 2 {
            let rows = tab == 0 ? tasks : pulls
            func important(_ item: Object) -> Bool {
                first && item.flag("urgent") && item.str("group") != "done"
            }
            add("important", "Требуют внимания", rows.filter(important))
            let rest = rows.filter { !important($0) }
            if tab == 1 {
                add("open", "Открытые", rest)
            } else {
                for (id, name) in taskGroups { add(id, name, rest.filter { $0.str("group") == id }) }
            }
        } else {
            var order = agentStates
            if !first { order.insert(order.remove(at: 4), at: 0) }
            let roots = agents.filter(\.isRoot)
            for (index, pair) in order.enumerated() {
                if index == 5 {
                    if !options.strings("limitProviders").isEmpty {
                        groups.append(RowGroup(id: "limits", title: "Остаток лимитов", items: []))
                    }
                    add(
                        "nestedLive", "Активные подагенты",
                        agents.filter { $0.flag("nested") && $0.flag("live") })
                }
                add(pair.0, pair.1, roots.filter { $0.str("state") == pair.0 })
            }
            add("nested", "Остальные подагенты", agents.filter { $0.flag("nested") && !$0.flag("live") })
            add(
                "process", "Процессы без сессии",
                agents.filter { !$0.flag("nested") && $0.str("client") == "process" })
        }
        return groups
    }
    func summary(_ row: Object, tab: Int) -> String {
        if tab == 2 {
            let state = options.flag("showAgentState", true) ? stateNames[row.str("state")] ?? "" : ""
            return [
                row.label == row.str("name") ? "" : row.str("name"), state,
                row.str("activity").nonempty ?? row.str("project"), shortTime(row.int("updated")),
            ].compactJoined
        }
        let prs = linked(row, "prs")
        let workers = linked(row, "workers")
        let pr =
            tab == 1
            ? row : (prs.first { $0.obj("ci").failed } ?? prs.first { $0.flag("urgent") } ?? prs.first ?? [:])
        var parts = [pr.obj("ci").buildTitle]
        if row.str("group") == "blocked" { parts.append("Заблокирована") }
        if workers.contains(where: { $0.str("state") == "waiting" }) {
            parts.append("Агент ждёт ответа")
        } else if let agent = workers.first(where: { $0.flag("urgent") || $0.flag("live") }) {
            parts.append(stateNames[agent.str("state")] ?? "")
        }
        if pr.int("tasks") > 0 { parts.append("Замечаний \(pr.int("tasks"))") }
        if tab == 1 {
            parts.append(pr.str("status"))
            if pr.int("approvalGoal") > 0 {
                parts.append("Одобрили \(pr.int("approved"))/\(pr.int("approvalGoal"))")
            }
            parts.append(pr.str("repo"))
        } else {
            if pr.key != "" { parts.append("PR \(pr.str("id")) \(pr.str("status"))") }
            if row.flag("merged") { parts.append("Подзадач \(row.rows("children").count)") }
        }
        return parts.compactJoined.nonempty ?? row.str("status")
    }
}
let services = ["jira", "bitbucket", "jenkins"]
let serviceNames = ["jira": "Jira", "bitbucket": "Bitbucket", "jenkins": "Jenkins"]
let taskGroups = [
    ("blocked", "Заблокированы"), ("active", "В работе"), ("review", "На ревью"), ("todo", "В очереди"),
    ("done", "Готово"),
]
let agentStates = [
    ("waiting", "Ждут ответа"), ("failed", "Прерваны и ошибки"), ("unread", "Непрочитанные"),
    ("ready", "Готовы к разбору"), ("running", "Работают"), ("unknown", "Без статуса"), ("read", "Просмотрены"),
    ("archived", "В архиве"),
]
let stateNames = [
    "waiting": "Ждёт ответа", "failed": "Ошибка", "unread": "Не прочитано", "ready": "К разбору",
    "running": "Работает", "unknown": "Нет статуса", "read": "Просмотрено", "archived": "В архиве",
]
func shortTime(_ stamp: Int) -> String {
    guard stamp > 0 else { return "" }
    let date = Date(timeIntervalSince1970: Double(stamp))
    return date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .numeric, time: .shortened)
}
