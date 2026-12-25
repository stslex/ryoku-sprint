import RyokuDesign
import SwiftUI

enum SectionID: String, CaseIterable, Identifiable {
    case overview, bar, appearance, tasks, pulls, agents, alerts, connections, updates
    var id: String { rawValue }
    var info: (String, String) {
        switch self {
        case .overview: (L("Обзор", "Overview"), "rectangle.grid.2x2")
        case .bar: (L("Строка меню", "Menu bar"), "menubar.rectangle")
        case .appearance: (L("Внешний вид", "Appearance"), "paintpalette")
        case .tasks: (L("Задачи", "Issues"), "checklist")
        case .pulls: ("Pull requests", "arrow.triangle.branch")
        case .agents: (L("Агенты", "Agents"), "cpu")
        case .alerts: (L("Уведомления", "Notifications"), "bell")
        case .connections: (L("Подключения", "Connections"), "link")
        case .updates: (L("Обновления", "Updates"), "arrow.down.circle")
        }
    }
    var tint: Color {
        switch self {
        case .overview, .tasks: .blue
        case .bar: .indigo
        case .appearance: .pink
        case .pulls: .teal
        case .agents: .purple
        case .alerts: .red
        case .connections: .orange
        case .updates: .green
        }
    }
    var defaults: Object {
        switch self {
        case .overview: ["refreshMinutes": 3]
        case .bar:
            [
                "barOrder": MenuOrder.bar.defaults, "barStyle": "compact", "barIssues": true,
                "barPrs": true,
                "barAgents": true,
                "barAttention": true, "barIssueMode": "remaining", "barPrMode": "open",
                "barAgentMode": "active",
            ]
        case .appearance:
            [
                "density": "comfort", "prioritize": true, "rememberTab": true, "animateTabs": true,
                "tabOrder": MenuOrder.tabs.defaults,
            ]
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
                "showActivity": true, "showModel": true, "hiddenProviders": [],
                "hiddenStates": ["archived"],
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
private var events: [(String, String)] {
    [
        ("notifyBuildSuccess", L("Сборка прошла", "Build passed")),
        ("notifyBuildFailure", L("Сборка упала", "Build failed")),
        ("notifyReview", L("Изменение ревью", "Review updated")),
        ("notifyApprovalReached", L("Достаточно одобрений", "Approval target met")),
        ("notifyAgentWaiting", L("Нужен ответ", "Agent needs a reply")),
        ("notifyAgentDone", L("Агент завершил работу", "Agent finished")),
    ]
}
private var providers: [(String, String)] {
    [
        ("codex", "Codex"), ("codex-cli", "Codex CLI"), ("antigravity", "Antigravity"),
        ("hermes", "Hermes"),
        ("zai", "Z.ai"), ("opencode", "OpenCode"), ("claude", "Claude Code"), ("gemini", "Gemini CLI"),
        ("copilot", "Copilot CLI"), ("other", L("Другие", "Other")),
    ]
}
private var taskFilters: [(String, String)] {
    taskGroups.compactMap { id, title in
        MenuOrder.issues.visibilityKey(id).map { ($0, title) }
    }
}

struct Switches: View {
    @ObservedObject var store: Store
    let choices: [(String, String)]
    var list: String? = nil
    var hidden = false
    var inPanel = false
    var body: some View {
        ForEach(choices, id: \.0) { key, title in
            let enabled = {
                list.map { store.options.strings($0).contains(key) != hidden } ?? store.options.flag(key)
            }
            Toggle(
                isOn: Binding(
                    get: enabled,
                    set: { value in
                        if let list {
                            store.patch(["member": ["list": list, "key": key, "include": value != hidden]])
                        } else {
                            store.patch([key: value])
                        }
                    })
            ) {
                HStack {
                    if !inPanel, let symbol = settingIcons[key] {
                        PreferenceLabel(
                            title: title, symbol: symbol, color: RyokuInk.accent, active: enabled())
                    } else {
                        Text(title)
                    }
                    Spacer(minLength: 4)
                }.frame(maxWidth: .infinity)
            }
            .ryokuFullRow()
        }
    }
}
extension Dashboard {
    fileprivate var priorityLabel: String {
        if order(.issues).first != "important" || order(.pulls).first != "important" {
            return L("Группа «Требуют внимания»", "Group items that need attention")
        }
        return L("Сначала важное", "Show important items first")
    }
}

final class SettingsRoute: ObservableObject {
    @Published var page: SectionID = .overview
}

private let settingIcons = [
    "showActive": "circle.lefthalf.filled", "showBlocked": "pause.circle",
    "showReview": "text.bubble",
    "showTodo": "circle", "showDone": "checkmark.circle", "showDrafts": "doc.badge.ellipsis",
    "showNested": "arrow.turn.down.right", "showUnlinked": "link.badge.plus",
    "showOrchestrated": "point.3.connected.trianglepath.dotted",
    "prioritize": "exclamationmark.circle", "rememberTab": "bookmark", "animateTabs": "sparkles",
    "showAgents": "cpu", "showNames": "textformat", "showBranch": "arrow.triangle.branch",
    "showProject": "folder", "showModel": "cube", "showActivity": "waveform.path.ecg",
    "showAgentState": "circle.dotted",
    "barIssues": "checklist", "barPrs": "arrow.triangle.branch", "barAgents": "cpu",
    "barAttention": "exclamationmark.circle",
]

struct PreferencesView: View {
    @ObservedObject var store: Store
    @ObservedObject var route: SettingsRoute
    @ObservedObject var updates: Updates

    var body: some View {
        NavigationSplitView {
            PreferencesSidebar(page: $route.page).ryokuTheme()
        } detail: {
            PreferencesPages(store: store, route: route, updates: updates)
                .ryokuTheme()
                .navigationTitle("Sprint")
        }
        .ryokuTheme()
        .environment(\.locale, store.language.locale)
        .ryokuMotion(store.options.flag("animateTabs", true))
        .frame(minWidth: 730, minHeight: 510)
    }
}

/// Keep visited pages mounted so scroll positions, disclosures and pending edits survive navigation.
private struct PreferencesPages: View {
    @ObservedObject var store: Store
    @ObservedObject var route: SettingsRoute
    @ObservedObject var updates: Updates
    @Environment(\.ryokuMotion) private var motion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var visited = Set<SectionID>()
    @State private var current: SectionID?

    var body: some View {
        let selection = current ?? route.page
        let sections = SectionID.allCases
        let active = sections.firstIndex(of: selection) ?? 0
        ZStack {
            ForEach(sections) { page in
                let visible = page == selection
                if visible || visited.contains(page) || page == route.page {
                    let before = (sections.firstIndex(of: page) ?? 0) < active
                    PreferencesDetail(
                        store: store, route: route, updates: updates, page: page,
                        position: visible ? 0 : before ? -1 : 1
                    )
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
                }
            }
        }
        .clipped()
        .background {
            Color(nsColor: .windowBackgroundColor)
            if !opaque {
                ZStack {
                    LinearGradient(
                        colors: [selection.tint.opacity(0.14), .clear], startPoint: .topLeading,
                        endPoint: UnitPoint(x: 0.62, y: 0.58))
                    RadialGradient(
                        colors: [selection.tint.opacity(0.08), .clear], center: .bottomTrailing,
                        startRadius: 0, endRadius: 340)
                }
                .animation(motion.emphasis, value: selection)
            }
        }
        .task(id: route.page) {
            let next = route.page
            // Mount a new page at its starting edge before animating. A second selection
            // cancels this task and retargets the existing spring from its current value.
            let firstVisit = visited.insert(next).inserted
            if firstVisit && current != nil && motion.enabled { await Task.yield() }
            guard !Task.isCancelled, next == route.page else { return }
            current = next
        }
    }
}

/// Use one interpolated pose. A layout offset on a scroll view can otherwise
/// jump to its destination a frame before the fade starts.
private struct PreferencesPageMotion: ViewModifier, Animatable {
    var position: CGFloat
    var visibility: CGFloat

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(position, visibility) }
        set {
            position = newValue.first
            visibility = newValue.second
        }
    }

    func body(content: Content) -> some View {
        // A hidden page can cross position zero when the user jumps over it.
        // Its visibility stays zero for the entire trip.
        content
            .scaleEffect(0.972 + 0.028 * visibility)
            .offset(y: position * 56)
            .opacity(max(0, min(1, (visibility - 0.18) / 0.82)))
    }
}

private struct PreferencesDetail: View {
    @ObservedObject var store: Store
    let route: SettingsRoute
    @ObservedObject var updates: Updates
    let page: SectionID
    let position: CGFloat
    @Environment(\.ryokuMotion) private var motion
    private struct ResetSnapshot {
        let options: Object
        let language: AppLanguage
        let indicator: IndicatorMode
        let islandSelection: IslandSelection
    }
    @State private var undo: ResetSnapshot?
    @State private var confirm: String?
    var config: Object { store.options }

