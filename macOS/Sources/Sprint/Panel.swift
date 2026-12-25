import RyokuDesign
import SwiftUI

struct Panel: View {
    @ObservedObject var store: Store
    @ObservedObject var updates: Updates
    var body: some View {
        PanelContent(store: store, updates: updates)
            .ryokuTheme()
            .ryokuMotion(store.options.flag("animateTabs", true))
            .environment(\.locale, AppLanguage.current.locale)
    }
}

private struct PanelContent: View {
    @ObservedObject var store: Store
    @ObservedObject var updates: Updates
    @Environment(\.ryokuMotion) private var motion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var model: Dashboard { store.dashboard }
    var data: Object { model.data }
    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(store: store).measureMenuPart(.header)
            RyokuDivider()
            ZStack {
                // Keep each page's scroll view and expansion state alive. A tab change never
                // leaves a frame where both the old and new contents are transparent.
                ForEach(model.tabOrder, id: \.self) { page in
                    let visible = store.layer == nil && store.tab == page
                    PanelPage(store: store, page: page, active: visible)
                        .ryokuTabPage(active: visible)
                }
                if store.layer == .filters {
                    PanelEditor(store: store)
                } else if store.layer == .history {
                    PanelPage(store: store, page: 3, active: true)
                }
            }
            if store.layer != .filters || !store.feedback.isEmpty {
                RyokuDivider()
                footer.padding(.horizontal, 10).padding(.vertical, 6).measureMenuPart(.footer)
            }
        }
        .background {
            if opaque { Color(nsColor: .windowBackgroundColor) }
        }
        .onExitCommand { store.escape() }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let order = model.tabOrder
            guard let index = order.firstIndex(of: store.tab) else { return .ignored }
            let step = press.key == .leftArrow ? order.count - 1 : 1
            store.choose(order[(index + step) % order.count])
            return .handled
        }
    }
    var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !store.feedback.isEmpty {
                HStack {
                    Text(appText(store.feedback)).lineLimit(3)
                    if store.undoCount > 0 { Button(L("Отменить", "Undo")) { store.command("undo archive") } }
                }.font(.callout)
            }
            if let version = updates.available {
                Button(L("Обновить до \(version)…", "Update to \(version)…")) { store.settings(.updates) }
                    .buttonStyle(.link)
            }
            HStack(spacing: 2) {
                let refreshing = data.flag("refreshing")
                Button {
                    store.refresh()
                } label: {
                    HStack(spacing: 6) {
                        if refreshing { ActivityRing(size: 14) } else { Image(systemName: "arrow.clockwise") }
                        Text(refreshing ? L("Обновление…", "Refreshing…") : L("Обновить", "Refresh"))
                    }.padding(.horizontal, 9).frame(minHeight: RyokuMetrics.control)
                }.disabled(refreshing)
                if let url = data.obj(store.tab == 0 ? "jira" : "bitbucket").link, store.tab != 2 {
                    Button {
                        store.open(url)
                    } label: {
                        HStack(spacing: 4) {
                            Text(store.tab == 0 ? "Jira" : "Bitbucket")
                            Image(systemName: "arrow.up.right").font(.caption.bold())
                        }.padding(.horizontal, 9).frame(minHeight: RyokuMetrics.control)
                    }
                }
                Spacer(minLength: 0)
                Button {
                    NSApp.terminate(nil)
                } label: {
                    ViewThatFits(in: .horizontal) {
                        Text(L("Завершить Sprint", "Quit Sprint")).fixedSize().padding(.horizontal, 9)
                        Image(systemName: "power").frame(width: RyokuMetrics.control)
                    }.foregroundStyle(RyokuInk.secondary).frame(minHeight: RyokuMetrics.control)
                }.accessibilityLabel(L("Завершить Sprint", "Quit Sprint"))
            }.buttonStyle(ControlPressStyle()).font(RyokuType.detail.weight(.medium)).lineLimit(1)
        }
        .animation(motion.settle, value: store.feedback)
    }
}

