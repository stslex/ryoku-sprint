import SwiftUI

struct SprintRow: View {
    @ObservedObject var store: Store
    let row: Object
    let tab: Int
    @State private var hovering = false
    var expanded: Bool { store.view.expanded == row.key }
    var compact: Bool { store.options.str("density") == "compact" }
    var symbol: String {
        if row.obj("ci").failed || row.str("state") == "failed" { return "xmark.circle.fill" }
        if row.str("group") == "blocked" { return "exclamationmark.octagon.fill" }
        if tab == 1 { return "arrow.triangle.branch" }
        if tab == 2 {
            return [
                "running": "waveform", "ready": "checkmark.circle",
                "waiting": "bubble.left.and.exclamationmark.bubble.right", "archived": "archivebox",
                "unread": "envelope.badge", "read": "envelope.open",
            ][row.str("state")] ?? "cpu"
        }
        return ["done": "checkmark.circle.fill", "review": "text.bubble", "active": "circle.lefthalf.filled"][
            row.str("group")] ?? "circle"
    }
    var tint: Color {
        if row.obj("ci").failed || row.str("state") == "failed" || row.str("group") == "blocked" { return .red }
        if row.flag("urgent") { return .orange }
        if row.str("group") == "done" || row.str("state") == "ready" { return .green }
        return .accentColor
    }
    var title: String {
        if tab == 1 && row.str("title") == row.str("branch") && row.rows("issueLinks").count == 1 {
            return row.rows("issueLinks")[0].label
        }
        return row.label
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                store.toggle(row.key)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol).foregroundStyle(tint).font(.system(size: 15, weight: .medium))
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            let tag = tab == 2 ? row.strings("keys").first ?? "" : row.str("id")
                            if !tag.isEmpty {
                                Text(tag).font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(title).font(.system(size: 14, weight: .medium)).lineLimit(expanded ? nil : 1)
                        }
                        let summary = store.dashboard.summary(row, tab: tab)
                        if !summary.isEmpty {
                            Text(summary).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(
                                expanded ? nil : 1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(
                        .secondary)
                }.frame(minHeight: compact ? 40 : 50).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Развёрнуто" : "Свёрнуто")
            .contextMenu {
                Button(expanded ? "Свернуть" : "Подробности") { store.toggle(row.key) }
                actions
            }
            if !row.flag("merged") || expanded { children }
            if expanded { details }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 10)
        .padding(.bottom, expanded ? 10 : 0)
        .background(
            Color.accentColor.opacity(expanded ? 0.095 : hovering ? 0.06 : 0),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10).stroke(
                store.view.focus == row.key ? Color.accentColor.opacity(0.65) : .clear)
        )
        .onHover { hovering = $0 }
    }
    @ViewBuilder var children: some View {
        ForEach(row.rows("children"), id: \.key) { child in
            let active = store.view.child == child.key
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    store.view.child = active ? nil : child.key
                } label: {
                    Label(child.joined(["id", "title"]), systemImage: "arrow.turn.down.right").lineLimit(
                        active ? nil : 1)
                }.buttonStyle(.plain)
                if active {
                    Text(child.str("status")).foregroundStyle(.secondary)
                    if let url = child.link { Button("Открыть в Jira ↗") { store.open(url) } }
                    ForEach(
                        store.dashboard.linked(row, "prs").filter {
                            $0.strings("keys").contains(child.str("id"))
                        }, id: \.key
                    ) { pr in
                        external(pr, label: "PR " + pr.joined(["id", "status"]))
                    }
                }
            }.font(.callout).buttonStyle(.link).padding(.leading, 30).padding(.bottom, 6)
        }
    }
    @ViewBuilder func external(_ item: Object, label: String) -> some View {
        if let url = item.link { Button(label + " ↗") { store.open(url) } } else { Text(label) }
    }
    var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            let text = description
            if !text.isEmpty { Text(text).foregroundStyle(.secondary).textSelection(.enabled) }
            ForEach(store.dashboard.linked(row, "prs") + row.rows("issueLinks"), id: \.key) { item in
                external(item, label: item.joined(["id", "title", "status"]))
                build(item.obj("ci"))
            }
            ForEach(store.dashboard.linked(row, "workers"), id: \.key) { item in
                let caption = [item.label, stateNames[item.str("state")] ?? ""].compactJoined
                if !item.str("open").isEmpty {
                    Button(caption + " ↗") { store.session("open", item.key) }
                } else {
                    Text(caption)
                }
            }
            build(row.obj("ci"))
            HStack(spacing: 10) { actions }.buttonStyle(.bordered).controlSize(.small)
        }.padding(.leading, 30).font(.callout).buttonStyle(.link)
    }
    @ViewBuilder func build(_ ci: Object) -> some View {
        if !ci.isEmpty { external(ci, label: ci.buildTitle.nonempty ?? "Сборка") }
    }
    var description: String {
        if tab == 0 { return row.str("status") }
        if tab == 1 {
            return [
                row.str("repo"), "\(row.str("branch")) → \(row.str("target"))",
                "Комментариев \(row.int("comments"))", "Ревьюеров \(row.int("reviewers"))",
                row.obj("ci").isEmpty ? "Нет данных о сборке" : "",
            ].compactJoined
        }
        var values = [
            row.joined([
                "project", "branch", "parentTitle", "orchestrator", "route", "nickname", "model", "effort",
                "phase", "backend",
            ])
        ]
        if row.flag("inferred") { values.append("Связано по ветке") }
        for (field, title) in [("steps", "Шагов"), ("tokens", "Токенов"), ("elapsed", "Секунд")]
        where !row.str(field).isEmpty {
            values.append(title + " " + row.str(field))
        }
        if row.int("size") > 0 { values.append("Контекст \(row.int("used")) / \(row.int("size"))") }
        if row.str("open").isEmpty { values.append("Ссылка на чат недоступна") }
        return values.compactJoined
    }
    @ViewBuilder var actions: some View {
        if let url = row.link { Button(tab == 0 ? "Открыть в Jira ↗" : "Открыть PR ↗") { store.open(url) } }
        if tab == 2 {
            if let open = row.str("open").nonempty { Button(open) { store.session("open", row.key) } }
            if !row.flag("live") && row.str("client") != "process" {
                if row.str("state") == "archived" {
                    Button("Вернуть") { store.session("restore", row.key) }
                } else {
                    let read = row.str("state") == "read"
                    Button(read ? "Не прочитано" : "Прочитано") {
                        store.session(read ? "unread" : "read", row.key)
                    }
                    Button("В архив") { store.session("archived", row.key) }
                }
            }
        }
    }
}