    var body: some View {
        let visible = position == 0
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: page == .overview ? 12 : 14) {
                    content
                }
                .toggleStyle(.switch).controlSize(.small).font(.system(size: 13))
                .frame(maxWidth: 660, alignment: .leading)
                .padding(.horizontal, 22).padding(.vertical, 16)
                .frame(maxWidth: .infinity)
                .ryokuMotion(visible && motion.enabled)
            }
            .ryokuDisclosureScroll(active: visible)
            .transaction(value: position) { $0.animation = nil }
            .modifier(PreferencesPageMotion(position: position, visibility: visible ? 1 : 0))
            .animation(
                motion.enabled ? .timingCurve(0.28, 0.42, 0.21, 1, duration: 0.40) : nil, value: position
            )
            .clipped()
            if let message = store.problem.nonempty ?? store.feedback.nonempty {
                Label(
                    message, systemImage: store.problem.isEmpty ? "info.circle" : "exclamationmark.triangle"
                )
                .font(RyokuType.detail).padding(10).transition(motion.reveal).opacity(visible ? 1 : 0)
            }
            if !page.defaults.isEmpty { resetBar.opacity(visible ? 1 : 0) }
        }
    }

    private var resetBar: some View {
        HStack {
            PreferencesAction(
                title: L("Сбросить раздел", "Reset section"), symbol: "arrow.counterclockwise"
            ) {
                let fields = page.defaults
                var previous = config.filter { fields[$0.key] != nil }
                if page == .bar { previous["barOrder"] = store.dashboard.barOrder }
                if page == .appearance { previous["tabOrder"] = store.dashboard.order(.tabs) }
                undo = ResetSnapshot(
                    options: previous, language: store.language, indicator: store.indicatorMode,
                    islandSelection: store.islandSelection)
                if page == .overview {
                    store.language = .system
                    store.indicatorMode = .menu
                    store.islandSelection = IslandSelection()
                }
                store.patch(fields)
            }
            Spacer()
            if let undo {
                PreferencesAction(title: L("Отменить сброс", "Undo reset"), symbol: "arrow.uturn.backward") {
                    if page == .overview {
                        store.language = undo.language
                        store.islandSelection = undo.islandSelection
                        store.indicatorMode = undo.indicator
                    }
                    store.patch(undo.options)
                    self.undo = nil
                }
            } else {
                Label(
                    L("Сохраняется автоматически", "Changes saved automatically"),
                    systemImage: "checkmark.circle"
                )
                .font(RyokuType.detail).foregroundStyle(RyokuInk.secondary)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 8)
        .overlay(alignment: .top) { RyokuDivider() }
        .disabled(config.isEmpty)
        .animation(motion.quick, value: undo != nil)
    }

    private func choice(_ key: String, _ items: [(String, String)]) -> Binding<String> {
        Binding(
            get: { config.str(key).nonempty ?? items.first?.0 ?? "" },
            set: { store.patch([key: $0]) })
    }

    private func segmentPicker(_ key: String, _ title: String, _ choices: [(String, String)]) -> some View {
        GlassSegments(title, choices: choices, selection: choice(key, choices))
    }

    private func segments(_ key: String, _ title: String, _ choices: [(String, String)]) -> some View {
        HStack {
            Text(title)
            Spacer()
            segmentPicker(key, title, choices).frame(maxWidth: 262)
        }
    }

    private func number(
        _ key: String, _ title: String, _ range: ClosedRange<Int>, _ suffix: String = ""
    )
        -> some View
    {
        let value = config.int(key, range.lowerBound)
        return HStack {
            PreferenceLabel(
                title: title, symbol: key == "approvalTarget" ? "person.2" : "clock", color: RyokuInk.accent
            )
            Spacer()
            HStack(spacing: 0) {
                CountText(value)
                Text(suffix)
            }
            .font(RyokuType.section).foregroundStyle(RyokuInk.accent)
            Stepper(title, value: Binding(get: { value }, set: { store.patch([key: $0]) }), in: range)
                .labelsHidden().controlSize(.regular).accessibilityValue("\(value)\(suffix)")
        }
    }

    private func shortcut(_ destination: SectionID, _ label: String) -> some View {
        RyokuRowButton(height: RyokuMetrics.formRow, inset: RyokuMetrics.inset) {
            route.page = destination
        } label: {
            HStack {
                PreferenceLabel(title: label, symbol: destination.info.1, color: destination.tint)
                Spacer()
                DisclosureMark(expanded: false).foregroundStyle(RyokuInk.secondary)
            }
        }.ryokuFullRow()
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .overview: overview
        case .bar: bar
        case .appearance:
            PreferencesHeader(section: page, subtitle: "")
            PreferencesGroup {
                AppearancePreview(store: store)
                segments(
                    "density", L("Плотность строк", "Row density"),
                    [("comfort", L("Обычная", "Standard")), ("compact", L("Компактная", "Compact"))])
            }
            PreferencesGroup(L("Порядок вкладок", "Tab order")) {
                MenuOrderList(store: store, kind: .tabs)
            }
            PreferencesGroup(L("Поведение панели", "Panel behavior")) {
                Switches(
                    store: store,
                    choices: [
                        ("prioritize", store.dashboard.priorityLabel),
                        ("rememberTab", L("Запоминать вкладку", "Remember last tab")),
                        ("animateTabs", L("Анимации интерфейса", "Interface animations")),
                    ])
            }
        case .tasks:
            PreferencesHeader(
                section: page,
                subtitle: L(
                    "Фильтры меняют список задач. Прогресс учитывает весь спринт.",
                    "Filters affect the list. Progress includes the entire sprint."))
            PreferencesGroup(L("Подзадачи", "Subtasks")) {
                segmentPicker(
                    "groupMode", L("Подзадачи", "Subtasks"),
                    [
                        ("thread", L("Под родителем", "Under parent")),
                        ("merge", L("В одной строке", "Merge into parent")),
                        ("separate", L("Отдельно", "Separate")),
                    ]
                )
                SettingsExample(section: .tasks, options: config)
            }
            PreferencesGroup(L("Показывать на панели", "Show in panel")) {
                Switches(store: store, choices: taskFilters)
            }
        case .pulls:
            PreferencesHeader(
                section: page,
                subtitle: L(
                    "Одобрения считаются отдельно от сборок и открытых задач ревью.",
                    "Approvals are counted separately from builds and open review tasks."))
            PreferencesGroup(L("Ревью", "Review")) {
                Switches(store: store, choices: MenuOrder.pulls.filters)
                VStack(spacing: 0) {
                    segments(
                        "approvalMode", L("Одобрения", "Approvals"),
                        [
                            ("all", L("Все ревьюеры", "All reviewers")),
                            ("fixed", L("Заданный порог", "Fixed target")),
                        ])
                    DisclosureContent(expanded: config.str("approvalMode") == "fixed") {
                        number("approvalTarget", L("Нужно одобрений", "Required approvals"), 1...50)
                            .frame(minHeight: 32).padding(.top, 8)
                    }
                }
                .ryokuRevealOnExpansion(config.str("approvalMode") == "fixed")
                SettingsExample(section: .pulls, options: config)
            }
            PreferencesGroup {
                shortcut(.alerts, L("Уведомления о сборках и ревью", "Build and review notifications"))
                shortcut(.connections, L("Настроить Bitbucket и Jenkins", "Set up Bitbucket and Jenkins"))
            }
        case .agents: agents
        case .alerts:
            PreferencesHeader(
                section: page,
                subtitle: L("Выберите, где показывать каждое событие.", "Choose where each event appears."))
            PreferencesGroup {
                number(
                    "noticeSeconds",
                    store.indicatorMode == .island
                        ? L("Показ на острове", "Island notification duration")
                        : L("Показ в строке меню", "Menu bar notification duration"), 5...120,
                    L(" с", " sec"))
                NotificationExample(options: config, indicator: store.indicatorMode, events: events)
            }
            PreferencesGroup(L("Доставка событий", "Delivery")) { delivery }
        case .connections: ConnectionList(model: store.connections)
        case .updates: updateSection
        }
    }

    @ViewBuilder private var overview: some View {
        SprintSummary(model: store.dashboard)
        VStack(spacing: 0) {
            IndicatorPicker(store: store)
            DisclosureContent(expanded: store.indicatorMode == .island) {
                IslandMetricPicker(store: store).padding(.top, 12)
            }
        }
        .ryokuRevealOnExpansion(store.indicatorMode == .island)
        PreferencesGroup {
            HStack {
                PreferenceLabel(title: L("Язык", "Language"), symbol: "globe", color: RyokuInk.accent)
                Spacer(minLength: 4)
                GlassSegments(
                    L("Язык", "Language"), choices: AppLanguage.allCases.map { ($0, $0.title) },
                    selection: $store.language
                )
                .frame(maxWidth: 330, alignment: .trailing)
            }
            number(
                "refreshMinutes", L("Период обновления", "Refresh interval"), 1...30, L(" мин", " min"))
            if store.indicatorMode == .island {
                shortcut(.agents, L("Настроить лимиты", "Configure limits"))
            } else {
                shortcut(.bar, L("Настроить строку меню", "Customize menu bar"))
            }
        }
        .animation(motion.settle, value: store.indicatorMode)
        VStack(spacing: 6) {
            HStack {
                Text(L("Сервисы", "Services")).font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                PreferencesAction(title: L("Настроить", "Configure"), symbol: "slider.horizontal.3") {
                    route.page = .connections
                }
                .accessibilityLabel(L("Настроить подключения", "Configure connections"))
            }.padding(.horizontal, 3)
            PreferencesGroup {
                ForEach(services, id: \.self) { service in
                    let state = store.dashboard.data.obj(service)
                    let error = appText(state.str("error")).nonempty
                    let time = shortTime(state.int("synced")).nonempty
                    HStack {
                        ServiceLabel(service: service)
                        Spacer()
                        Text(error ?? time ?? L("Нет данных", "No data"))
                            .font(RyokuType.detail).foregroundStyle(RyokuInk.secondary).monospacedDigit()
                            .multilineTextAlignment(.trailing)
                        if error != nil {
                            Image(systemName: "icloud.slash.fill").foregroundStyle(RyokuInk.caution)
                                .accessibilityLabel(L("Ошибка", "Error"))
                        } else if time != nil {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(RyokuInk.positive)
                                .accessibilityLabel(L("Синхронизировано", "Synced"))
                        } else {
                            Image(systemName: "minus.circle").foregroundStyle(RyokuInk.secondary)
                                .accessibilityHidden(
                                    true)
                        }
                    }
                }
                RyokuRowButton(height: RyokuMetrics.formRow, inset: RyokuMetrics.inset) {
                    route.page = .agents
                } label: {
                    HStack(spacing: 10) {
                        StatusGlyph("cpu", tint: RyokuInk.review, size: 28).accessibilityHidden(true)
                        Text(L("Агенты", "Agents")).font(RyokuType.rowTitle)
                        Spacer()
                        if !store.dashboard.showAgents {
                            Text(L("Отключены", "Off"))
                        } else if let count = Int(store.dashboard.data.str("live")) {
                            Text(L("Активных сессий", "Active sessions"))
                            CountText(count)
                        } else {
                            Text(L("Нет данных", "No data"))
                        }
                        DisclosureMark(expanded: false)
                    }
                }.ryokuFullRow().accessibilityHint(
                    L("Настроить агентов", "Configure agents"))
            }
        }
    }

    @ViewBuilder private var bar: some View {
        PreferencesHeader(section: page, subtitle: "")
        VStack(spacing: 10) {
            BarPreview(dashboard: store.dashboard).frame(height: 38)
            segmentPicker(
                "barStyle", L("Формат", "Style"),
                [
                    ("compact", L("Компактный", "Compact")), ("detail", L("С подписями", "With labels")),
                    ("attention", L("Только важное", "Attention only")),
                ]
            ).frame(maxWidth: 424)
            // All three captions contribute to layout, even at the narrowest window width.
            let style = config.str("barStyle").nonempty ?? "compact"
            ZStack {
                ForEach(
                    [
                        ("compact", L("Только значки и числа.", "Show icons and counts.")),
                        (
                            "detail",
                            L(
                                "Если места мало, Sprint скрывает подписи.",
                                "Sprint hides labels when space is limited.")
                        ),
                        (
                            "attention",
                            L(
                                "Один счётчик для всего, что требует внимания.",
                                "Show one count for everything that needs attention.")
                        ),
                    ], id: \.0
                ) { key, hint in
                    Text(hint).opacity(style == key ? 1 : 0).accessibilityHidden(style != key)
                }
            }
            .font(RyokuType.detail).foregroundStyle(RyokuInk.secondary).multilineTextAlignment(.center)
            .animation(motion.settle, value: style)
        }.frame(maxWidth: .infinity)
        PreferencesGroup(L("Счётчики", "Counters")) {
            MenuOrderList(store: store, kind: .bar)
        }
        .disabled(config.str("barStyle") == "attention")
        PreferencesGroup(L("Что считать", "What to count")) {
            modePicker(
                "barIssueMode", L("Задачи", "Issues"),
                [
                    ("remaining", L("Осталось", "Remaining")), ("active", L("В работе", "In progress")),
                    ("review", L("На ревью", "In review")),
                ])
            modePicker(
                "barPrMode", "PR",
                [
                    ("open", L("Открытые", "Open")),
                    ("attention", L("Требуют внимания", "Needs attention")),
                    ("failed", L("Сборка упала", "Build failed")),
                    ("running", L("Идёт сборка", "Building")),
                ])
            modePicker(
                "barAgentMode", L("Агенты", "Agents"),
                [
                    ("active", L("Активные", "Active")),
                    ("attention", L("Требуют внимания", "Needs attention")),
                    ("all", L("Основные сессии", "Top-level sessions")),
                ])
        }
    }

    private func modePicker(_ key: String, _ label: String, _ choices: [(String, String)])
        -> some View
    {
        HStack {
            Text(label)
            Spacer()
            let selected = choice(key, choices)
            let current = choices.first { $0.0 == selected.wrappedValue }?.1 ?? ""
            Menu {
                Picker(label, selection: selected) {
                    ForEach(choices, id: \.0) { item in Text(item.1).tag(item.0) }
                }.pickerStyle(.inline)
            } label: {
                HStack(spacing: 5) {
                    Text(current).lineLimit(1).minimumScaleFactor(0.9)
                        .contentTransition(.opacity).animation(motion.settle, value: current)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.medium))
                        .foregroundStyle(RyokuInk.accent)
                }.frame(width: 158)
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(RyokuActionStyle()).controlSize(.small)
            .accessibilityLabel(label).accessibilityValue(current)
        }
    }

    @ViewBuilder private var agents: some View {
        PreferencesHeader(
            section: page,
            subtitle: L(
                "Вложенные сессии не входят в счётчик основных сессий.",
                "The top-level session count excludes subagents."))
        PreferencesGroup {
            VStack(spacing: 0) {
                Switches(store: store, choices: [("showAgents", L("Отслеживать агентов", "Track agents"))])
                DisclosureContent(expanded: store.dashboard.showAgents) {
                    RyokuDivider().padding(.horizontal, RyokuMetrics.inset)
                    SettingsExample(section: .agents, options: config)
                        .padding(.horizontal, RyokuMetrics.inset).padding(.vertical, 4)
                }
            }.ryokuFullRow()
        }
        .ryokuRevealOnExpansion(store.dashboard.showAgents)
        PreferencesGroup(L("Остаток лимитов", "Remaining quota")) {
            Switches(
                store: store, choices: [("codex", "Codex"), ("antigravity", "Antigravity")],
                list: "limitProviders")
        }
        PreferencesGroup(L("Сессии", "Sessions")) {
            Switches(store: store, choices: MenuOrder.agents.filters)
        }
        PreferenceChoices(
            store: store, title: L("Статусы", "Statuses"), symbol: "circle.dotted",
            choices: agentStates, hiddenList: "hiddenStates")
        PreferenceChoices(
            store: store, title: L("Источники", "Sources"), symbol: "square.stack.3d.up",
            choices: providers, hiddenList: "hiddenProviders")
        PreferenceChoices(
            store: store, title: L("Сведения", "Details"), symbol: "list.bullet.rectangle",
            choices: [
                ("showNames", L("Названия", "Names")), ("showBranch", L("Ветка", "Branch")),
                ("showProject", L("Проект", "Project")),
                ("showModel", L("Модель и режим", "Model and mode")),
                ("showActivity", L("Ход работы", "Activity")), ("showAgentState", L("Статус", "Status")),
            ])
    }

    private var delivery: some View {
        let channels = [
            ("bar", store.indicatorMode == .island ? IndicatorMode.island.title : L("Меню", "Menu bar")),
            ("desktop", L("Система", "System")),
            ("history", L("История", "History")),
        ]
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
            GridRow {
                Text(L("Событие", "Event")).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(channels, id: \.0) { channel in
                    Text(channel.1).gridColumnAlignment(.center)
                }
            }.font(RyokuType.detail).foregroundStyle(RyokuInk.secondary)
            ForEach(events, id: \.0) { event in
                GridRow {
                    Text(event.1)
                    ForEach(channels, id: \.0) { channel in
                        Toggle(
                            event.1 + " · " + channel.1,
                            isOn: Binding(
                                get: { config.obj("delivery").obj(event.0).flag(channel.0) },
                                set: { enabled in
                                    store.patch([
                                        "channel": ["event": event.0, "key": channel.0, "enabled": enabled]
                                    ])
                                })
                        ).labelsHidden().toggleStyle(.checkbox).controlSize(.regular)
                    }
                }
            }
        }.padding(.vertical, 8)
    }

    @ViewBuilder private var updateSection: some View {
        let version =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        PreferencesHeader(section: page, subtitle: L("Sprint · Версия ", "Sprint · Version ") + version)
        PreferencesGroup {
            HStack(spacing: 10) {
                if updates.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: updates.available == nil ? "info.circle" : "arrow.down.circle.fill")
                        .font(.title2).foregroundStyle(RyokuInk.accent)
                }
                Text(updates.status).textSelection(.enabled)
            }
            HStack {
                Button(L("Проверить обновления", "Check for updates"), systemImage: "arrow.clockwise") {
                    updates.check()
                }
                .buttonStyle(RyokuActionStyle())
                if let version = updates.available {
                    Button(L("Установить \(version)…", "Install \(version)…")) { confirm = version }
                        .buttonStyle(RyokuActionStyle(.prominent))
                }
            }.disabled(updates.busy)
        }
        .confirmationDialog(
            L(
                "Установить Sprint \(confirm ?? "") и перезапустить приложение?",
                "Install Sprint \(confirm ?? "") and restart the app?"),
            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
            titleVisibility: .visible, presenting: confirm
        ) { version in
            Button(L("Установить и перезапустить", "Install and restart")) {
                if updates.available == version { updates.install() }
            }
        }
        PreferencesGroup {
            Toggle(isOn: $updates.automatic) {
                HStack {
                    Text(L("Проверять автоматически каждые 6 часов", "Check automatically every 6 hours"))
                    Spacer()
                }
            }.ryokuFullRow()
        }
    }
}

