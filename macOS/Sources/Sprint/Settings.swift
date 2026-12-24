import SwiftUI

enum SectionID: String, CaseIterable, Identifiable {
    case overview, bar, appearance, tasks, pulls, agents, alerts, connections, updates
    var id: String { rawValue }
    var info: (String, String) {
        switch self {
        case .overview: ("Обзор", "rectangle.grid.2x2")
        case .bar: ("Строка меню", "menubar.rectangle")
        case .appearance: ("Внешний вид", "paintpalette")
        case .tasks: ("Задачи", "checklist")
        case .pulls: ("Pull requests", "arrow.triangle.branch")
        case .agents: ("Агенты", "cpu")
        case .alerts: ("Уведомления", "bell")
        case .connections: ("Подключения", "link")
        case .updates: ("Обновления", "arrow.down.circle")
        }
    }
    var defaults: Object {
        switch self {
        case .overview: ["refreshMinutes": 3]
        case .bar:
            [
                "barStyle": "compact", "barIssues": true, "barPrs": true, "barAgents": true,
                "barAttention": true, "barIssueMode": "remaining", "barPrMode": "open",
                "barAgentMode": "active",
            ]
        case .appearance: ["density": "comfort", "prioritize": true, "rememberTab": true, "animateTabs": true]
        case .tasks:
            [
                "groupMode": "thread", "showDone": true, "showReview": true, "showTodo": true,
                "showBlocked": true, "showActive": true,
            ]
        case .pulls: ["showDrafts": false, "approvalMode": "all", "approvalTarget": 2]
        case .agents:
            [
                "showAgents": true, "showNested": false, "showOrchestrated": true, "showUnlinked": true,
                "showNames": true, "showAgentState": true, "showBranch": true, "showProject": true,
                "showActivity": true, "showModel": true, "hiddenProviders": [], "hiddenStates": ["archived"],
                "limitProviders": [],
            ]
        case .alerts:
            [
                "noticeSeconds": 15,
                "delivery": Dictionary(
                    uniqueKeysWithValues: events.map {
                        (
                            $0.0,
                            [
                                "bar": $0.0 != "notifyReview", "history": $0.0 != "notifyReview",
                                "desktop": false,
                            ]
                        )
                    }),
            ]
        default: [:]
        }
    }
}
private let events = [
    ("notifyBuildSuccess", "Сборка прошла"), ("notifyBuildFailure", "Сборка упала"),
    ("notifyReview", "Изменение ревью"), ("notifyApprovalReached", "Достаточно одобрений"),
    ("notifyAgentWaiting", "Нужен ответ"), ("notifyAgentDone", "Агент завершил работу"),
]
private let providers = [
    ("codex", "Codex"), ("codex-cli", "Codex CLI"), ("antigravity", "Antigravity"), ("hermes", "Hermes"),
    ("zai", "Z.ai"), ("opencode", "OpenCode"), ("claude", "Claude Code"), ("gemini", "Gemini CLI"),
    ("copilot", "Copilot CLI"), ("other", "Другие"),
]
private let taskFilters = [
    ("showActive", "В работе"), ("showBlocked", "Заблокированы"), ("showReview", "На ревью"),
    ("showTodo", "В очереди"), ("showDone", "Завершённые"),
]
private let sessionFilters = [
    ("showNested", "Вложенные сессии"), ("showUnlinked", "Без связи с задачей"),
    ("showOrchestrated", "Исполнители Agent Routes"),
]

struct Switches: View {
    @ObservedObject var store: Store
    let choices: [(String, String)]
    var list: String? = nil
    var hidden = false
    var body: some View {
        ForEach(choices, id: \.0) { key, title in
            Toggle(
                title,
                isOn: Binding(
                    get: {
                        if let list { return store.options.strings(list).contains(key) != hidden }
                        return store.options.flag(key)
                    },
                    set: { value in
                        if let list {
                            store.patch(["member": ["list": list, "key": key, "include": value != hidden]])
                        } else {
                            store.patch([key: value])
                        }
                    }))
        }
    }
}
struct Filters: View {
    @ObservedObject var store: Store
    let tab: Int
    var inPanel = false
    var body: some View {
        switch tab {
        case 0: Switches(store: store, choices: taskFilters)
        case 1:
            Switches(store: store, choices: [("showDrafts", "Показывать черновики")])
            if inPanel { Switches(store: store, choices: [("prioritize", "Сначала важное")]) }
        default:
            Switches(store: store, choices: sessionFilters)
            Switches(store: store, choices: agentStates, list: "hiddenStates", hidden: true)
        }
    }
}

