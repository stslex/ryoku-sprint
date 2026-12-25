import RyokuDesign
import SwiftUI

struct SprintRow: View {
    @ObservedObject var store: Store
    let row: Object
    let page: Int
    var tab: Int { page == 3 ? 2 : page }
    @Environment(\.ryokuMotion) private var motion
    @Environment(\.colorSchemeContrast) private var contrast

    private var presentation: RowPresentation { RowPresentation(row: row, tab: tab, model: store.dashboard) }
    private var metrics: RyokuMetrics { RyokuMetrics(compact: store.options.str("density") == "compact") }
    private var indent: CGFloat { metrics.glyphSize + metrics.rowGap }

    func rowLabel(expanded: Bool, allowsExpansion: Bool = true, active: Bool) -> some View {
        let item = presentation
        return DisclosureRowLabel(
            title: item.title, detail: store.dashboard.summary(row, tab: tab, compact: true),
            identifier: item.identifier, symbol: item.symbol, tint: item.tint, metrics: metrics,
            expanded: expanded, important: item.important, expandable: allowsExpansion && item.expandable,
            running: item.running && active)
    }

    private func toggle() {
        guard store.index == page else { return }
        store.toggle(row.key)
    }

    var body: some View {
        let item = presentation
        let expandable = item.expandable
        let expanded = expandable && store.views[page].expanded == row.key
        let tint = item.tint
        let active = store.index == page && store.layer != .filters
        VStack(alignment: .leading, spacing: 0) {
            if expandable {
                RyokuRowButton(inset: 10, action: toggle) {
                    rowLabel(expanded: expanded, active: active)
                }
                .accessibilityValue(expanded ? L("Развёрнуто", "Expanded") : L("Свёрнуто", "Collapsed"))
                .contextMenu {
                    Button(
                        expanded ? L("Свернуть", "Collapse") : L("Подробности", "Show details"),
                        action: toggle)
                    actions
                }
            } else {
                rowLabel(expanded: false, active: active).padding(.horizontal, 10).accessibilityElement(
                    children: .combine)
            }
            VStack(alignment: .leading, spacing: 0) {
                if let issue = item.primaryIssue {
                    external(issue, label: item.issueLabel(issue))
                        .font(RyokuType.detail).buttonStyle(.link)
                        .lineLimit(expanded || !expandable ? nil : 2)
                        .padding(.leading, indent).padding(.bottom, 6)
                }
                if !row.flag("merged") { children }
                if expandable {
                    DisclosureContent(expanded: expanded) {
                        if row.flag("merged") { children }
                        details.padding(.bottom, 10)
                    }
                }
            }.padding(.horizontal, 10)
        }
        .multilineTextAlignment(.leading)
        .ryokuRowSurface(expanded ? tint.opacity(0.095) : .clear)
        .contentShape(Rectangle())
        .overlay {
            RyokuMetrics.rowShape
                .strokeBorder(
                    tint.opacity(contrast == .increased ? 1 : 0.68),
                    lineWidth: contrast == .increased ? 2 : 1
                )
                .opacity(store.views[page].focus == row.key ? 1 : 0)
                .allowsHitTesting(false)
        }
        .ryokuRevealOnExpansion(expanded)
    }

