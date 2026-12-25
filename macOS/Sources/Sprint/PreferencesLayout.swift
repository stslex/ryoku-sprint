import RyokuDesign
import SwiftUI

struct PreferencesSidebar: View {
    @Binding var page: SectionID
    @Environment(\.ryokuMotion) private var motion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered: SectionID?
    @Namespace private var selection

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    group(L("Основные", "General"), [.overview, .bar, .appearance])
                    group(L("Панель", "Panel"), [.tasks, .pulls, .agents])
                    group(L("Система", "System"), [.alerts, .connections, .updates])
                }
                .padding(.horizontal, 9).padding(.vertical, 12)
                .animation(motion.emphasis, value: page)
                .animation(motion.quick, value: hovered)
            }
            .onChange(of: page) { withAnimation(motion.settle) { reader.scrollTo(page) } }
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                let items = SectionID.allCases
                guard let index = items.firstIndex(of: page) else { return .ignored }
                let next = index + (press.key == .downArrow ? 1 : -1)
                if items.indices.contains(next) { page = items[next] }
                return .handled
            }
        }
        .navigationSplitViewColumnWidth(min: 177, ideal: 198, max: 228)
    }

    private func group(_ name: String, _ items: [SectionID]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(contrast == .increased ? 1 : 0.72))
                .padding(.leading, 10).padding(.bottom, 3).accessibilityAddTraits(.isHeader)
            ForEach(items) { item in
                let selected = item == page
                let hot = item == hovered
                Button {
                    page = item
                } label: {
                    HStack(spacing: 9) {
                        let tile = RoundedRectangle(cornerRadius: 7, style: .continuous)
                        Image(systemName: item.info.1)
                            .font(.system(size: 13, weight: .semibold))
                            .symbolEffect(.bounce, options: .nonRepeating, value: selected)
                            .symbolEffectsRemoved(!selected || !motion.enabled)
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(item.tint.gradient, in: tile)
                            .overlay(tile.strokeBorder(.white.opacity(0.24), lineWidth: 0.75))
                            .shadow(color: item.tint.opacity(selected ? 0.22 : 0), radius: 3, y: 1)
                            .scaleEffect(motion.enabled && hot ? 1.07 : 1)
                            .accessibilityHidden(true)
                        Text(item.info.0).font(.system(size: 13, weight: selected ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.9)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9).frame(height: 37)
                    .background {
                        let shape = RyokuMetrics.rowShape
                        if selected {
                            RyokuGlass(in: shape, tint: item.tint.opacity(0.14))
                                .overlay(
                                    shape.strokeBorder(
                                        item.tint.opacity(contrast == .increased ? 0.85 : 0.25),
                                        lineWidth: contrast == .increased ? 1.5 : 0.8)
                                )
                                .matchedGeometryEffect(id: "selection", in: selection)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(RyokuActionStyle(.row))
                .onHover { inside in
                    if inside { hovered = item } else if hovered == item { hovered = nil }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .id(item)
            }
        }
    }
}

struct PreferencesAction: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: symbol, action: action)
            .buttonStyle(RyokuActionStyle())
            .controlSize(.small)
    }
}

struct PreferencesGroup<Content: View>: View {
    private let title: String
    private let content: Content
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    init(_ title: String = "", @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        let shape = RyokuMetrics.formShape
        VStack(alignment: .leading, spacing: 8) {
            if !title.isEmpty {
                Text(title).font(.system(size: 14, weight: .semibold)).padding(.leading, 3)
                    .accessibilityAddTraits(.isHeader)
            }
            RyokuFormRows { content }
                .clipShape(shape)
                .background {
                    if opaque {
                        shape.fill(Color(nsColor: .controlBackgroundColor))
                    } else {
                        shape.fill(.thinMaterial)
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    .white.opacity(scheme == .dark ? 0.085 : 0.7),
                                    .white.opacity(scheme == .dark ? 0.045 : 0.5),
                                ],
                                startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                        .shadow(color: .black.opacity(scheme == .dark ? 0.09 : 0.04), radius: 6, y: 2)
                    }
                }
                .overlay {
                    shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.42 : 0.09), lineWidth: 0.8)
                        .allowsHitTesting(false)
                }
        }
    }
}

struct PreferencesHeader: View {
    let section: SectionID
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            StatusGlyph(section.info.1, tint: section.tint, size: 44).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(section.info.0).font(RyokuType.title).accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty {
                    Text(subtitle).font(RyokuType.detail).foregroundStyle(RyokuInk.secondary)
                }
            }
        }
    }
}

struct PreferenceLabel: View {
    let title: String
    let symbol: String
    let color: Color
    var active: Bool? = nil
    @Environment(\.ryokuMotion) private var motion
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(active == false ? Color.secondary : color)
                .symbolEffect(.bounce, options: .nonRepeating, value: active)
                .symbolEffectsRemoved(!motion.enabled)
                .frame(width: 20).accessibilityHidden(true)
                .animation(motion.quick, value: active)
            Text(title)
        }
    }
}

struct ServiceLabel: View {
    let service: String
    var body: some View {
        HStack(spacing: 10) {
            StatusGlyph(
                service == "jira"
                    ? "checklist" : service == "bitbucket" ? "arrow.triangle.branch" : "hammer",
                tint: service == "jira"
                    ? RyokuInk.accent : service == "bitbucket" ? RyokuInk.teal : RyokuInk.caution,
                size: 28
            ).accessibilityHidden(true)
            Text(serviceNames[service] ?? service).font(RyokuType.rowTitle)
        }
    }
}
