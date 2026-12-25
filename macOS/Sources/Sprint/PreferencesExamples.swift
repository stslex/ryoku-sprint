import RyokuDesign
import SwiftUI

/// The panel's presentation layer renders fictional rows. No links or commands leave the example.
struct SettingsExample: View {
    enum Section { case tasks, pulls, agents }
    let section: Section
    let options: Object
    @Environment(\.ryokuMotion) private var motion
    @State private var expanded: String? = "helper"
    @State private var showAll = false

    private var sample: (tab: Int, model: Dashboard) {
        var data: Object = ["options": options]
        switch section {
        case .tasks:
            data["jira"] = ["rows": issues]
            return (0, Dashboard(data))
        case .pulls:
            data["bitbucket"] = ["rows": pulls]
            return (1, Dashboard(data))
        case .agents:
            // Keep the sample intact while the tracking switch folds it away.
            data["options"] = options.merging(["showAgents": true]) { _, value in value }
            data["feed"] = ["rows": agents]
            data["limits"] = [
                "codex": [["window": "5 ч", "remaining": 72]],
                "antigravity": [["window": "7 дн.", "remaining": 38]],
            ]
            return (2, Dashboard(data))
        }
    }

    var body: some View {
        let (tab, model) = sample
        let rows = model.groups(tab).flatMap(\.items)
        let limit = tab == 2 ? 1 : 2
        let metrics = RyokuMetrics(compact: options.str("density") == "compact")
        let caption = Label(L("Пример", "Preview"), systemImage: "eye")
            .font(RyokuType.detail).foregroundStyle(RyokuInk.secondary)
        VStack(alignment: .leading, spacing: 2) {
            if rows.count > limit {
                RyokuRowButton {
                    showAll.toggle()
                } label: {
                    HStack(spacing: 4) {
                        caption
                        Spacer()
                        Text(
                            showAll
                                ? L("Свернуть", "Show less")
                                : L("Ещё \(rows.count - limit)", "Show \(rows.count - limit) more"))
                        DisclosureMark(expanded: showAll)
                    }.font(RyokuType.detail).foregroundStyle(RyokuInk.accent)
                }
                .accessibilityValue(showAll ? L("Развёрнуто", "Expanded") : L("Свёрнуто", "Collapsed"))
            } else {
                caption.frame(minHeight: RyokuMetrics.control)
            }
            VStack(alignment: .leading, spacing: 2) {
                if rows.isEmpty {
                    Label(
                        L("Пример скрыт фильтрами", "Filters hide all sample rows"),
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                    .foregroundStyle(RyokuInk.secondary).frame(minHeight: metrics.rowHeight)
                }
                ForEach(rows.prefix(limit), id: \.key) { row in
                    exampleRow(RowPresentation(row: row, tab: tab, model: model), metrics: metrics)
                }
                DisclosureContent(expanded: showAll && rows.count > limit) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(rows.dropFirst(limit), id: \.key) { row in
                            exampleRow(RowPresentation(row: row, tab: tab, model: model), metrics: metrics)
                        }
                    }
                }
            }
            // Reserve two rows across all three subtask layouts so the filters stay in place.
            .frame(
                maxWidth: .infinity, minHeight: tab == 0 ? metrics.rowHeight * 2 + 2 : nil,
                alignment: .leading)
            if tab == 2 { Quotas(model: model) }
        }
        .padding(.vertical, 3)
        .animation(motion.settle, value: rows.map(\.key))
        .animation(motion.settle, value: options.str("groupMode"))
        .ryokuRevealOnExpansion(showAll)
        .animation(motion.settle, value: options.strings("limitProviders"))
    }

    private func exampleRow(_ item: RowPresentation, metrics: RyokuMetrics) -> some View {
        let row = item.row
        let children = row.rows("children")
        let inline = !row.flag("merged") && !children.isEmpty
        let canExpand = children.count > (inline ? 1 : 0) || item.activity != nil || !item.details.isEmpty
        let open = canExpand && expanded == row.key
        let summary = item.model.summary(row, tab: item.tab, compact: true)
        let details = [item.extraSummary, item.details].filter { !$0.isEmpty }.joined(separator: "\n")
        let label = DisclosureRowLabel(
            title: item.title, detail: summary, identifier: item.identifier,
            symbol: item.symbol, tint: item.tint, metrics: metrics, expanded: open,
            important: item.important, expandable: canExpand, running: item.running)
        return VStack(alignment: .leading, spacing: 0) {
            if canExpand {
                RyokuRowButton(inset: 8) {
                    expanded = open ? nil : row.key
                } label: {
                    label
                }
                .accessibilityValue(open ? L("Развёрнуто", "Expanded") : L("Свёрнуто", "Collapsed"))
            } else {
                label.padding(.horizontal, 8).accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 0) {
                if inline, let child = children.first {
                    childRow(child, more: open ? 0 : children.count - 1)
                }
                DisclosureContent(expanded: open) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(children.dropFirst(inline ? 1 : 0), id: \.key) { child in
                            childRow(child, more: 0)
                        }
                        if let activity = item.activity {
                            AgentActivityView(activity: activity, running: item.running)
                        }
                        if !details.isEmpty { Text(details).foregroundStyle(RyokuInk.secondary) }
                    }.padding(.bottom, 6)
                }
            }
            .font(RyokuType.detail)
            .padding(.leading, metrics.glyphSize + metrics.rowGap)
            .padding(.horizontal, 8)
        }
        .ryokuRowSurface(open ? item.tint.opacity(0.09) : .clear)
        .contentTransition(motion.enabled ? .opacity : .identity)
        .animation(motion.settle, value: summary)
        .animation(motion.settle, value: details)
        .animation(motion.settle, value: children.map(\.key))
        .ryokuRevealOnExpansion(open)
    }

    private func childRow(_ child: Object, more: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right").foregroundStyle(RyokuInk.secondary)
                .accessibilityHidden(true)
            Text(child.label)
            if more > 0 { Text("+\(more)").foregroundStyle(RyokuInk.secondary) }
            Spacer()
            Text(child.str("id")).font(RyokuType.identifier).foregroundStyle(RyokuInk.secondary)
        }.frame(minHeight: 24)
    }

    private var issues: [Object] {
        let tasks = [
            ("active", L("Поиск по истории", "Search history")),
            ("review", L("Подсветка совпадений", "Highlight matches")),
            ("todo", L("Фильтр по дате", "Filter by date")),
            ("blocked", L("Голосовой ввод", "Voice input")),
            ("done", L("Недавние запросы", "Recent searches")),
        ]
        let names = Dictionary(uniqueKeysWithValues: taskGroups)
        let visible: [Object] = tasks.enumerated().compactMap { index, task in
            guard let key = MenuOrder.issues.visibilityKey(task.0), options.flag(key, true) else {
                return nil
            }
            return [
                "id": "TASK-\(3352 + index)", "group": task.0, "title": task.1, "status": names[task.0] ?? "",
            ]
        }
        // Like Jira, a filtered parent leaves its children as independent issues.
        guard options.str("groupMode") != "separate", visible.count > 1,
            var parent = visible.first, parent.str("group") == "active"
        else { return visible }
        parent["children"] = Array(visible.dropFirst())
        parent["merged"] = options.str("groupMode") == "merge"
        return [parent]
    }

    private var pulls: [Object] {
        let goal = options.str("approvalMode") == "fixed" ? options.int("approvalTarget", 2) : 3
        let reached = goal <= 2
        var rows: [Object] = [
            [
                "id": "#42", "title": L("Поиск по истории", "Search history"),
                "approved": 2, "reviewers": 3, "approvalGoal": goal, "approvalReached": reached,
                "status": reached ? "Одобрен" : "На ревью", "ci": ["state": "success"],
                "branch": "search", "target": "main", "comments": 4, "tasks": 0,
            ]
        ]
        if options.flag("showDrafts") {
            rows.append([
                "id": "#43", "title": L("Фильтр по дате", "Filter by date"), "draft": true,
                "approved": 0, "reviewers": 3, "approvalGoal": goal, "status": "Черновик",
            ])
        }
        return rows
    }

    private var agents: [Object] {
        var rows: [Object] = [
            [
                "identity": "helper", "name": "Codex", "provider": "codex", "state": "running",
                "live": true,
                "title": L("Поиск по истории", "Search history"), "keys": ["TASK-3352"],
                "activity": L("Запускает тесты", "Running tests"), "project": "Journal",
                "branch": "TASK-3352/search",
                "model": "GPT", "effort": "high",
            ]
        ]
        if options.flag("showUnlinked", true) {
            rows.append([
                "identity": "review", "name": "Antigravity", "provider": "antigravity", "state": "read",
                "title": L("Проверка переводов", "Check translations"),
            ])
        }
        if options.flag("showNested") {
            rows.append([
                "identity": "worker", "name": "Codex", "provider": "codex", "state": "running",
                "live": true,
                "title": L("Проверка ввода", "Validate input"), "keys": ["TASK-3352"], "nested": true,
                "parentTitle": L("Поиск по истории", "Search history"),
            ])
        }
        if options.flag("showOrchestrated", true) {
            rows.append([
                "identity": "route", "name": "Codex", "provider": "codex", "state": "running", "live": true,
                "title": L("Анализ тестов", "Analyze tests"), "keys": ["TASK-3353"],
                "orchestrator": "Agent Routes",
            ])
        }
        return rows.filter {
            !options.strings("hiddenStates").contains($0.str("state"))
                && !options.strings("hiddenProviders").contains($0.str("provider"))
        }
    }
}

