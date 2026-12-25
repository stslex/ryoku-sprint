import RyokuDesign
import SwiftUI

/// One source of truth for the pointer, keyboard and accessibility disclosure affordances.
struct RowPresentation {
    let row: Object
    let tab: Int
    let model: Dashboard

    static func canExpand(_ row: Object, tab: Int, model: Dashboard) -> Bool {
        RowPresentation(row: row, tab: tab, model: model).expandable
    }

    var pulls: [Object] { model.linked(row, "prs") }
    var workers: [Object] { model.linked(row, "workers") }
    var issues: [Object] { row.rows("issueLinks") }
    var primaryIssue: Object? { tab == 2 ? issues.first : nil }
    var remainingIssues: ArraySlice<Object> { issues.dropFirst(tab == 2 ? 1 : 0) }
    var canMark: Bool {
        tab == 2 && !row.key.isEmpty && row.str("client") != "process"
            && !row.flag("live") && !["running", "waiting"].contains(row.str("state"))
    }
    var hasActions: Bool {
        row.link != nil || canMark || (tab == 2 && !row.str("open").isEmpty)
    }
    var expandable: Bool {
        if hasActions || row.obj("ci").link != nil || (row.flag("merged") && !row.rows("children").isEmpty)
            || !pulls.isEmpty || !workers.isEmpty || !remainingIssues.isEmpty || activity != nil
        {
            return true
        }
        let context = details
        guard !context.isEmpty else { return false }
        let visible = model.labels(row, tab: tab).header
        return !visible.contains(context)
    }

    private var state: String {
        tab == 2 && model.options.flag("showAgentState", true) ? row.str("state") : ""
    }
    private var paused: Bool {
        tab == 0
            && (["blocked", "waiting"].contains(row.str("group")) || row.str("state") == "waiting"
                || (model.options.flag("showAgentState", true)
                    && workers.contains { $0.str("state") == "waiting" }))
    }
    private var failed: Bool {
        row.obj("ci").failed || (tab == 2 ? state == "failed" : row.failed)
            || pulls.contains { $0.obj("ci").failed }
    }
    var running: Bool { state == "running" }
    var important: Bool { failed || (tab != 2 && !paused && row.flag("urgent")) }
    var symbol: String {
        if failed { return "xmark.circle.fill" }
        if paused { return "pause.circle" }
        if tab == 1 {
            return row.obj("ci").str("state") == "running" ? "hammer.fill" : "arrow.triangle.branch"
        }
        if tab == 2 {
            return [
                "running": "waveform", "ready": "checkmark.circle", "waiting": "ellipsis.bubble",
                "archived": "archivebox", "unread": "envelope.badge", "read": "envelope.open",
            ][state] ?? "cpu"
        }
        return [
            "done": "checkmark.circle.fill", "review": "text.bubble", "active": "circle.lefthalf.filled",
        ][row.str("group")] ?? "circle"
    }
    var tint: Color {
        if failed { return RyokuInk.critical }
        if paused || state == "waiting" { return .secondary }
        if row.str("group") == "done" || state == "ready" { return RyokuInk.positive }
        if important { return RyokuInk.caution }
        if row.str("group") == "review" { return RyokuInk.review }
        if row.str("group") == "todo" || ["archived", "read", "unknown"].contains(state) {
            return .secondary
        }
        if tab == 1 { return RyokuInk.teal }
        return RyokuInk.accent
    }

    var title: String {
        if tab == 1 && row.str("title") == row.str("branch") && issues.count == 1 {
            return issues[0].label.nonempty ?? row.label
        }
        if tab == 2 {
            if model.options.flag("showNames", true), let title = row.str("title").nonempty { return title }
            return row.agentName.nonempty ?? L("Агент", "Agent")
        }
        return row.label
    }
    var identifier: String {
        if tab != 2 { return row.str("id") }
        return primaryIssue == nil ? row.strings("keys").first ?? "" : ""
    }
    func issueLabel(_ issue: Object) -> String {
        let showTitle = tab != 2 || model.options.flag("showNames", true)
        let name = showTitle && issue.str("title") != title ? issue.str("title") : ""
        return [issue.str("id"), name].compactJoined.nonempty ?? L("Задача в Jira", "Jira issue")
    }

    var activity: AgentActivity? {
        guard tab == 2, model.options.flag("showActivity", true) else { return nil }
        return AgentActivity(row, title: title)
    }

    var extraSummary: String { model.labels(row, tab: tab).additional.compactJoined }

    var details: String {
        if tab == 1 {
            let branch = [row.str("branch"), row.str("target")].filter { !$0.isEmpty }.joined(
                separator: " → ")
            var counts: [String] = []
            if row["reviewers"] != nil {
                counts.append(L("Ревьюеры", "Reviewers") + ": \(row.int("reviewers"))")
            }
            if row["comments"] != nil {
                counts.append(L("Комментарии", "Comments") + ": \(row.int("comments"))")
            }
            if row["tasks"] != nil {
                counts.append(L("Открытые задачи ревью", "Open review tasks") + ": \(row.int("tasks"))")
            }
            return [[row.str("repo"), branch].compactJoined, counts.compactJoined]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        guard tab == 2 else { return "" }
        let options = model.options
        var lines: [String] = []
        if options.flag("showModel", true) { lines.append(row.joined(["model", "effort", "backend"])) }
        let project = options.flag("showProject", true) ? row.str("project") : ""
        let branch = options.flag("showBranch", true) ? row.str("branch") : ""
        lines.append(
            [
                project, branch,
                !branch.isEmpty && row.flag("inferred") ? L("Связано по ветке", "Linked by branch") : "",
            ].compactJoined
        )
        if options.flag("showNames", true) {
            let parent = row.str("parentTitle").nonempty.map { L("Вложено в ", "Nested in ") + $0 } ?? ""
            lines.append([parent, row.str("nickname"), row.str("route")].compactJoined)
        }
        lines.append(row.str("orchestrator"))
        return lines.filter { !$0.isEmpty && $0 != title }.joined(separator: "\n")
    }
}