private struct PanelPage: View {
    @ObservedObject var store: Store
    let page: Int
    let active: Bool
    @FocusState private var keys: Bool
    private var model: Dashboard { store.dashboard }
    private var data: Object { model.data }
    private var groups: [RowGroup] {
        if page == 3 {
            return model.ready.isEmpty
                ? []
                : [
                    RowGroup(
                        id: "inbox", title: L("Готовы к разбору", "Ready for review"), items: model.ready)
                ]
        }
        return model.groups(page)
    }
    var body: some View {
        let sections = groups
        let visible = sections.flatMap { group in
            (store.views[page].folds[group.id] ?? group.collapsed) ? [] : group.items
        }
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    messages
                    ForEach(sections) { group in
                        let folded = store.views[page].folds[group.id] ?? group.collapsed
                        VStack(alignment: .leading, spacing: 0) {
                            RyokuRowButton(inset: 10) {
                                store.views[page].folds[group.id] = !folded
                            } label: {
                                HStack(spacing: 6) {
                                    DisclosureMark(expanded: !folded)
                                    Text(group.title)
                                    if !group.items.isEmpty {
                                        CountText(group.items.count).font(RyokuType.badge)
                                            .frame(minWidth: 18, minHeight: 17)
                                            .background(.primary.opacity(0.055), in: Capsule())
                                    }
                                    Spacer()
                                }.font(RyokuType.section)
                                    .foregroundStyle(group.id == "important" ? Color.primary : .secondary)
                            }
                            .accessibilityValue(
                                folded ? L("Свёрнуто", "Collapsed") : L("Развёрнуто", "Expanded"))
                            DisclosureContent(expanded: !folded) {
                                if group.id == "limits" { Quotas(model: model) }
                                ForEach(group.items, id: \.key) { row in
                                    SprintRow(store: store, row: row, page: page).id(row.key)
                                }
                            }
                        }.ryokuRevealOnExpansion(!folded)
                    }
                    if page == 3 && !store.history.isEmpty {
                        Text(L("История событий", "Event history")).font(.headline).padding(8)
                        ForEach(store.history) { event in
                            RyokuRowButton(inset: 9) {
                                if !store.follow(event) {
                                    store.flash(
                                        L("Объект больше недоступен", "This item is no longer available"))
                                }
                            } label: {
                                HStack {
                                    eventGlyph(event.data)
                                        .accessibilityHidden(true)
                                    Text(appText(event.data.str("text"))).lineLimit(3).multilineTextAlignment(
                                        .leading)
                                    Spacer()
                                    Text(event.at, style: .time).foregroundStyle(RyokuInk.secondary)
                                }.padding(.vertical, 9)
                            }
                        }
                    }
                    if sections.isEmpty && (page != 3 || store.history.isEmpty) { empty }
                }.padding(.horizontal, 8).padding(.vertical, 4)
                    .measureMenuPart(.page(page))
            }
            .ryokuDisclosureScroll(active: active, reader: reader)
            .focusable(active).focused($keys).focusEffectDisabled()
            .onChange(of: active, initial: true) { keys = active }
            .onKeyPress(keys: [.upArrow, .downArrow, .space, .return]) { press in
                guard active, !visible.isEmpty else { return .ignored }
                let position = visible.firstIndex { $0.key == store.view.focus }
                switch press.key {
                case .upArrow, .downArrow:
                    let i =
                        press.key == .downArrow
                        ? min(visible.count - 1, (position ?? -1) + 1)
                        : max(0, (position ?? 1) - 1)
                    store.view.focus = visible[i].key
                    reader.scrollTo(visible[i].key)
                default:
                    let row = visible[position ?? 0]
                    guard RowPresentation.canExpand(row, tab: page == 3 ? 2 : page, model: model)
                    else { return .ignored }
                    store.toggle(row.key)
                }
                return .handled
            }
        }
    }

    private func eventGlyph(_ event: Object) -> some View {
        let failed = event.str("kind") == "notifyBuildFailure"
        let agent = event.int("tab") == 2
        return StatusGlyph(
            failed ? "xmark.circle.fill" : agent ? "cpu" : "arrow.triangle.branch",
            tint: failed ? RyokuInk.critical : agent ? RyokuInk.accent : RyokuInk.teal, size: 25)
    }

    @ViewBuilder var messages: some View {
        if let message = store.problem.nonempty ?? data.str("error").nonempty {
            Label(appText(message), systemImage: "exclamationmark.triangle").padding(8)
        }
        if page != 3 {
            if page == 2 {
                let offline = data.obj("feed").strings("offline")
                if !offline.isEmpty {
                    Text(L("Недоступны · ", "Offline · ") + offline.joined(separator: ", ")).foregroundStyle(
                        .secondary
                    )
                    .padding(
                        8)
                }
            } else {
                ForEach(page == 0 ? ["jira"] : ["bitbucket", "jenkins"], id: \.self) { service in
                    let state = data.obj(service)
                    if let error = state.str("error").nonempty {
                        Label(
                            [serviceNames[service] ?? "", appText(error), shortTime(state.int("synced"))]
                                .compactJoined,
                            systemImage: "icloud.slash"
                        )
                        .foregroundStyle(RyokuInk.secondary).padding(8)
                    }
                }
            }
        }
    }
    var empty: some View {
        let setup = page < 2 && !data.flag("configured")
        let locked = setup && data.str("error") == "Разблокируйте связку ключей"
        let busy = page < 2 && ((data.isEmpty && store.problem.isEmpty) || data.flag("refreshing"))
        let hidden = filterActive && !busy
        let title =
            page == 3
            ? L("Нет событий и готовых сессий", "No events or sessions to review")
            : busy
                ? L("Получаем данные…", "Loading…")
                : setup
                    ? L("Подключите сервисы", "Connect your services")
                    : hidden
                        ? L("Нет совпадений", "No matches")
                        : [
                            L("Нет задач", "No issues"), L("Нет открытых PR", "No open pull requests"),
                            L("Нет сессий", "No sessions"),
                        ][min(page, 2)]
        return VStack(spacing: 12) {
            if busy {
                if active { ActivityRing(size: 36).frame(width: 46, height: 46) }
            } else {
                StatusGlyph(
                    page == 3 ? "bell" : locked ? "lock" : setup ? "link" : "tray",
                    tint: .accentColor, size: 46
                ).accessibilityHidden(true)
            }
            Text(locked ? L("Нет доступа к подключениям", "Connections unavailable") : title).font(.headline)
            if locked {
                Text(L("В разделе «Подключения» нажмите «Обновить».", "Click Refresh in Connections."))
                    .multilineTextAlignment(.center).foregroundStyle(RyokuInk.secondary)
                Button(L("Открыть подключения", "Open Connections")) { store.settings(.connections) }
                    .buttonStyle(RyokuActionStyle(.prominent))
            } else if setup && !busy {
                Text(
                    L(
                        "Добавьте Jira, Bitbucket или Jenkins.\nАгентов можно смотреть без подключений.",
                        "Connect Jira, Bitbucket, or Jenkins.\nYou can view agents without connecting any services."
                    )
                )
                .multilineTextAlignment(.center).foregroundStyle(RyokuInk.secondary)
                Button(L("Настроить подключения", "Set up connections")) { store.settings(.connections) }
                    .buttonStyle(RyokuActionStyle(.prominent))
            } else if hidden && page != 3 {
                Button(L("Показать фильтры", "Show filters")) {
                    store.layer = .filters
                }.buttonStyle(RyokuActionStyle())
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 40)
    }
    var filterActive: Bool {
        switch page {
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
}
