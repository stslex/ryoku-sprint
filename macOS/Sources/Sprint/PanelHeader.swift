import RyokuDesign
import SwiftUI

struct PanelHeader: View {
    @ObservedObject var store: Store
    @Environment(\.ryokuMotion) private var motion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var hoveringGear = false
    private var model: Dashboard { store.dashboard }
    private var data: Object { model.data }
    private var inbox: Bool { store.layer == .history }
    private var hasEvents: Bool { !store.unreadEvents.isEmpty || !model.ready.isEmpty }
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                if inbox {
                    icon("chevron.backward", L("Назад", "Back")) { store.layer = nil }
                } else {
                    emblem
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(inbox ? L("События", "Events") : "Sprint")
                        .font(RyokuType.title).lineLimit(1)
                    if !inbox { subtitle }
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
        .background {
            if !opaque {
                RadialGradient(
                    colors: [.cyan.opacity(0.16), .blue.opacity(0.07), .clear],
                    center: .topLeading, startRadius: 0, endRadius: 255)
                RadialGradient(
                    colors: [.indigo.opacity(0.19), .clear],
                    center: .topTrailing, startRadius: 0, endRadius: 230)
            }
        }
    }

    private var emblem: some View {
        let total = data.int("sprintTotal")
        let done = data.int("sprintDone")
        let complete = total > 0 && done >= total
        let color: Color = complete ? RyokuInk.positive : RyokuInk.accent
        return ProgressRing(
            value: total > 0 ? Double(done) / Double(total) : 0, tint: color, start: complete ? .mint : .cyan,
            segments: total
        ) {
            Image(systemName: complete ? "checkmark" : "chevron.forward.2")
                .font(.system(size: 17, weight: .heavy, design: .rounded))
                .foregroundStyle(color.gradient)
                .contentTransition(motion.enabled ? .symbolEffect(.replace) : .identity)
                .symbolEffect(.bounce, value: done)
                .symbolEffectsRemoved(!motion.enabled)
        }
        .frame(width: 40, height: 40)
        .background(color.opacity(0.075), in: Circle())
        .accessibilityHidden(true)
    }

    @ViewBuilder private var subtitle: some View {
        let total = data.int("sprintTotal")
        let names = data.obj("jira").strings("names").joined(separator: ", ")
        if total > 0 {
            let progress = HStack(spacing: 3) {
                Text(L("Готово", "Done"))
                CountText(data.int("sprintDone"))
                Text(L("из", "of"))
                CountText(total)
            }.fixedSize().fontWeight(.semibold).foregroundStyle(RyokuInk.accent)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(RyokuInk.accent.opacity(0.10), in: Capsule())
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    if !names.isEmpty { Text(names).lineLimit(1).fixedSize() }
                    progress
                }
                progress
            }.font(RyokuType.detail).foregroundStyle(RyokuInk.secondary)
                .help(
                    [
                        names,
                        L(
                            "Весь спринт до фильтров. В списке задач — \(model.tasks.count)",
                            "Entire sprint before filters. Issues shown: \(model.tasks.count)"),
                    ].compactJoined)
        } else if !names.isEmpty {
            Text(names).lineLimit(1).font(RyokuType.detail).foregroundStyle(RyokuInk.secondary)
        }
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
