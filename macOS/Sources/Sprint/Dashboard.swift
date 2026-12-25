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
    // Jira status names belong to the team's workflow. Only the engine's
    // synthesized parent status and generic waiting state are display labels.
    var issueStatus: String {
        let value = str("status")
        if value == "Есть незавершённые подзадачи" { return appText(value) }
        let generic = ["", "blocked", "on hold", "waiting", "в ожидании", "заблокирована", "заблокировано"]
        if str("group") == "blocked" && generic.contains(value.lowercased()) {
            return L("В ожидании", "On hold")
        }
        return value
    }
    var pullStatus: String { appText(str("status")) }
    var agentName: String {
        let name = str("name")
        return name == "Другой" || name == "Агент" ? appText(name) : name
    }
    var buildTitle: String {
        if failed { return L("Сборка упала", "Build failed") }
        switch str("state") {
        case "success": return L("Сборка прошла", "Build passed")
        case "running": return L("Идёт сборка", "Build running")
        case "cancelled": return L("Сборка отменена", "Build cancelled")
        default: return appText(str("status"))
        }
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
/// Counts come from the grouped sprint, before visibility filters or attention ranking.
struct SprintProgress: Equatable {
    let done: Int
    let total: Int

    init?(_ data: Object) {
        total = data.int("sprintTotal")
        guard total > 0 else { return nil }
        done = min(total, max(0, data.int("sprintDone")))
    }

    var fraction: Double { Double(done) / Double(total) }
    var counts: String { "\(done)/\(total)" }
    var description: String {
        L("Выполнено \(done) из \(total)", "Completed \(done) of \(total)")
    }
}

struct Dashboard {
    var progress: SprintProgress? { SprintProgress(data) }
    var sprintName: String { data.obj("jira").strings("names").joined(separator: ", ") }
    var progressHelp: String {
        guard let progress else { return "Sprint" }
        return [
            progress.description,
            L(
                "Весь спринт до фильтров. В списке задач — \(tasks.count)",
                "Entire sprint before filters. Issues shown: \(tasks.count)"),
        ].compactJoined
    }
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
            id: "barAttention", symbol: "exclamationmark.circle", label: L("К разбору", "To review"),
            value: data.str("needsAttention").nonempty ?? "0")
        if options.str("barStyle") == "attention" { return [attention] }
        var result: [Metric] = []
        func add(_ id: String, _ symbol: String, _ label: String, _ source: String? = nil) {
            guard options.flag(id, true) else { return }
            let valid = source.map { data.obj($0).int("synced") > 0 } ?? true
            result.append(
                Metric(
                    id: id, symbol: symbol, label: label, value: valid ? data.str(id).nonempty ?? "–" : "–"))
        }
        add("barIssues", "checklist", L("Задачи", "Issues"), "jira")
        add(
            "barPrs", options.str("barPrMode") == "failed" ? "hammer" : "arrow.triangle.branch", "PR",
            "bitbucket")
        if showAgents { add("barAgents", "cpu", "AI") }
        if options.flag("barAttention", true) { result.append(attention) }
        if result.isEmpty { return [Metric(id: "app", symbol: "checklist", label: "Sprint", value: "")] }
        return barOrder.compactMap { id in result.first { $0.id == id } }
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
            add("important", L("Требуют внимания", "Needs attention"), rows.filter(important))
            let rest = rows.filter { !important($0) }
            if tab == 1 {
                add("open", L("Открытые", "Open"), rest)
            } else {
                for (id, name) in taskGroups { add(id, name, rest.filter { $0.str("group") == id }) }
            }
        } else {
            let roots = agents.filter(\.isRoot)
            if !options.strings("limitProviders").isEmpty {
                groups.append(
                    RowGroup(id: "limits", title: L("Остаток лимитов", "Usage remaining"), items: []))
            }
            add(
                "nestedLive", L("Активные подагенты", "Active subagents"),
                agents.filter { $0.flag("nested") && $0.flag("live") })
            for (id, name) in agentStates {
                add(id, name, roots.filter { $0.str("state") == id })
            }
            add(
                "nested", L("Остальные подагенты", "Other subagents"),
                agents.filter { $0.flag("nested") && !$0.flag("live") })
            add(
                "process", L("Процессы без сессии", "Processes without a session"),
                agents.filter { !$0.flag("nested") && $0.str("client") == "process" })
        }
        let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        return order(.sections(tab)).compactMap { byID[$0] }
    }
    // Keep the summary stable during disclosure. Only secondary fields enter the
    // animated region. Linked PRs and agents have their own action lines there.
    struct RowSummary {
        let header: [String]
        let additional: [String]
    }

    func labels(_ row: Object, tab: Int) -> RowSummary {
        let states = options.flag("showAgentState", true)
        if tab == 2 {
            let state = states ? agentStateName(row.str("state")) : ""
            let fields = [row.agentName, state, shortTime(row.int("updated"))]
            let title =
                options.flag("showNames", true) ? row.str("title").nonempty ?? row.agentName : row.agentName
            return RowSummary(header: fields.filter { !$0.isEmpty && $0 != title }, additional: [])
        }
        let prs = linked(row, "prs")
        let workers = states ? linked(row, "workers") : []
        let pr =
            tab == 1
            ? row
            : (prs.first { $0.obj("ci").failed }
                ?? prs.first { $0.flag("urgent") } ?? prs.first ?? [:])
        let waiting = workers.contains { $0.str("state") == "waiting" }
        var primary: [String] = []
        var secondary: [String] = []
        if tab == 1 {
            let goal = pr.int("approvalGoal")
            primary.append(
                L("Одобрили", "Approvals") + " \(pr.int("approved"))" + (goal > 0 ? "/\(goal)" : ""))
        }
        primary.append(pr.obj("ci").buildTitle)
        if tab == 1 {
            if pr.str("status") != "Одобрен" || !pr.flag("approvalReached") { primary.append(pr.pullStatus) }
            if waiting { primary.append(L("Агент ждёт ответа", "Agent needs a reply")) }
            return RowSummary(header: Array(primary.filter { !$0.isEmpty }.prefix(3)), additional: [])
        }
        let status = row.issueStatus
        if row.str("group") == "blocked" && !(waiting && pr.obj("ci").failed) { primary.append(status) }
        if waiting {
            primary.append(L("Агент ждёт ответа", "Agent needs a reply"))
        } else if let agent = workers.first(where: { $0.flag("urgent") || $0.flag("live") }) {
            let label = [
                "running": L("Агент работает", "Agent running"), "ready": L("Ответ готов", "Response ready"),
                "unread": L("Новый ответ", "New response"),
                "failed": L("Ошибка агента", "Agent error"),
            ]
            primary.append(label[agent.str("state")] ?? "")
        }
        if status != pr.pullStatus { secondary.append(status) }
        if pr.int("tasks") > 0 {
            let count = L("Открытых задач ревью \(pr.int("tasks"))", "Open review tasks: \(pr.int("tasks"))")
            primary.append(count)
            secondary.append(count)
        }
        if !pr.key.isEmpty { primary.append("PR \(pr.str("id")) \(pr.pullStatus)") }
        if row.flag("merged") {
            let count = L("Подзадач \(row.rows("children").count)", "Subtasks: \(row.rows("children").count)")
            primary.append(count)
            secondary.append(count)
        }
        if primary.allSatisfy(\.isEmpty) { primary.append(status) }
        let header = Array(primary.filter { !$0.isEmpty }.prefix(2))
        return RowSummary(
            header: header, additional: secondary.filter { !$0.isEmpty && !header.contains($0) })
    }

    func summary(_ row: Object, tab: Int, compact: Bool = false) -> String {
        let fields = labels(row, tab: tab)
        return (compact ? fields.header : fields.header + fields.additional).compactJoined
    }
}
let services = ["jira", "bitbucket", "jenkins"]
let serviceNames = ["jira": "Jira", "bitbucket": "Bitbucket", "jenkins": "Jenkins"]
var taskGroups: [(String, String)] {
    [
        ("blocked", L("В ожидании", "On hold")), ("active", L("В работе", "In progress")),
        ("review", L("На ревью", "In review")), ("todo", L("В очереди", "To do")),
        ("done", L("Готово", "Done")),
    ]
}
var agentStates: [(String, String)] {
    [
        ("waiting", L("Ждут ответа", "Awaiting a reply")),
        ("failed", L("Прерваны и ошибки", "Interrupted or failed")), ("unread", L("Непрочитанные", "Unread")),
        ("ready", L("Готовы к разбору", "Ready for review")), ("running", L("Работают", "Running")),
        ("unknown", L("Без статуса", "Unknown status")),
        ("read", L("Просмотрены", "Reviewed")),
        ("archived", L("В архиве", "Archived")),
    ]
}
let agentStateLabels = [
    "waiting": ("Ждёт ответа", "Needs a reply"), "failed": ("Ошибка", "Error"),
    "unread": ("Не прочитано", "Unread"), "ready": ("К разбору", "To review"),
    "running": ("Работает", "Running"), "unknown": ("Нет статуса", "Unknown status"),
    "read": ("Просмотрено", "Reviewed"), "archived": ("В архиве", "Archived"),
]
func agentStateName(_ id: String) -> String {
    guard let (ru, en) = agentStateLabels[id] else { return "" }
    return L(ru, en)
}
/// The panel and the island use the same reset time and display the same window names.
struct QuotaWindow {
    let remaining: Int?
    let label: String
    let reset: Date?

