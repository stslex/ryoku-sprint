import SwiftUI

struct Panel: View {
    @ObservedObject var store: Store
    @ObservedObject var updates: Updates
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @FocusState private var keys: Bool
    var model: Dashboard { store.dashboard }
    var data: Object { model.data }
    var groups: [RowGroup] {
        if store.layer == .history {
            return model.ready.isEmpty
                ? [] : [RowGroup(id: "inbox", title: "Готовы к разбору", items: model.ready)]
        }
        return model.groups(store.tab)
    }
    var body: some View {
        VStack(spacing: 0) {
            header.padding([.top, .horizontal], 16).padding(.bottom, 12)
            Divider()
            if store.layer == .filters {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Фильтры").font(.headline)
                            Spacer()
                            Button("Сбросить") { resetFilters() }
                        }
                        Filters(store: store, tab: store.tab, inPanel: true)
                    }.toggleStyle(.switch).controlSize(.small).padding(18)
                }
            } else {
                list
            }
            Divider()
            footer.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .onExitCommand { store.escape() }
        .onChange(of: store.index) { keys = true }
        .onChange(of: store.layer) { if store.layer != .filters { keys = true } }
    }
    func resetFilters() {
        var values = [SectionID.tasks, .pulls, .agents][store.tab].defaults
        if store.tab == 0 { values.removeValue(forKey: "groupMode") }
        if store.tab == 1 { values = ["showDrafts": false, "prioritize": true] }
        if store.tab == 2 {
            values = [
                "showNested": false, "showOrchestrated": true, "showUnlinked": true,
                "hiddenStates": ["archived"],
            ]
        }
        store.patch(values)
    }
    var header: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                if store.layer != nil { icon("chevron.left", "Назад") { store.layer = nil } }
                Text(store.layer == .history ? "К разбору" : "Sprint").font(
                    .system(size: 20, weight: .semibold, design: .rounded))
                Spacer()
                if store.layer != .history {
                    icon("slider.horizontal.3", "Фильтры", store.layer == .filters) {
                        store.layer = store.layer == .filters ? nil : .filters
                    }
                }
                icon(
                    store.history.isEmpty && model.ready.isEmpty ? "bell" : "bell.badge",
                    "События и готовые сессии", store.layer == .history
                ) {
                    store.layer = store.layer == .history ? nil : .history
                }
                icon("gearshape", "Настройки") { store.settings("overview") }
            }
            if store.layer != .history {
                Picker("Раздел", selection: Binding(get: { store.tab }, set: { store.choose($0) })) {
                    Text("Задачи  \(model.tasks.count)").tag(0)
                    Text("PR  \(model.pulls.count)").tag(1)
                    if model.showAgents { Text("Агенты  \(data.int("sessionCount"))").tag(2) }
                }.labelsHidden().pickerStyle(.segmented)
                if store.tab == 0 && data.int("sprintTotal") > 0 {
                    let done = data.int("sprintDone")
                    let total = data.int("sprintTotal")
                    HStack {
                        Text(data.obj("jira").strings("names").joined(separator: ", ").nonempty ?? "Спринт")
                            .lineLimit(1)
                        Spacer()
                        ProgressView(value: Double(done), total: Double(total)).frame(width: 100).tint(.green)
                        Text("\(done) из \(total)").monospacedDigit()
                    }.font(.callout).foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    if !model.ready.isEmpty {
                        Button("В архив · \(model.ready.count)") { store.command("archive ready") }
                    }
                    Spacer()
                    Button("Очистить историю") { store.clearHistory() }.disabled(store.history.isEmpty)
                }.controlSize(.small)
            }
        }
    }
    func icon(_ symbol: String, _ title: String, _ active: Bool = false, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .frame(width: 32, height: 32).contentShape(Rectangle())
                .background(
                    active ? Color.accentColor.opacity(0.17) : Color.primary.opacity(0.05), in: Circle())
        }.buttonStyle(.plain).accessibilityLabel(title)
    }
    var list: some View {
        let sections = groups
        let page = store.index
        let visible = sections.flatMap { group in
            (store.views[page].folds[group.id] ?? group.collapsed) ? [] : group.items
        }
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    messages
                    ForEach(sections) { group in
                        let folded = store.views[page].folds[group.id] ?? group.collapsed
                        Button {
                            store.views[page].folds[group.id] = !folded
                        } label: {
                            HStack {
                                Image(systemName: folded ? "chevron.right" : "chevron.down").font(
                                    .caption.bold()
                                ).frame(width: 10)
                                Text(group.title)
                                if !group.items.isEmpty { Text("\(group.items.count)").monospacedDigit() }
                                Spacer()
                            }.font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                                .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if !folded {
                            if group.id == "limits" { Quotas(model: model) }
                            ForEach(group.items, id: \.key) { row in
                                SprintRow(store: store, row: row, tab: page == 3 ? 2 : page).id(row.key)
                            }
                        }
                    }
                    if page == 3 && !store.history.isEmpty {
                        Text("История").font(.headline).padding(8)
                        ForEach(store.history) { event in
                            Button {
                                if !store.follow(event) { store.flash("Объект больше недоступен") }
                            } label: {
                                HStack {
                                    Image(
                                        systemName: event.data.int("tab") == 2 ? "cpu" : "arrow.triangle.branch"
                                    )
                                    Text(event.data.str("text")).lineLimit(3).multilineTextAlignment(.leading)
                                    Spacer()
                                    Text(event.at, style: .time).foregroundStyle(.secondary)
                                }.padding(9).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                    if sections.isEmpty && (page != 3 || store.history.isEmpty) { empty }
                }.scrollTargetLayout().padding(8)
            }
            .scrollPosition(
                id: Binding<String?>(
                    get: { store.views[page].anchor }, set: { if let id = $0 { store.views[page].anchor = id } }
                ), anchor: .top
            )
            .id(page)
            .animation(
                !reduceMotion && store.options.flag("animateTabs", true) ? .easeInOut(duration: 0.14) : nil,
                value: page
            )
            .focusable().focused($keys).focusEffectDisabled().onAppear { keys = true }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .space, .return]) { press in
                switch press.key {
                case .leftArrow, .rightArrow:
                    let count = model.showAgents ? 3 : 2
                    store.choose((store.tab + (press.key == .leftArrow ? count - 1 : 1)) % count)
                default:
                    guard !visible.isEmpty else { return .ignored }
                    let position = visible.firstIndex { $0.key == store.view.focus }
                    let i: Int
                    if press.key == .downArrow {
                        i = min(visible.count - 1, (position ?? -1) + 1)
                    } else if press.key == .upArrow {
                        i = max(0, (position ?? 1) - 1)
                    } else {
                        i = position ?? 0
                        store.toggle(visible[i].key)
                    }
                    store.view.focus = visible[i].key
                    reader.scrollTo(visible[i].key)
                }
                return .handled
            }
        }
    }
    @ViewBuilder var messages: some View {
        if let message = store.problem.nonempty ?? data.str("error").nonempty {
            Label(message, systemImage: "exclamationmark.triangle").padding(8)
        }
        if store.layer == nil {
            if store.tab == 2 {
                let offline = data.obj("feed").strings("offline")
                if !offline.isEmpty {
                    Text("Недоступны · " + offline.joined(separator: ", ")).foregroundStyle(.secondary).padding(
                        8)
                }
            } else {
                ForEach(store.tab == 0 ? ["jira"] : ["bitbucket", "jenkins"], id: \.self) { service in
                    let state = data.obj(service)
                    if let error = state.str("error").nonempty {
                        Label(
                            [serviceNames[service] ?? "", error, shortTime(state.int("synced"))].compactJoined,
                            systemImage: "icloud.slash"
                        )
                        .foregroundStyle(.secondary).padding(8)
                    }
                }
            }
        }
    }
    var empty: some View {
        let page = store.index
        let setup = page < 2 && !data.flag("configured")
        let busy = data.isEmpty && store.problem.isEmpty || data.flag("refreshing") && page < 2
        let hidden = filterActive
        let title =
            page == 3
            ? "Всё разобрано"
            : busy
                ? "Получаем данные…"
                : setup
                    ? "Подключите сервисы"
                    : hidden ? "Нет совпадений" : ["Нет задач", "Нет открытых PR", "Нет сессий"][min(page, 2)]
        return VStack(spacing: 12) {
            Image(systemName: page == 3 ? "checkmark.circle" : setup ? "link" : "tray").font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text(title).font(.headline)
            if setup && !busy {
                Text("Добавьте Jira, Bitbucket или Jenkins.\nАгентов можно смотреть без подключений.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Настроить подключения") { store.settings("connections") }.buttonStyle(
                    .borderedProminent)
            } else if hidden && page != 3 {
                Button("Показать фильтры") { store.layer = .filters }
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 64)
    }
    var filterActive: Bool {
        switch store.tab {
        case 0:
            return ["showActive", "showReview", "showTodo", "showBlocked", "showDone"].contains {
                !store.options.flag($0, true)
            }
        case 1: return !store.options.flag("showDrafts")
        default:
            return !store.options.strings("hiddenStates").isEmpty
                || !store.options.strings("hiddenProviders").isEmpty
        }
    }
    var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let event = store.notices.first {
                Button {
                    if !store.follow(event) { store.layer = .history }
                } label: {
                    Label(event.data.str("text"), systemImage: "bell.fill")
                        .lineLimit(3).multilineTextAlignment(.leading)
                }.buttonStyle(.plain).font(.callout)
            }
            if !store.feedback.isEmpty {
                HStack {
                    Text(store.feedback).lineLimit(3)
                    if store.undoCount > 0 { Button("Отменить") { store.command("undo archive") } }
                }.font(.callout)
            }
            if let version = updates.available {
                Button("Обновить до \(version)…") { store.settings("updates") }.buttonStyle(.link)
            }
            HStack {
                Button {
                    store.refresh()
                } label: {
                    Label(data.flag("refreshing") ? "Обновление…" : "Обновить", systemImage: "arrow.clockwise")
                }.disabled(data.flag("refreshing"))
                if let url = data.obj(store.tab == 0 ? "jira" : "bitbucket").link, store.tab != 2 {
                    Button(store.tab == 0 ? "Jira ↗" : "Bitbucket ↗") { store.open(url) }
                }
                Spacer()
                Button("Завершить Sprint") { NSApp.terminate(nil) }.foregroundStyle(.secondary)
            }.buttonStyle(.plain).font(.callout)
        }
    }
}