/// Follow the last edited event, without sending a notification or invoking a service.
struct NotificationExample: View {
    let options: Object
    let indicator: IndicatorMode
    let events: [(String, String)]
    @State private var event = "notifyBuildSuccess"
    @Environment(\.ryokuMotion) private var motion

    private var delivery: [String: [String]] {
        let config = options.obj("delivery")
        return Dictionary(
            uniqueKeysWithValues: events.map { id, _ in
                (id, ["bar", "desktop", "history"].filter { config.obj(id).flag($0) })
            })
    }

    private var title: String {
        let name = options.flag("showNames", true) ? L("Поиск по истории", "Search history") : "Codex"
        let votes = options.str("approvalMode") == "fixed" ? options.int("approvalTarget", 2) : 3
        // Match the engine's event vocabulary, including its locale-independent prefixes.
        switch event {
        case "notifyBuildFailure": return appText("Ошибка сборки · journal #42")
        case "notifyReview": return appText("PR #42 · Нужны правки")
        case "notifyApprovalReached": return appText("Набраны одобрения · journal #42 · Голосов \(votes)")
        case "notifyAgentWaiting": return appText("Ждёт ответа · \(name)")
        case "notifyAgentDone": return appText("Готово · \(name)")
        default: return appText("Сборка готова · journal #42")
        }
    }