    init(_ item: Object, provider: String, now: Date = Date()) {
        let group = item.str("group")
        label =
            [
                provider == "codex" ? "Codex" : "Antigravity",
                group.lowercased() == provider ? "" : quotaLabel(group), quotaLabel(item.str("window")),
            ].compactJoined
        let date: Date?
        if item.int("reset") > 0 {
            date = Date(timeIntervalSince1970: Double(item.int("reset")))
        } else if let iso = item.str("reset").nonempty {
            date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: iso.contains(".")).parse(iso)
        } else {
            date = nil
        }
        let expired = date.map { $0 <= now } ?? false
        reset = expired ? nil : date
        let value = item.int("remaining", -1)
        remaining = !expired && (0...100).contains(value) ? value : nil
    }
}

// The engine sends a small set of window labels. Never translate arbitrary provider names.
private func quotaLabel(_ value: String) -> String {
    guard AppLanguage.current == .english else { return value }
    let parts = value.split(separator: " ")
    if parts.count == 2 {
        if parts[0] == "Группа", let number = Int(parts[1]) { return "Group \(number)" }
        if let count = Int(parts[0]) {
            switch parts[1] {
            case "д", "дн.": return "\(count)d"
            case "ч": return "\(count)h"
            case "мин": return "\(count) min"
            default: break
            }
        }
    }
    return appText(value)
}

func shortTime(_ stamp: Int) -> String {
    guard stamp > 0 else { return "" }
    let date = Date(timeIntervalSince1970: Double(stamp))
    return date.formatted(
        Date.FormatStyle(
            date: Calendar.current.isDateInToday(date) ? .omitted : .numeric,
            time: .shortened, locale: AppLanguage.current.locale))
}

extension Object {
    var wire: String? {
        guard JSONSerialization.isValidJSONObject(self),
            let bytes = try? JSONSerialization.data(withJSONObject: self, options: .withoutEscapingSlashes)
        else { return nil }
        return String(data: bytes, encoding: .utf8)
    }
}
