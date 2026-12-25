import RyokuDesign
import SwiftUI

struct IslandSummary {
    struct Quota {
        let remaining: Int
        let label: String
        let reset: Date?
    }
    let quota: Quota?
    let selection: IslandSelection
    let issues: Int?
    let pulls: Int?
    let attention: Int
    let live: Int
    let alerts: Int
    let agent: String?
    let latest: String?
    let quotaEnabled: Bool
    var remaining: Int? { quota?.remaining }

    @MainActor init(store: Store, now: Date = Date()) {
        let model = store.dashboard
        selection = store.islandSelection
        issues = model.data.obj("jira").int("synced") > 0 ? model.data.int("remaining") : nil
        pulls = model.data.obj("bitbucket").int("synced") > 0 ? model.pulls.count : nil
        attention = model.data.int("needsAttention")
        let enabled = model.showAgents ? model.options.strings("limitProviders") : []
        quotaEnabled = !enabled.isEmpty
        let limits = model.data.obj("limits")
        let choices = enabled.flatMap { provider in
            limits.rows(provider).compactMap { item -> Quota? in
                let window = QuotaWindow(item, provider: provider, now: now)
                guard let value = window.remaining else { return nil }
                return Quota(remaining: value, label: window.label, reset: window.reset)
            }
        }
        quota = choices.min { $0.remaining < $1.remaining }
        let roots = model.agents.filter { $0.isRoot && $0.flag("live") }
        live = model.showAgents ? model.data.int("live", roots.count) : 0
        let current = roots.first { $0.str("state") == "running" } ?? roots.first
        if let current, model.options.flag("showNames", true) {
            agent = [current.agentName, current.str("title")].compactJoined.nonempty
        } else {
            agent = current?.agentName.nonempty
        }
        // A notification can be delivered to the indicator and history at the same time.
        alerts = store.unreadEvents.union(store.notices.map(\.id)).count
        let notice = store.notices.first ?? store.history.first { store.unreadEvents.contains($0.id) }
        latest = notice.map { appText($0.data.str("text")) }?.nonempty
    }

    func value(_ metric: IslandMetric) -> Int? {
        switch metric {
        case .quota: remaining
        case .sessions: live
        case .notifications: alerts
        case .issues: issues
        case .pulls: pulls
        case .attention: attention
        }
    }

    func detail(_ metric: IslandMetric) -> String {
        switch metric {
        case .quota:
            quota?.label
                ?? (quotaEnabled
                    ? L("Лимиты пока недоступны", "Quota data unavailable")
                    : L("Лимиты выключены", "Quota tracking is off"))
        case .sessions: agent ?? L("Нет активных сессий", "No active sessions")
        case .notifications: latest ?? L("Нет новых уведомлений", "No new notifications")
        case .issues:
            issues == nil
                ? L("Нет данных Jira", "Jira data unavailable") : L("Осталось задач", "Remaining issues")
        case .pulls:
            pulls == nil
                ? L("Нет данных Bitbucket", "Bitbucket data unavailable")
                : L("Открытые PR", "Open pull requests")
        case .attention: L("Требуют внимания", "Needs attention")
        }
    }

    var description: String {
        selection.items.map { item in
            let value = value(item).map { String($0) + (item == .quota ? "%" : "") } ?? "–"
            return item.title + " " + value
        }.compactJoined
    }
}

struct IslandFace: View, Animatable {
    let summary: IslandSummary
    let layout: IslandLayout
    private var expansion: CGFloat

    init(summary: IslandSummary, layout: IslandLayout, expanded: Bool) {
        self.summary = summary
        self.layout = layout
        expansion = expanded ? 1 : 0
    }

    nonisolated var animatableData: CGFloat {
        get { expansion }
        set { expansion = newValue }
    }
    private var progress: CGFloat { min(1, max(0, expansion)) }
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let size = layout.size(at: progress)
        let shape = IslandOutline(radius: 12 + 13 * progress)
        IslandContents(summary: summary, layout: layout, width: size.width, progress: progress)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(.black)
            .clipShape(shape)
            .overlay {
                if contrast == .increased {
                    shape.stroke(.white.opacity(0.55), lineWidth: 1)
                }
            }
            .contentShape(shape)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary.description)
            .transaction { $0.animation = nil }
    }
}

/// The camera always stays between the two groups. Expanding only reveals
/// content below the menu bar, so no caption passes behind the camera.
struct IslandContents: View {
    let summary: IslandSummary
    let layout: IslandLayout
    let width: CGFloat
    let progress: CGFloat
    var detailOpacity: CGFloat = 1
    @Environment(\.ryokuMotion) private var motion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private var items: [IslandMetric] { layout.selection.items }