    @ViewBuilder private var children: some View {
        ForEach(row.rows("children"), id: \.key) { child in
            let pulls = presentation.pulls.filter { $0.strings("keys").contains(child.str("id")) }
            let expandable = child.link != nil || !pulls.isEmpty
            let active = expandable && store.views[page].child == child.key
            let label = HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(RyokuInk.secondary)
                    .accessibilityHidden(
                        true)
                Text(child.label).lineLimit(active || !expandable ? nil : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(child.str("id")).font(RyokuType.identifier).foregroundStyle(RyokuInk.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                if expandable { DisclosureMark(expanded: active).foregroundStyle(RyokuInk.secondary) }
            }.frame(maxWidth: .infinity, minHeight: 26, alignment: .leading).contentShape(Rectangle())
            VStack(alignment: .leading, spacing: 4) {
                if expandable {
                    RyokuRowButton {
                        store.views[page].child = active ? nil : child.key
                    } label: {
                        label
                    }
                    .accessibilityValue(
                        active ? L("Развёрнуто", "Expanded") : L("Свёрнуто", "Collapsed"))
                } else {
                    label
                }
                DisclosureContent(expanded: active || !expandable) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let status = child.issueStatus.nonempty {
                            Text(status).foregroundStyle(RyokuInk.secondary)
                        }
                        if let url = child.link {
                            Button(L("Открыть в Jira ↗", "Open in Jira ↗")) { store.open(url) }
                        }
                        ForEach(pulls, id: \.key) { pr in
                            external(pr, label: "PR " + [pr.str("id"), pr.pullStatus].compactJoined)
                        }
                    }
                }
            }.ryokuRowSurface().font(RyokuType.detail).buttonStyle(.link).padding(.leading, indent)
                .padding(.bottom, 4).clipped().contentShape(Rectangle())
                .ryokuRevealOnExpansion(active)
        }
    }

    @ViewBuilder private func external(_ item: Object, label: String) -> some View {
        if let url = item.link { Button(label + " ↗") { store.open(url) } } else { Text(label) }
    }

    private var details: some View {
        let item = presentation
        let summary = store.dashboard.summary(row, tab: tab, compact: true)
        return VStack(alignment: .leading, spacing: 8) {
            if let extra = item.extraSummary.nonempty {
                Text(extra).foregroundStyle(RyokuInk.secondary)
            }
            if let activity = item.activity {
                AgentActivityView(activity: activity, running: item.running)
                    .ryokuMotion(motion.enabled && store.index == page && store.layer != .filters)
            }
            if let description = item.details.nonempty {
                Text(description).lineSpacing(3).foregroundStyle(RyokuInk.secondary).textSelection(.enabled)
            }
            ForEach(item.pulls, id: \.key) { pull in
                let status = pull.pullStatus
                let caption = [pull.str("id"), pull.str("title"), summary.contains(status) ? "" : status]
                external(pull, label: "PR " + caption.compactJoined)
                let ci = pull.obj("ci")
                if ci.link != nil || (!ci.buildTitle.isEmpty && !summary.contains(ci.buildTitle)) {
                    external(
                        ci,
                        label: summary.contains(ci.buildTitle)
                            ? L("Открыть сборку", "Open build") : ci.buildTitle)
                }
            }
            ForEach(item.remainingIssues, id: \.key) { issue in
                external(issue, label: item.issueLabel(issue))
            }
            ForEach(item.workers, id: \.key) { agent in
                let label =
                    store.options.flag("showNames", true)
                    ? agent.str("title").nonempty ?? agent.agentName : agent.agentName
                let state =
                    store.options.flag("showAgentState", true) ? agentStateName(agent.str("state")) : ""
                let visible =
                    summary.localizedCaseInsensitiveContains(state)
                    || (agent.str("state") == "ready" && summary.contains(L("Ответ готов", "Response ready")))
                let caption = [
                    agent.agentName == label ? "" : agent.agentName,
                    label.nonempty ?? L("Агент", "Agent"), visible ? "" : state,
                ]
                .compactJoined
                if !agent.str("open").isEmpty {
                    Button(caption + " ↗") { store.session("open", agent.key) }
                } else {
                    Text(caption)
                }
            }
            if row.obj("ci").link != nil { external(row.obj("ci"), label: L("Открыть сборку", "Open build")) }
            if item.hasActions {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions }.fixedSize()
                    VStack(alignment: .leading, spacing: 6) { actions }
                }.buttonStyle(RyokuActionStyle()).controlSize(.small)
            }
        }
        .padding(.leading, indent).padding(.top, 4)
        .font(RyokuType.detail).buttonStyle(.link).clipped()
    }

    @ViewBuilder private var actions: some View {
        if let url = row.link {
            Button(tab == 0 ? L("Открыть в Jira ↗", "Open in Jira ↗") : L("Открыть PR ↗", "Open PR ↗")) {
                store.open(url)
            }
        }
        if tab == 2 {
            if let open = row.str("open").nonempty {
                Button(appText(open)) { store.session("open", row.key) }
            }
            if presentation.canMark {
                if row.str("state") == "archived" {
                    Button(L("Вернуть", "Restore")) { store.session("restore", row.key) }
                } else {
                    let read = row.str("state") == "read"
                    Button(read ? L("Не прочитано", "Mark as unread") : L("Прочитано", "Mark as read")) {
                        store.session(read ? "unread" : "read", row.key)
                    }
                    Button(L("В архив", "Archive")) { store.session("archived", row.key) }
                }
            }
        }
    }
}

struct Quotas: View {
    @Environment(\.ryokuMotion) private var motion
    let model: Dashboard

    var body: some View {
        ForEach(model.options.strings("limitProviders"), id: \.self) { provider in
            let limits = model.data.obj("limits")
            let items = limits.rows(provider)
            let name = provider == "codex" ? "Codex" : "Antigravity"
            VStack(alignment: .leading, spacing: 6) {
                if items.isEmpty {
                    Text(
                        name
                            + (limits[provider] == nil
                                ? L(" · Обновление…", " · Refreshing…") : L(" · Нет данных", " · No data")))
                }
                ForEach(items.indices, id: \.self) { index in
                    let quota = QuotaWindow(items[index], provider: provider)
                    HStack {
                        Text(quota.label)
                        Spacer()
                        if let remaining = quota.remaining {
                            ProgressView(value: Double(remaining), total: 100)
                                .tint(remaining < 15 ? .orange : .accentColor).frame(width: 84)
                                .animation(motion.settle, value: remaining)
                                .accessibilityHidden(true)
                            HStack(spacing: 0) {
                                CountText(remaining)
                                Text("%")
                            }.fontWeight(.medium)
                                .accessibilityElement(children: .combine)
                        } else {
                            Text(L("Нет данных", "No data"))
                        }
                    }
                    if let date = quota.reset {
                        Text(L("Сброс ", "Resets ") + shortTime(Int(date.timeIntervalSince1970)))
                            .foregroundStyle(
                                .secondary)
                    }
                }
            }.font(RyokuType.detail).padding(12)
                .background(
                    .primary.opacity(0.04), in: RyokuMetrics.rowShape)
        }
    }
}