final class SettingsRoute: ObservableObject {
    @Published var page: SectionID = .overview
}
struct PreferencesView: View {
    @ObservedObject var store: Store
    @ObservedObject var route: SettingsRoute
    @ObservedObject var updates: Updates
    @State private var undo: Object?
    @State private var confirm: String?
    var page: SectionID { route.page }
    var config: Object { store.options }
    var body: some View {
        NavigationSplitView {
            List(SectionID.allCases, selection: $route.page) { section in
                Label(section.info.0, systemImage: section.info.1).tag(section)
            }.navigationSplitViewColumnWidth(min: 170, ideal: 188, max: 228)
        } detail: {
            VStack(spacing: 0) {
                if page == .connections {
                    ConnectionList(model: store.connections)
                } else {
                    Form { content }.formStyle(.grouped).id(page)
                }
                if !store.feedback.isEmpty || !store.problem.isEmpty {
                    Text(store.problem.nonempty ?? store.feedback).font(.callout).padding(8)
                }
                if !page.defaults.isEmpty {
                    Divider()
                    HStack {
                        Button("Сбросить раздел") {
                            let fields = page.defaults
                            undo = config.filter { fields[$0.key] != nil }
                            store.patch(fields)
                        }
                        if let undo {
                            Button("Отменить сброс") {
                                store.patch(undo)
                                self.undo = nil
                            }
                        }
                        Spacer()
                        Text("Сохраняется автоматически").font(.caption).foregroundStyle(.secondary)
                    }.padding(16).disabled(config.isEmpty)
                }
            }.navigationTitle(page.info.0)
        }
        .onChange(of: page) { undo = nil }
        .frame(minWidth: 730, minHeight: 510)
    }
    func picker(_ key: String, _ label: String, _ items: [(String, String)]) -> some View {
        Picker(
            label,
            selection: Binding(get: { config.str(key).nonempty ?? items[0].0 }, set: { store.patch([key: $0]) })
        ) {
            ForEach(items, id: \.0) { item in Text(item.1).tag(item.0) }
        }
    }
    func number(_ key: String, _ title: String, _ range: ClosedRange<Int>, _ suffix: String = "") -> some View {
        let value = config.int(key, range.lowerBound)
        return Stepper(
            "\(title)   \(value)\(suffix)", value: Binding(get: { value }, set: { store.patch([key: $0]) }),
            in: range)
    }