    var body: some View {
        VStack(spacing: 0) {
            header
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .frame(width: width, height: layout.barHeight)
            if progress > 0.25 && detailOpacity > 0 {
                let reveal = min(1, (progress - 0.25) / 0.75)
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.symbol).frame(width: 17)
                                .foregroundStyle(tint(item))
                            Text(summary.detail(item)).truncationMode(.middle)
                            Spacer(minLength: 4)
                            if item == .quota, let date = summary.quota?.reset {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.clockwise").imageScale(.small)
                                    Text(date, style: .relative).monospacedDigit()
                                }.foregroundStyle(.white.opacity(0.64))
                            }
                            value(item).fontWeight(.semibold).foregroundStyle(tint(item))
                        }
                        .frame(height: 32)
                        .overlay(alignment: .top) {
                            Rectangle().fill(.white.opacity(0.12)).frame(height: 0.5)
                        }
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .frame(width: layout.expandedSize.width - 54)
                .fixedSize()
                .padding(.top, 5)
                .scaleEffect(min(1, width / layout.expandedSize.width), anchor: .top)
                .opacity(reveal * detailOpacity)
                .transition(.identity)
            }
        }
        .lineLimit(1)
        .foregroundStyle(.white)
        .frame(width: width, alignment: .top)
        .background {
            if !opaque {
                LinearGradient(
                    colors: [.clear, .white.opacity(0.06), .cyan.opacity(0.045)],
                    startPoint: .top, endPoint: .bottom
                ).opacity(progress * detailOpacity)
            }
        }
    }

    @ViewBuilder private var header: some View {
        if layout.cameraWidth > 0 {
            let side = max(1, (width - layout.cameraWidth) / 2 - 20)
            HStack(spacing: layout.cameraWidth + 10) {
                if items.count == 1, let item = items.first {
                    glyph(item).frame(width: side)
                    value(item).frame(width: side)
                } else {
                    group(items[..<layout.split]).frame(width: side)
                    group(items[layout.split...]).frame(width: side)
                }
            }
        } else {
            group(items[...]).frame(maxWidth: width - 32)
        }
    }

    private func group(_ entries: ArraySlice<IslandMetric>) -> some View {
        HStack(spacing: 0) {
            ForEach(entries, id: \.self) { item in
                if item != entries.first {
                    Capsule().fill(.white.opacity(0.2)).frame(width: 1, height: 12)
                }
                HStack(spacing: 4) {
                    glyph(item)
                    value(item)
                }
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity)
                .minimumScaleFactor(0.75)
            }
        }
    }

    @ViewBuilder private func value(_ item: IslandMetric) -> some View {
        if let n = summary.value(item) {
            HStack(spacing: 0) {
                CountText(n)
                if item == .quota { Text("%") }
            }
        } else {
            Text("–")
        }
    }

    private func tint(_ item: IslandMetric) -> Color {
        switch item {
        case .quota where (summary.remaining ?? 100) < 15: .orange
        case .sessions where summary.live == 0, .notifications where summary.alerts == 0: .white.opacity(0.7)
        case .pulls: Color(red: 0.78, green: 0.65, blue: 1)
        case .issues: Color(red: 0.42, green: 0.74, blue: 1)
        default: item.tint
        }
    }

    @ViewBuilder private func glyph(_ item: IslandMetric) -> some View {
        switch item {
        case .quota:
            ZStack {
                Circle().stroke(.white.opacity(0.20), lineWidth: 2.4)
                if let value = summary.remaining {
                    Circle().trim(from: 0, to: CGFloat(value) / 100)
                        .stroke(tint(item), style: .init(lineWidth: 2.4, lineCap: .round))
                        .rotationEffect(.degrees(-90)).animation(motion.emphasis, value: value)
                } else {
                    Image(systemName: "minus").font(.system(size: 7, weight: .bold))
                }
            }.frame(width: 13, height: 13)
        case .sessions:
            Image(systemName: item.symbol)
                .symbolEffect(
                    .variableColor.iterative.dimInactiveLayers, options: .repeating.speed(0.5),
                    isActive: motion.enabled && summary.live > 0
                )
                .background { if summary.live > 0 { Image(systemName: item.symbol).opacity(0.40) } }
                .foregroundStyle(tint(item))
        case .notifications:
            Image(systemName: summary.alerts > 0 ? "bell.badge.fill" : item.symbol)
                .foregroundStyle(tint(item))
                .symbolEffect(.wiggle, options: .nonRepeating, value: summary.alerts)
                .symbolEffectsRemoved(!motion.enabled)
        default:
            Image(systemName: item.symbol).foregroundStyle(tint(item))
        }
    }
}
