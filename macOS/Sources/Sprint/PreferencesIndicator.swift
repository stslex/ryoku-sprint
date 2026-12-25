import RyokuDesign
import SwiftUI

struct IndicatorPicker: View {
    @ObservedObject var store: Store
    @Environment(\.ryokuMotion) private var motion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered: IndicatorMode?
    @Namespace private var selection

    var body: some View {
        let summary = IslandSummary(store: store)
        HStack(spacing: 12) {
            ForEach(IndicatorMode.allCases) { mode in
                let selected = store.indicatorMode == mode
                let hot = hovered == mode
                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                Button {
                    if !selected { withAnimation(motion.emphasis) { store.indicatorMode = mode } }
                } label: {
                    VStack(spacing: 8) {
                        miniature(mode, summary: summary, highlighted: hot)
                        HStack(spacing: 7) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(selected ? RyokuInk.accent : .secondary)
                                .contentTransition(motion.enabled ? .symbolEffect(.replace) : .identity)
                            Text(mode.title).font(RyokuType.section)
                        }
                        .padding(.bottom, 4)
                    }
                    .padding(6)
                    .background {
                        if opaque {
                            shape.fill(Color(nsColor: .controlBackgroundColor))
                        } else {
                            shape.fill(.regularMaterial)
                        }
                        shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.6 : 0.14))
                        if selected {
                            shape.fill(RyokuInk.accent.opacity(0.09))
                                .overlay(shape.strokeBorder(RyokuInk.accent, lineWidth: 2))
                                .matchedGeometryEffect(id: "mode", in: selection)
                        }
                    }
                    .contentShape(shape)
                }
                .buttonStyle(IndicatorPress())
                .onHover { inside in
                    if inside { hovered = mode } else if hot { hovered = nil }
                }
                .accessibilityLabel(mode.title)
                .accessibilityValue(
                    mode == .island
                        ? summary.description
                        : store.dashboard.metrics.map { $0.label + " " + $0.value }.joined(separator: ", ")
                )
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(motion.emphasis, value: store.indicatorMode)
        .animation(motion.quick, value: hovered)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Расположение индикатора", "Indicator position"))
    }

    private func miniature(_ mode: IndicatorMode, summary: IslandSummary, highlighted: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack(alignment: .top) {
            DesktopWallpaper()
                .scaleEffect(motion.enabled && highlighted ? 1.06 : 1, anchor: .bottomTrailing)
            HStack(spacing: 6) {
                Image(systemName: "apple.logo")
                Spacer(minLength: 0)
                if mode == .menu {
                    MenuCounters(dashboard: store.dashboard, miniature: true)
                    Spacer(minLength: 0)
                }
                Image(systemName: "wifi")
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.black.opacity(0.88))
            .padding(.horizontal, 10)
            .frame(height: 27)
            .background(.white.opacity(opaque ? 1 : 0.72))
            if mode == .island {
                GeometryReader { proxy in
                    let layout = IslandLayout.sample(summary.selection, camera: 56, height: 36)
                    let scale = min(0.73, (proxy.size.width - 64) / layout.compactSize.width)
                    IslandFace(summary: summary, layout: layout, expanded: false)
                        .scaleEffect(scale, anchor: .top)
                        .frame(width: proxy.size.width, height: 27, alignment: .top)
                }.allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity).frame(height: 84)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.12), lineWidth: 0.75))
        .accessibilityHidden(true)
    }
}

struct IslandMetricPicker: View {
    @ObservedObject var store: Store
    @Environment(\.ryokuMotion) private var motion
    @State private var hovered: IslandMetric?

    var body: some View {
        let selected = store.islandSelection.items
        VStack(alignment: .leading, spacing: 8) {
            Text(L("На острове", "On the island")).font(.system(size: 14, weight: .semibold))
                .padding(.leading, 3).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(IslandMetric.allCases) { item in
                    let active = selected.contains(item)
                    let last = active && selected.count == 1
                    let hot = item == hovered
                    Button {
                        store.islandSelection = store.islandSelection.toggling(item)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: item.symbol).frame(width: 17)
                                .foregroundStyle(active ? item.tint : Color.secondary)
                                .symbolEffect(.bounce, value: active).symbolEffectsRemoved(!motion.enabled)
                            Text(item.title).font(RyokuType.detail.weight(.medium)).lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(active ? RyokuInk.accent : Color.secondary.opacity(0.62))
                                .contentTransition(motion.enabled ? .symbolEffect(.replace) : .identity)
                        }
                        .padding(.horizontal, 10).frame(height: 34)
                        .background {
                            RyokuGlass(in: Capsule(), tint: item.tint.opacity(active ? 0.13 : hot ? 0.06 : 0))
                            Capsule().strokeBorder(
                                active ? item.tint.opacity(0.55) : Color.primary.opacity(0.1))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(IndicatorPress())
                    .disabled(last)
                    .onHover { inside in
                        if inside { hovered = item } else if hot { hovered = nil }
                    }
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .help(
                        last ? L("Оставьте хотя бы один показатель", "Keep at least one metric") : item.title)
                }
            }
        }
        .animation(motion.emphasis, value: selected)
        .animation(motion.quick, value: hovered)
    }
}

private struct IndicatorPress: ButtonStyle {
    @Environment(\.ryokuMotion) private var motion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && motion.enabled ? 0.975 : 1)
            .animation(motion.quick, value: configuration.isPressed)
    }
}

struct DesktopWallpaper: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.79, green: 0.89, blue: 0.97),
                        Color(red: 0.41, green: 0.59, blue: 0.78),
                        Color(red: 0.12, green: 0.21, blue: 0.32),
                    ]),
                    startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
            for layer in 0...2 {
                let t = CGFloat(layer)
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h * (0.50 + t * 0.15)))
                path.addCurve(
                    to: CGPoint(x: w, y: h * (0.32 + t * 0.16)),
                    control1: CGPoint(x: w * 0.28, y: h * (0.07 + t * 0.48)),
                    control2: CGPoint(x: w * 0.64, y: h * (1.66 - t * 0.43)))
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.closeSubpath()
                let colors: [[Color]] = [
                    [.white.opacity(0.85), .white.opacity(0.06)],
                    [Color(red: 0.24, green: 0.41, blue: 0.58), .white.opacity(0.22)],
                    [Color(red: 0.1, green: 0.18, blue: 0.31), Color(red: 0.46, green: 0.67, blue: 0.89)],
                ]
                context.fill(
                    path,
                    with: .linearGradient(
                        Gradient(colors: colors[layer]),
                        startPoint: CGPoint(x: 0, y: h), endPoint: CGPoint(x: w, y: 0)))
                context.stroke(path, with: .color(.white.opacity(0.25)), lineWidth: 0.75)
            }
        }
    }
}
