import RyokuDesign
import SwiftUI

struct PanelHeader: View {
    @ObservedObject var store: Store
    @Environment(\.ryokuMotion) private var motion
    @State private var hoveringGear = false
    private var model: Dashboard { store.dashboard }
    private var inbox: Bool { store.layer == .history }
    private var hasEvents: Bool { !store.unreadEvents.isEmpty || !model.ready.isEmpty }
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                if inbox {
                    icon("chevron.backward", L("Назад", "Back")) { store.layer = nil }
                } else {
                    SprintMark(size: 42, progress: model.progress).help(model.progressHelp)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(inbox ? L("События", "Events") : "Sprint")
                        .font(RyokuType.title).lineLimit(1)
                    if !inbox && !model.sprintName.isEmpty {
                        Text(model.sprintName).lineLimit(1).font(RyokuType.detail)
                            .foregroundStyle(RyokuInk.secondary).help(model.sprintName)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                GlassBar {
                    if store.layer == .filters {
                        icon(
                            "arrow.counterclockwise",
                            L("Сбросить фильтры и порядок секций", "Reset filters and section order")
                        ) {
                            store.resetPanelFilters()
                        }
                        Button {
                            store.layer = nil
                        } label: {
                            Text(L("Готово", "Done")).font(RyokuType.section).fixedSize()
                                .padding(.horizontal, 10).frame(height: RyokuMetrics.control)
                        }.buttonStyle(ControlPressStyle(active: true))
                    } else if !inbox {
                        icon("slider.horizontal.3", L("Изменить меню", "Edit menu")) {
                            store.layer = .filters
                        }
                    }
                    if store.layer != .filters {
                        icon(
                            hasEvents ? "bell.badge" : "bell",
                            L("События и готовые сессии", "Events and sessions to review"), inbox
                        ) {
                            store.layer = inbox ? nil : .history
                        }
                        .anchorPreference(key: RyokuTabAnchors.self, value: .center) { [.symbol(3): $0] }
                        .symbolEffect(.wiggle, options: .nonRepeating, value: store.history.first?.id)
                        .symbolEffectsRemoved(!motion.enabled)
                        icon("gearshape", L("Настройки", "Settings")) { store.settings("overview") }
                            .onHover { hoveringGear = $0 }
                    }
                }.frame(width: inbox ? 72 : 106, alignment: .trailing)
            }.frame(height: 42)
            if inbox {
                HStack {
                    if !model.ready.isEmpty {
                        Button(
                            L("В архив · \(model.ready.count)", "Archive · \(model.ready.count)"),
                            systemImage: "archivebox"
                        ) {
                            store.command("archive ready")
                        }
                    }
                    Spacer(minLength: 0)
                    Button(L("Очистить историю", "Clear history")) { store.clearHistory() }.disabled(
                        store.history.isEmpty)
                }.buttonStyle(RyokuActionStyle()).controlSize(.small).frame(height: 38)
            } else {
                GlassTabs(model.tabs, selection: Binding(get: { store.tab }, set: store.choose))
                    .accessibilityLabel(L("Раздел", "Section"))
            }
        }
        .padding(.horizontal, RyokuMetrics.inset).padding(.top, 14).padding(.bottom, 12)
        .background { IceGlow() }
    }

    private func icon(
        _ symbol: String, _ title: String, _ active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let gear = symbol == "gearshape"
        return Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .symbolRenderingMode(.palette)
                .foregroundStyle(
                    symbol == "bell.badge" ? RyokuInk.critical : active ? RyokuInk.accent : Color.primary,
                    active ? RyokuInk.accent : Color.primary
                )
                .rotationEffect(.degrees(gear && hoveringGear && motion.enabled ? 30 : 0))
                .animation(motion.emphasis, value: hoveringGear)
                .frame(width: RyokuMetrics.control, height: RyokuMetrics.control)
        }
        .buttonStyle(ControlPressStyle(active: active))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