    var body: some View {
        let routes = delivery
        let agent = event.hasPrefix("notifyAgent")
        let disabled = agent && !options.flag("showAgents", true)
        let failed = event == "notifyBuildFailure"
        let seconds = options.int("noticeSeconds", 15)
        let channels = (routes[event] ?? []).map { channel in
            switch channel {
            case "bar": indicator.title + L(" \(seconds) с", " \(seconds) sec")
            case "desktop": L("Система", "System")
            default: L("История", "History")
            }
        }
        let muted = disabled || channels.isEmpty
        let destinations =
            disabled
            ? L("Агенты отключены", "Agents are off")
            : channels.compactJoined.nonempty ?? L("Уведомления отключены", "Delivery off")
        VStack(alignment: .leading, spacing: 2) {
            Label(L("Пример", "Preview"), systemImage: "eye")
                .font(RyokuType.detail).foregroundStyle(RyokuInk.secondary)
            DisclosureRowLabel(
                title: title, detail: destinations,
                symbol: muted
                    ? "bell.slash" : failed ? "xmark.circle.fill" : agent ? "cpu" : "arrow.triangle.branch",
                tint: muted
                    ? .secondary : failed ? RyokuInk.critical : agent ? RyokuInk.accent : RyokuInk.teal,
                metrics: RyokuMetrics(compact: options.str("density") == "compact"), expandable: false
            )
            .padding(.horizontal, 8)
            .accessibilityElement(children: .combine)
            .contentTransition(motion.enabled ? .opacity : .identity)
        }
        .padding(.vertical, 4)
        .animation(motion.settle, value: event)
        .animation(motion.settle, value: destinations)
        .onChange(of: routes) { before, after in
            if let changed = events.first(where: { before[$0.0] != after[$0.0] }) {
                event = changed.0
            }
        }
    }
}