    @ViewBuilder var content: some View {
        switch page {
        case .overview:
            Section("Сейчас в строке меню") {
                HStack(spacing: 14) {
                    ForEach(store.dashboard.metrics) { metric in
                        Label(metric.value, systemImage: metric.symbol).accessibilityLabel(
                            metric.label + " " + metric.value)
                    }
                }.monospacedDigit()
                number("refreshMinutes", "Период обновления", 1...30, " мин")
            }
            Section("Сервисы") {
                ForEach(services, id: \.self) { service in
                    let state = store.dashboard.data.obj(service)
                    LabeledContent(
                        serviceNames[service] ?? service,
                        value: state.str("error").nonempty ?? shortTime(state.int("synced")).nonempty
                            ?? "Нет данных")
                }
                Button("Настроить подключения…") { route.page = .connections }
            }
            Section("Локальная работа") {
                LabeledContent("Активных сессий", value: store.dashboard.data.str("live"))
                Button("Настроить агентов…") { route.page = .agents }
            }
        case .bar:
            picker(
                "barStyle", "Формат",
                [("compact", "Компактный"), ("detail", "С подписями"), ("attention", "Только важное")])
            Section("Счётчики") {
                Switches(
                    store: store,
                    choices: [
                        ("barIssues", "Задачи"), ("barPrs", "Pull requests"), ("barAgents", "Агенты"),
                        ("barAttention", "К разбору"),
                    ])
            }.disabled(config.str("barStyle") == "attention")
            Section("Что считать") {
                picker(
                    "barIssueMode", "Задачи",
                    [("remaining", "Осталось"), ("active", "В работе"), ("review", "На ревью")])
                picker(
                    "barPrMode", "PR",
                    [
                        ("open", "Открытые"), ("attention", "Требуют внимания"), ("failed", "Сборка упала"),
                        ("running", "Идёт сборка"),
                    ])
                picker(
                    "barAgentMode", "Агенты",
                    [("active", "Активные"), ("attention", "Требуют внимания"), ("all", "Основные сессии")])
            }
        case .appearance:
            picker("density", "Плотность строк", [("comfort", "Обычная"), ("compact", "Компактная")])
            Switches(
                store: store,
                choices: [
                    ("prioritize", "Сначала важное"), ("rememberTab", "Запоминать вкладку"),
                    ("animateTabs", "Анимация вкладок"),
                ])
        case .tasks:
            picker(
                "groupMode", "Подзадачи",
                [("thread", "Под родителем"), ("merge", "В одной строке"), ("separate", "Отдельно")])
            Section("Видимость") { Filters(store: store, tab: 0) }
        case .pulls:
            Filters(store: store, tab: 1)
            picker("approvalMode", "Одобрения", [("all", "Все ревьюеры"), ("fixed", "Заданный порог")])
            if config.str("approvalMode") == "fixed" { number("approvalTarget", "Нужно одобрений", 1...50) }
            Button("Уведомления…") { route.page = .alerts }
            Button("Подключения…") { route.page = .connections }
        case .agents:
            Switches(store: store, choices: [("showAgents", "Отслеживать агентов")])
            Section("Лимиты") {
                Switches(
                    store: store, choices: [("codex", "Codex"), ("antigravity", "Antigravity")],
                    list: "limitProviders")
            }
            Section("Сессии") { Filters(store: store, tab: 2) }
            Section("Источники") {
                Switches(store: store, choices: providers, list: "hiddenProviders", hidden: true)
            }
            Section("Сведения") {
                Switches(
                    store: store,
                    choices: [
                        ("showNames", "Названия"), ("showBranch", "Ветка"), ("showProject", "Проект"),
                        ("showModel", "Модель и режим"), ("showActivity", "Ход работы"),
                        ("showAgentState", "Статус"),
                    ])
            }
        case .alerts:
            number("noticeSeconds", "Показ в строке меню", 5...120, " с")
            Section("Доставка событий") { delivery }
        case .connections: EmptyView()
        case .updates: updateSection
        }
    }

    var delivery: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
            GridRow {
                Text("Событие")
                ForEach(["Меню", "Система", "История"], id: \.self) { Text($0) }
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(events, id: \.0) { event in
                GridRow {
                    Text(event.1)
                    ForEach(["bar", "desktop", "history"], id: \.self) { channel in
                        Toggle(
                            event.1 + " " + channel,
                            isOn: Binding(
                                get: {
                                    config.obj("delivery").obj(event.0).flag(channel)
                                },
                                set: { enabled in
                                    store.patch([
                                        "channel": ["event": event.0, "key": channel, "enabled": enabled]
                                    ])
                                })
                        ).labelsHidden().toggleStyle(.checkbox)
                    }
                }
            }
        }.padding(.vertical, 6)
    }
    var updateSection: some View {
        Section("Обновления Sprint") {
            LabeledContent(
                "Версия",
                value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
            Toggle("Проверять автоматически каждые 6 часов", isOn: $updates.automatic)
            Text(updates.status).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Button("Проверить обновления") { updates.check() }
                if let version = updates.available {
                    Button("Установить \(version)…") { confirm = version }.buttonStyle(.borderedProminent)
                }
                if updates.busy { ProgressView().controlSize(.small) }
            }.disabled(updates.busy)
        }
        .confirmationDialog(
            "Установить Sprint \(confirm ?? "") и перезапустить приложение?",
            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
            titleVisibility: .visible, presenting: confirm
        ) { version in
            Button("Установить и перезапустить") {
                if updates.available == version { updates.install() }
            }
        }
    }
}
