import RyokuDesign
import SwiftUI

struct SprintSummary: View {
    let model: Dashboard
    var body: some View {
        HStack(spacing: 14) {
            SprintMark(size: 52, progress: model.progress).help(model.progressHelp)
            VStack(alignment: .leading, spacing: 5) {
                Text(model.sprintName.nonempty ?? "Sprint").font(RyokuType.title).lineLimit(2)
                if model.progress == nil {
                    Text(
                        model.data.flag("configured")
                            ? L("Нет активного спринта", "No active sprint")
                            : L("Сервисы не подключены", "No connected services")
                    )
                    .foregroundStyle(RyokuInk.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct BarPreview: View {
    let dashboard: Dashboard
    var body: some View {
        GlassBar {
            MenuCounters(dashboard: dashboard)
                .frame(maxWidth: 372, minHeight: RyokuMetrics.control)
                .padding(.horizontal, 10)
        }
    }
}

struct MenuCounters: View {
    let dashboard: Dashboard
    var miniature = false
    @Environment(\.ryokuMotion) private var motion

    var body: some View {
        let style = dashboard.options.str("barStyle")
        let metrics = dashboard.metrics
        ViewThatFits(in: .horizontal) {
            if style == "detail" || style == "attention" { counters(metrics, labels: true) }
            counters(metrics, labels: false)
        }
        .font(.system(size: miniature ? 10 : 12, weight: .medium))
        .animation(motion.settle, value: metrics.map(\.id))
        .animation(motion.settle, value: style)
    }

    private func counters(_ metrics: [Metric], labels: Bool) -> some View {
        HStack(spacing: miniature ? 6 : 8) {
            ForEach(metrics) { metric in
                HStack(spacing: miniature ? 2 : 4) {
                    metric.barGlyph(size: miniature ? 10 : 13)
                    if labels { Text(metric.label) }
                    if let count = Int(metric.value) {
                        CountText(count)
                    } else if !metric.value.isEmpty {
                        Text(metric.value)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(metric.label)
                .accessibilityValue(metric.value)
            }
        }.fixedSize()
    }
}

/// Mirrors the current snapshot. Expanding or selecting here never changes the open panel.
struct AppearancePreview: View {
    @ObservedObject var store: Store
    @State private var tab = 0
    @State private var expanded: String?
    @Environment(\.ryokuMotion) private var motion
    private var model: Dashboard { store.dashboard }

    var body: some View {
        let metrics = RyokuMetrics(compact: store.options.str("density") == "compact")
        let order = model.tabOrder
        let current = order.contains(tab) ? tab : order.first ?? 0
        VStack(spacing: 8) {
            GlassTabs(
                model.tabs,
                selection: Binding(
                    get: { current },
                    set: { next in
                        expanded = nil
                        tab = next
                    })
            ).accessibilityLabel(L("Раздел предпросмотра", "Preview tab"))
            // Reserve the tallest collapsed example. A quick switch never stacks
            // outgoing copies of the rows or moves the density control under the pointer.
            ZStack(alignment: .top) {
                ForEach(order, id: \.self) { page in
                    rows(for: page, metrics: metrics, active: page == current)
                        .ryokuTabPage(active: page == current)
                }
            }
            .animation(motion.settle, value: metrics.compact)
        }
        .padding(.vertical, 2)
        .onChange(of: order) {
            if !order.contains(tab) {
                expanded = nil
                tab = current
            }
        }
    }

    private func rows(for page: Int, metrics: RyokuMetrics, active: Bool) -> some View {
        let rows = model.groups(page).flatMap(\.items).prefix(2)
        return VStack(spacing: 2) {
            if rows.isEmpty {
                Label(
                    [
                        L("Нет задач", "No issues"), L("Нет открытых PR", "No open PRs"),
                        L("Нет сессий", "No sessions"),
                    ][page], systemImage: "tray"
                )
                .foregroundStyle(RyokuInk.secondary).frame(height: metrics.rowHeight)
            }
            ForEach(rows, id: \.key) { row in
                let item = SprintRow(store: store, row: row, page: page)
                let info = RowPresentation(row: row, tab: page, model: model)
                let details = [info.extraSummary, info.details].filter { !$0.isEmpty }.joined(
                    separator: "\n")
                if info.expandable && (!details.isEmpty || info.activity != nil) {
                    let open = active && expanded == row.key
                    VStack(alignment: .leading, spacing: 0) {
                        RyokuRowButton(inset: 8) {
                            expanded = open ? nil : row.key
                        } label: {
                            item.rowLabel(expanded: open, active: active)
                        }
                        .accessibilityValue(open ? L("Развёрнуто", "Expanded") : L("Свёрнуто", "Collapsed"))
                        DisclosureContent(expanded: open) {
                            VStack(alignment: .leading, spacing: 6) {
                                if let activity = info.activity {
                                    AgentActivityView(activity: activity, running: info.running)
                                }
                                if !details.isEmpty { Text(details).foregroundStyle(RyokuInk.secondary) }
                            }.font(RyokuType.detail).multilineTextAlignment(.leading)
                                .padding(.leading, metrics.glyphSize + metrics.rowGap)
                                .padding(.horizontal, 8)
                                .padding(.top, 4)
                                .padding(.bottom, 8)
                        }
                    }
                    .ryokuRowSurface(open ? info.tint.opacity(0.09) : .clear)
                    .ryokuRevealOnExpansion(open)
                } else {
                    item.rowLabel(expanded: false, allowsExpansion: false, active: active).padding(
                        .horizontal, 8)
                }
            }
        }
    }
}
