import RyokuDesign

// Persist stable keys. Numeric tab IDs are part of the engine protocol.
enum MenuOrder: String {
    case tabs = "tabOrder"
    case bar = "barOrder"
    case issues = "issueOrder"
    case pulls = "prOrder"
    case agents = "agentOrder"

    static func sections(_ tab: Int) -> MenuOrder { [Self.issues, .pulls, .agents][tab] }

    var entries: [(String, String)] {
        switch self {
        case .tabs:
            return [("issues", L("Задачи", "Issues")), ("pulls", "PR"), ("agents", L("Агенты", "Agents"))]
        case .bar:
            return [
                ("barIssues", L("Задачи", "Issues")), ("barPrs", "PR"), ("barAgents", L("Агенты", "Agents")),
                ("barAttention", L("К разбору", "To review")),
            ]
        case .issues: return [("important", L("Требуют внимания", "Needs attention"))] + taskGroups
        case .pulls:
            return [("important", L("Требуют внимания", "Needs attention")), ("open", L("Открытые", "Open"))]
        case .agents:
            var result = agentStates
            result.insert(
                contentsOf: [
                    ("limits", L("Остаток лимитов", "Usage remaining")),
                    ("nestedLive", L("Активные подагенты", "Active subagents")),
                ], at: 5)
            return result + [
                ("nested", L("Остальные подагенты", "Other subagents")),
                ("process", L("Процессы без сессии", "Processes without a session")),
            ]
        }
    }

    var defaults: [String] { entries.map(\.0) }

    // These options filter several sections, so they don't move with any one section.
    var filters: [(String, String)] {
        switch self {
        case .pulls: [("showDrafts", L("Показывать черновики", "Show drafts"))]
        case .agents:
            [
                ("showNested", L("Вложенные сессии", "Nested sessions")),
                ("showUnlinked", L("Без связи с задачей", "Sessions without an issue")),
                ("showOrchestrated", L("Исполнители Agent Routes", "Agent Routes workers")),
            ]
        default: []
        }
    }

    func visibilityKey(_ id: String) -> String? {
        switch self {
        case .issues:
            return [
                "important": "prioritize", "blocked": "showBlocked", "active": "showActive",
                "review": "showReview", "todo": "showTodo", "done": "showDone",
            ][id]
        case .pulls: return id == "important" ? "prioritize" : nil
        case .bar: return id
        case .tabs, .agents: return nil
        }
    }
}

extension Dashboard {
    func order(_ kind: MenuOrder) -> [String] {
        let saved = options.strings(kind.rawValue)
        var remaining = kind.defaults
        if kind == .agents && saved.isEmpty && !options.flag("prioritize", true) {
            remaining.removeAll { $0 == "running" }
            remaining.insert("running", at: 0)
        }
        let sorted = saved.compactMap { id -> String? in
            guard let index = remaining.firstIndex(of: id) else { return nil }
            return remaining.remove(at: index)
        }
        return sorted + remaining
    }

    var barOrder: [String] { order(.bar) }
    var tabOrder: [Int] {
        let ids = MenuOrder.tabs.defaults
        return order(.tabs).compactMap { ids.firstIndex(of: $0) }.filter { showAgents || $0 != 2 }
    }
    var tabs: [RyokuTab] {
        let items = [
            RyokuTab(id: 0, title: L("Задачи", "Issues"), symbol: "checklist", count: tasks.count),
            RyokuTab(id: 1, title: "PR", symbol: "arrow.triangle.branch", count: pulls.count),
            RyokuTab(id: 2, title: L("Агенты", "Agents"), symbol: "cpu", count: data.int("sessionCount")),
        ]
        return tabOrder.map { items[$0] }
    }
}