private struct PreferenceChoices: View {
    @ObservedObject var store: Store
    let title: String
    let symbol: String
    let choices: [(String, String)]
    var hiddenList: String?
    @State private var expanded = false

    var body: some View {
        let count = choices.filter { key, _ in
            if let hiddenList { return !store.options.strings(hiddenList).contains(key) }
            return store.options.flag(key)
        }.count
        PreferencesGroup {
            VStack(spacing: 0) {
                RyokuRowButton(height: 42, inset: RyokuMetrics.inset) {
                    expanded.toggle()
                } label: {
                    HStack {
                        PreferenceLabel(title: title, symbol: symbol, color: RyokuInk.review)
                        Spacer()
                        CountText(count)
                        Text(L("из \(choices.count)", "of \(choices.count)"))
                        DisclosureMark(expanded: expanded).foregroundStyle(RyokuInk.secondary)
                    }
                }
                .accessibilityValue(expanded ? L("Развёрнуто", "Expanded") : L("Свёрнуто", "Collapsed"))
                DisclosureContent(expanded: expanded) {
                    RyokuDivider().padding(.horizontal, RyokuMetrics.inset)
                    RyokuFormRows {
                        Switches(store: store, choices: choices, list: hiddenList, hidden: hiddenList != nil)
                    }
                }
            }.ryokuFullRow()
        }
        .ryokuRevealOnExpansion(expanded)
    }
}