struct Quotas: View {
    let model: Dashboard
    var body: some View {
        ForEach(model.options.strings("limitProviders"), id: \.self) { provider in
            let limits = model.data.obj("limits")
            let items = limits.rows(provider)
            let name = provider == "codex" ? "Codex" : "Antigravity"
            VStack(alignment: .leading, spacing: 6) {
                if items.isEmpty { Text(name + (limits[provider] == nil ? " · Обновление…" : " · Нет данных")) }
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    let stamp = item.int("reset")
                    let date =
                        stamp > 0
                        ? Date(timeIntervalSince1970: Double(stamp))
                        : ISO8601DateFormatter().date(from: item.str("reset"))
                    let expired = date.map { $0 <= Date() } ?? false
                    HStack {
                        Text(
                            [
                                name, item.str("group").lowercased() == provider ? "" : item.str("group"),
                                item.str("window"),
                            ].compactJoined)
                        Spacer()
                        if expired || item.str("remaining").isEmpty {
                            Text("Нет данных")
                        } else {
                            ProgressView(value: Double(item.int("remaining")), total: 100).frame(width: 74)
                            Text("\(item.int("remaining"))%").monospacedDigit()
                        }
                    }
                    if let date, !expired {
                        Text("Сброс " + shortTime(Int(date.timeIntervalSince1970))).foregroundStyle(.secondary)
                    }
                }
            }.font(.callout).padding(10)
        }
    }
}
